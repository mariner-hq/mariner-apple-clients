import Darwin
import Foundation
import Testing
@testable import MarinerKit

@Suite("Legacy response spool")
struct MarinerResponseSpoolTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MarinerResponseSpoolTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func entries(in directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
    }

    private func exactFileName() -> String {
        "legacy-response-\(UUID().uuidString.lowercased()).tmp"
    }

    @Test("writes, maps and removes the private protected file")
    func writesMapsAndRemoves() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }

        let spool = try MarinerResponseSpool(directory: directory, initialData: Data("abc".utf8))
        #expect(fileExists(spool.url))
        let filePermissions = try #require(
            FileManager.default.attributesOfItem(atPath: spool.url.path)[.posixPermissions] as? NSNumber
        )
        #expect(filePermissions.intValue & 0o777 == 0o600)
        let backup = try spool.url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(backup.isExcludedFromBackup == true)
        let directoryPermissions = try #require(
            FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        )
        #expect(directoryPermissions.intValue & 0o777 == 0o700)
        let directoryBackup = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(directoryBackup.isExcludedFromBackup == true)

        try spool.write(Data("def".utf8))
        let mapped = try spool.finishMapping(expectedBytes: 6)
        #expect(mapped == Data("abcdef".utf8))
        #expect(!fileExists(spool.url))
        #expect(entries(in: directory).isEmpty)
    }

    @Test("empty mapping returns empty data after removing the file")
    func emptyMapping() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }

        let spool = try MarinerResponseSpool(directory: directory)
        #expect(try spool.finishMapping(expectedBytes: 0).isEmpty)
        #expect(!fileExists(spool.url))
    }

    @Test("discard is idempotent and closed spools fail closed")
    func discardAndClosedFailure() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }

        let spool = try MarinerResponseSpool(directory: directory, initialData: Data([1]))
        #expect(fileExists(spool.url))
        spool.discard()
        spool.discard()
        #expect(!fileExists(spool.url))
        #expect(throws: MarinerError.invalidResponse) {
            try spool.write(Data([2]))
        }
        #expect(throws: MarinerError.invalidResponse) {
            _ = try spool.finishMapping(expectedBytes: 1)
        }
    }

    @Test("finish mapping fails closed on missing file and size mismatch")
    func mappingFailures() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }

        let missing = try MarinerResponseSpool(directory: directory, initialData: Data("abc".utf8))
        try FileManager.default.removeItem(at: missing.url)
        #expect(throws: Error.self) {
            _ = try missing.finishMapping(expectedBytes: 3)
        }

        let mismatched = try MarinerResponseSpool(directory: directory, initialData: Data("abc".utf8))
        #expect(throws: MarinerError.invalidResponse) {
            _ = try mismatched.finishMapping(expectedBytes: 4)
        }
        #expect(!fileExists(mismatched.url))
        #expect(entries(in: directory).isEmpty)
    }

    @Test("unlink failure on a successful mapping fails closed")
    func unlinkFailureFailsClosed() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }

        let spool = try MarinerResponseSpool(directory: directory, initialData: Data("abc".utf8))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: directory.path
        )
        #expect(throws: MarinerError.invalidResponse) {
            _ = try spool.finishMapping(expectedBytes: 3)
        }
        #expect(fileExists(spool.url))

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        spool.discard()
        #expect(entries(in: directory).isEmpty)
    }

    @Test("creation fails closed when the spool path is not a directory")
    func creationFailure() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let blocked = root.appendingPathComponent("not-a-directory")
        try Data("blocked".utf8).write(to: blocked)

        #expect(throws: MarinerError.invalidResponse) {
            _ = try MarinerResponseSpool(directory: blocked)
        }
        #expect(try Data(contentsOf: blocked) == Data("blocked".utf8))
    }

    @Test("independent spools use unique files and clean up separately")
    func concurrentIsolation() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }

        let first = try MarinerResponseSpool(directory: directory, initialData: Data("a".utf8))
        let second = try MarinerResponseSpool(directory: directory, initialData: Data("b".utf8))
        #expect(first.url != second.url)
        #expect(entries(in: directory).count == 2)

        try first.write(Data("1".utf8))
        try second.write(Data("2".utf8))
        #expect(try first.finishMapping(expectedBytes: 2) == Data("a1".utf8))
        #expect(fileExists(second.url))
        #expect(try second.finishMapping(expectedBytes: 2) == Data("b2".utf8))
        #expect(entries(in: directory).isEmpty)
    }

    @Test("simultaneous creations get unique locked files and clean up")
    func simultaneousCreation() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let payloads = (0..<8).map { Data("payload-\($0)".utf8) }
        let suffix = Data("-tail".utf8)

        let values = try await withThrowingTaskGroup(of: String.self) { group in
            for payload in payloads {
                group.addTask {
                    let spool = try MarinerResponseSpool(directory: directory, initialData: payload)
                    try spool.write(suffix)
                    let mapped = try spool.finishMapping(expectedBytes: payload.count + suffix.count)
                    return String(decoding: mapped, as: UTF8.self)
                }
            }
            var results: [String] = []
            for try await value in group {
                results.append(value)
            }
            return results
        }

        let expected = payloads.map { String(decoding: $0, as: UTF8.self) + "-tail" }
        #expect(Set(values).count == expected.count)
        #expect(values.sorted() == expected.sorted())
        #expect(entries(in: directory).isEmpty)
    }

    @Test("sweep removes unlocked exact UUID orphans and ignores malformed names")
    func orphanSweepShape() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let orphan = directory.appendingPathComponent(exactFileName())
        try Data("orphan".utf8).write(to: orphan)
        let malformedNames = [
            "legacy-response-not-a-uuid.tmp",
            "legacy-response-123-\(UUID().uuidString.lowercased()).tmp",
            "legacy-response-\(UUID().uuidString.uppercased()).tmp",
            "legacy-response-\(UUID().uuidString.lowercased()).tmp.extra",
            "other.tmp",
            ".legacy-response-\(UUID().uuidString.lowercased()).tmp",
        ]
        let malformedURLs = malformedNames.map { directory.appendingPathComponent($0) }
        for url in malformedURLs {
            try Data("unrelated".utf8).write(to: url)
        }
        let directoryNamedLikeSpool = directory.appendingPathComponent(exactFileName())
        try manager.createDirectory(at: directoryNamedLikeSpool, withIntermediateDirectories: false)

        let spool = try MarinerResponseSpool(directory: directory)
        #expect(!fileExists(orphan))
        for url in malformedURLs {
            #expect(fileExists(url))
        }
        #expect(manager.fileExists(atPath: directoryNamedLikeSpool.path, isDirectory: nil))

        spool.discard()
    }

    @Test("live file locks protect foreign and in-process transfers until released")
    func liveLockProtection() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let foreignURL = directory.appendingPathComponent(exactFileName())
        try Data("foreign".utf8).write(to: foreignURL)
        var foreignDescriptor = open(foreignURL.path, O_RDWR | O_CLOEXEC)
        #expect(foreignDescriptor >= 0)
        defer {
            if foreignDescriptor >= 0 { _ = close(foreignDescriptor) }
        }
        #expect(flock(foreignDescriptor, LOCK_EX | LOCK_NB) == 0)

        let first = try MarinerResponseSpool(directory: directory, initialData: Data("first".utf8))
        #expect(fileExists(foreignURL))
        #expect(fileExists(first.url))

        let second = try MarinerResponseSpool(directory: directory, initialData: Data("second".utf8))
        #expect(fileExists(foreignURL))
        #expect(fileExists(first.url))

        _ = close(foreignDescriptor)
        foreignDescriptor = -1
        let third = try MarinerResponseSpool(directory: directory, initialData: Data("third".utf8))
        #expect(!fileExists(foreignURL))
        #expect(fileExists(first.url))

        first.discard()
        second.discard()
        third.discard()
        #expect(entries(in: directory).isEmpty)
    }
}
