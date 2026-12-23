import Foundation

/// Filesystem operations for temporary original share/export copies. The
/// default uses the app's protected staging root; tests inject narrow failures
/// without filling a disk. Every path is owned by one UUID staging folder.
struct OriginalStaging: Sendable {
    struct FileFacts: Sendable, Equatable {
        let isRegularFile: Bool?
        let fileSize: Int?
    }

    typealias URLOperation = @Sendable (URL) throws -> Void
    typealias CopyOperation = @Sendable (URL, URL) throws -> Void
    typealias InspectOperation = @Sendable (URL) throws -> FileFacts

    let root: URL
    let prepare: URLOperation
    let protect: URLOperation
    let copy: CopyOperation
    let remove: URLOperation
    let inspect: InspectOperation

    static let chunkSize = 1_048_576

    static let system = OriginalStaging(
        root: FileManager.default.temporaryDirectory
            .appendingPathComponent("MarinerOriginalDownload", isDirectory: true),
        prepare: { try OfflineDownloads.prepare($0) },
        protect: { try OfflineDownloads.protect($0) },
        copy: { source, destination in
            try copyFile(from: source, to: destination)
        },
        remove: { try FileManager.default.removeItem(at: $0) },
        inspect: { url in
            let values = try url.resourceValues(
                forKeys: Set([URLResourceKey.isRegularFileKey, URLResourceKey.fileSizeKey])
            )
            return FileFacts(
                isRegularFile: values.isRegularFile,
                fileSize: values.fileSize
            )
        }
    )

    /// Copies a saved original in bounded chunks so cancellation is observed
    /// between chunks while the source stays read-only. The staging folder
    /// owns the destination and removes any partial copy on failure.
    static func copyFile(
        from source: URL,
        to destination: URL,
        chunkSize: Int = OriginalStaging.chunkSize,
        afterChunk: (@Sendable () throws -> Void)? = nil
    ) throws {
        let manager = FileManager.default
        guard manager.createFile(atPath: destination.path, contents: nil) else {
            throw DownloadTransferError.localStorageFailed
        }
        let input = try FileHandle(forReadingFrom: source)
        var inputClosed = false
        let output = try FileHandle(forWritingTo: destination)
        var outputClosed = false
        defer {
            if !inputClosed { try? input.close() }
            if !outputClosed { try? output.close() }
        }
        let size = max(1, chunkSize)
        while true {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: size), !chunk.isEmpty else { break }
            try Task.checkCancellation()
            try output.write(contentsOf: chunk)
            if let afterChunk { try afterChunk() }
        }
        try output.close()
        outputClosed = true
        try input.close()
        inputClosed = true
    }

    static func ownedFolder(for url: URL, root: URL) -> URL? {
        let root = root.standardizedFileURL
        let file = url.standardizedFileURL
        let folder = file.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().path == root.path,
              UUID(uuidString: folder.lastPathComponent) != nil else {
            return nil
        }
        return folder
    }

    /// Removes one owned folder with a bounded retry so a transient cleanup
    /// failure can recover without reporting a success that leaked a copy.
    static func removeOwnedFolder(
        _ folder: URL,
        attempts: Int = 2,
        remove: (URL) throws -> Void
    ) -> Bool {
        let total = max(1, attempts)
        for attempt in 1...total {
            do {
                try remove(folder)
                return true
            } catch {
                if !FileManager.default.fileExists(atPath: folder.path) { return true }
                if attempt == total { return false }
            }
        }
        return false
    }
}
