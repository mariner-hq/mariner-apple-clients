import Darwin
import Foundation

/// A uniquely named temporary file for one oversized legacy listing response.
///
/// Files live only in the client's private spool directory with exact
/// `legacy-response-<lowercase-uuid>.tmp` names, owner-only permissions and
/// data protection. Creation and orphan sweeps hold a directory-wide exclusive
/// lock; each live file holds an exclusive nonblocking lock from creation
/// through writing, mapping and unlinking. Orphan sweeps therefore remove only
/// unlocked files with exact spool names and never rely on process identifiers
/// or file timestamps. Success requires unlink to succeed; failure and
/// cancellation cleanup is best-effort and unlocked leftovers are recovered by
/// a later sweep.
final class MarinerResponseSpool {
    static let defaultDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MarinerResponseSpool", isDirectory: true)

    private static let namePrefix = "legacy-response-"
    private static let nameSuffix = ".tmp"

    let url: URL
    private var descriptor: Int32 = -1
    private var cleaned = false

    init(directory: URL, initialData: Data = Data()) throws {
        let manager = FileManager.default
        try Self.prepareDirectory(directory, manager: manager)
        let directoryDescriptor = try Self.lockDirectory(directory)
        let fileURL = directory.appendingPathComponent(Self.makeFileName(), isDirectory: false)
        let fileDescriptor: Int32
        do {
            try Self.sweepOrphans(in: directory, manager: manager)
            fileDescriptor = try Self.createLockedProtectedFile(at: fileURL)
        } catch {
            _ = close(directoryDescriptor)
            throw error
        }
        _ = close(directoryDescriptor)

        url = fileURL
        descriptor = fileDescriptor
        if !initialData.isEmpty {
            do {
                try write(initialData)
            } catch {
                discard()
                throw error
            }
        }
    }

    deinit {
        discard()
    }

    func write(_ data: Data) throws {
        guard !cleaned, descriptor >= 0 else {
            throw MarinerError.invalidResponse
        }
        try data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(descriptor, base + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw MarinerError.invalidResponse
                }
                guard written > 0 else {
                    throw MarinerError.invalidResponse
                }
                offset += written
            }
        }
    }

    /// Maps the complete file for full-fidelity decoding while holding the
    /// file lock, then requires unlink to succeed before releasing the lock.
    /// Mapping, size or unlink failures close the descriptor and throw.
    func finishMapping(expectedBytes: Int) throws -> Data {
        guard !cleaned, expectedBytes >= 0, descriptor >= 0 else {
            throw MarinerError.invalidResponse
        }
        if expectedBytes == 0 {
            guard removePath() else {
                closeDescriptor()
                throw MarinerError.invalidResponse
            }
            closeDescriptor()
            cleaned = true
            return Data()
        }
        let mapped: Data
        do {
            mapped = try Data(contentsOf: url, options: .alwaysMapped)
        } catch {
            _ = removePath()
            closeDescriptor()
            throw error
        }
        guard mapped.count == expectedBytes, removePath() else {
            _ = removePath()
            closeDescriptor()
            throw MarinerError.invalidResponse
        }
        closeDescriptor()
        cleaned = true
        return mapped
    }

    func discard() {
        guard !cleaned else { return }
        _ = removePath()
        closeDescriptor()
        cleaned = true
    }

    private func removePath() -> Bool {
        if Darwin.unlink(url.path) == 0 { return true }
        return errno == ENOENT
    }

    private func closeDescriptor() {
        guard descriptor >= 0 else { return }
        _ = close(descriptor)
        descriptor = -1
    }

    private static func makeFileName() -> String {
        "\(namePrefix)\(UUID().uuidString.lowercased())\(nameSuffix)"
    }

    private static func isExactFileName(_ name: String) -> Bool {
        guard name.hasPrefix(namePrefix), name.hasSuffix(nameSuffix) else { return false }
        let raw = String(name.dropFirst(namePrefix.count).dropLast(nameSuffix.count))
        guard raw.count == 36, raw == raw.lowercased(),
              let uuid = UUID(uuidString: raw) else { return false }
        return uuid.uuidString.lowercased() == raw
    }

    private static func prepareDirectory(_ directory: URL, manager: FileManager) throws {
        if !manager.fileExists(atPath: directory.path) {
            do {
                try manager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                var isDirectory: ObjCBool = false
                guard manager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else {
                    throw error
                }
            }
        }
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw MarinerError.invalidResponse
        }
        try manager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        #if os(iOS) || os(tvOS) || os(watchOS)
        try manager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: directory.path
        )
        #endif
        var mutable = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }

    private static func protect(_ url: URL) throws {
        #if os(iOS) || os(tvOS) || os(watchOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }

    private static func lockDirectory(_ directory: URL) throws -> Int32 {
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw MarinerError.invalidResponse }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            _ = close(descriptor)
            throw MarinerError.invalidResponse
        }
        return descriptor
    }

    private static func createLockedProtectedFile(at url: URL) throws -> Int32 {
        let descriptor = open(
            url.path,
            O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC,
            mode_t(S_IRUSR | S_IWUSR)
        )
        guard descriptor >= 0 else { throw MarinerError.invalidResponse }
        do {
            guard fchmod(descriptor, mode_t(S_IRUSR | S_IWUSR)) == 0,
                  acquireLock(descriptor) else {
                throw MarinerError.invalidResponse
            }
            try protect(url)
            return descriptor
        } catch {
            _ = Darwin.unlink(url.path)
            _ = close(descriptor)
            throw error
        }
    }

    private static func acquireLock(_ descriptor: Int32) -> Bool {
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            return false
        }
        return true
    }

    private static func sweepOrphans(in directory: URL, manager: FileManager) throws {
        let contents = try manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        )
        for url in contents {
            guard isExactFileName(url.lastPathComponent) else { continue }
            let descriptor = open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { continue }
            if acquireLock(descriptor) {
                _ = Darwin.unlink(url.path)
            }
            _ = close(descriptor)
        }
    }
}
