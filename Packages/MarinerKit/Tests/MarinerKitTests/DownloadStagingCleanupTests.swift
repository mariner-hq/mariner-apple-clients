import Foundation
import Testing
@testable import MarinerKit

private final class StagingCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }

    var count: Int { lock.withLock { value } }
}

private final class StagingFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

@MainActor
@Suite("Download staging cleanup", .timeLimit(.minutes(1)))
struct DownloadStagingCleanupTests {
    private let baseURL = URL(string: "https://mariner.test:7797")!
    private let stagingRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("MarinerOriginalDownload", isDirectory: true)

    private func stagedFiles(named name: String) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: stagingRoot,
            includingPropertiesForKeys: nil
        ) else { return [] }
        var matches: [URL] = []
        for case let url as URL in enumerator where url.lastPathComponent == name {
            matches.append(url)
        }
        return matches
    }

    private func decodeOriginal(
        filename: String,
        size: Int,
        contentType: String = "video/x-matroska"
    ) throws -> DownloadOriginal {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(
            DownloadOriginal.self,
            from: Data("""
            {"filename":"\(filename)","size_bytes":\(size),"content_type":"\(contentType)","container":"mkv"}
            """.utf8)
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        _ message: String,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out waiting for \(message)")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("local export validation failures remove their staging folders and preserve sources")
    func localExportValidationCleansStaging() throws {
        let folder = URL.temporaryDirectory
            .appendingPathComponent("mariner-staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let token = UUID().uuidString
        let bytes = Data("source".utf8)
        let source = folder.appendingPathComponent("source.mkv")
        try bytes.write(to: source)
        let empty = folder.appendingPathComponent("empty.mkv")
        try Data().write(to: empty)
        let sourceDirectory = folder.appendingPathComponent("directory.mkv", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)

        let missingName = "missing-\(token).mkv"
        #expect(throws: MarinerError.invalidResponse) {
            _ = try MarinerClient.stageOriginalExport(
                from: folder.appendingPathComponent(missingName),
                filename: missingName
            )
        }
        #expect(stagedFiles(named: missingName).isEmpty)

        let emptyName = "empty-\(token).mkv"
        #expect(throws: MarinerError.invalidResponse) {
            _ = try MarinerClient.stageOriginalExport(from: empty, filename: emptyName)
        }
        #expect(stagedFiles(named: emptyName).isEmpty)

        let mismatchName = "mismatch-\(token).mkv"
        #expect(throws: MarinerError.invalidResponse) {
            _ = try MarinerClient.stageOriginalExport(
                from: source,
                filename: mismatchName,
                expectedBytes: bytes.count + 1
            )
        }
        #expect(stagedFiles(named: mismatchName).isEmpty)
        #expect(try Data(contentsOf: source) == bytes)

        let directoryName = "directory-\(token).mkv"
        #expect(throws: MarinerError.invalidResponse) {
            _ = try MarinerClient.stageOriginalExport(
                from: sourceDirectory,
                filename: directoryName
            )
        }
        #expect(stagedFiles(named: directoryName).isEmpty)

        let remoteName = "remote-\(token).mkv"
        let remote = try #require(URL(string: "https://example.test/\(remoteName)"))
        #expect(throws: MarinerError.invalidResponse) {
            _ = try MarinerClient.stageOriginalExport(from: remote, filename: remoteName)
        }
        #expect(stagedFiles(named: remoteName).isEmpty)
    }

    @Test("cancelled local export creates no staging folder and leaves the source intact")
    func cancelledLocalExportCleansStaging() async throws {
        let folder = URL.temporaryDirectory
            .appendingPathComponent("mariner-staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let token = UUID().uuidString
        let filename = "cancelled-\(token).mkv"
        let bytes = Data("source".utf8)
        let source = folder.appendingPathComponent(filename)
        try bytes.write(to: source)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try MarinerClient.stageOriginalExport(from: source, filename: filename)
        }
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(stagedFiles(named: filename).isEmpty)
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test("staged removal only deletes an owned UUID folder under the staging root")
    func stagedRemovalOwnership() throws {
        let manager = FileManager.default
        let token = UUID().uuidString
        try manager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let ownedFolder = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let ownTemp = URL.temporaryDirectory
            .appendingPathComponent("mariner-removal-\(token)", isDirectory: true)
        try manager.createDirectory(at: ownTemp, withIntermediateDirectories: true)
        defer {
            try? manager.removeItem(at: ownTemp)
            try? manager.removeItem(at: ownedFolder)
            try? manager.removeItem(at: stagingRoot.appendingPathComponent("not-a-uuid-\(token)"))
            try? manager.removeItem(at: stagingRoot.appendingPathComponent("nested-\(token)"))
            try? manager.removeItem(at: stagingRoot.appendingPathComponent("direct-\(token).mkv"))
        }

        try manager.createDirectory(at: ownedFolder, withIntermediateDirectories: true)
        let ownedFile = ownedFolder.appendingPathComponent("owned-\(token).mkv")
        try Data("owned".utf8).write(to: ownedFile)
        MarinerClient.removeStagedOriginalFile(at: ownedFile)
        #expect(!manager.fileExists(atPath: ownedFolder.path))

        let foreignFolder = stagingRoot.appendingPathComponent("not-a-uuid-\(token)", isDirectory: true)
        try manager.createDirectory(at: foreignFolder, withIntermediateDirectories: true)
        let foreignFile = foreignFolder.appendingPathComponent("foreign-\(token).mkv")
        try Data("foreign".utf8).write(to: foreignFile)
        MarinerClient.removeStagedOriginalFile(at: foreignFile)
        #expect(manager.fileExists(atPath: foreignFile.path))

        let nestedRoot = stagingRoot.appendingPathComponent("nested-\(token)", isDirectory: true)
        let nestedFolder = nestedRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: nestedFolder, withIntermediateDirectories: true)
        let nestedFile = nestedFolder.appendingPathComponent("nested-\(token).mkv")
        try Data("nested".utf8).write(to: nestedFile)
        MarinerClient.removeStagedOriginalFile(at: nestedFile)
        #expect(manager.fileExists(atPath: nestedFile.path))

        let directFile = stagingRoot.appendingPathComponent("direct-\(token).mkv")
        try Data("direct".utf8).write(to: directFile)
        MarinerClient.removeStagedOriginalFile(at: directFile)
        #expect(manager.fileExists(atPath: directFile.path))

        let outsideFile = ownTemp.appendingPathComponent("outside-\(token).mkv")
        try Data("outside".utf8).write(to: outsideFile)
        MarinerClient.removeStagedOriginalFile(at: outsideFile)
        #expect(manager.fileExists(atPath: outsideFile.path))
    }

    @Test("staging a replacement export removes the previous temporary copy only")
    func replacementExportRemovesPreviousCopy() async throws {
        let folder = URL.temporaryDirectory
            .appendingPathComponent("mariner-replace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let token = UUID().uuidString
        let firstBytes = Data("first-export".utf8)
        let secondBytes = Data("second-export".utf8)
        let firstSource = folder.appendingPathComponent("first-\(token).mkv")
        let secondSource = folder.appendingPathComponent("second-\(token).mkv")
        try firstBytes.write(to: firstSource)
        try secondBytes.write(to: secondSource)
        let store = DownloadOptionsStore()

        store.prepareExport(from: firstSource, filename: "first-\(token).mkv")
        #expect(store.isDownloadingOriginal)
        #expect(store.originalTransfer == nil)
        try await waitUntil("first export") {
            store.originalFileURL != nil && !store.isDownloadingOriginal
        }
        let firstExport = try #require(store.originalFileURL)
        let firstFolder = firstExport.deletingLastPathComponent()
        #expect(try Data(contentsOf: firstExport) == firstBytes)

        store.prepareExport(from: secondSource, filename: "second-\(token).mkv")
        try await waitUntil("replacement export") {
            store.originalFileURL != nil && store.originalFileURL != firstExport
                && !store.isDownloadingOriginal
        }
        let secondExport = try #require(store.originalFileURL)
        #expect(secondExport.lastPathComponent == "second-\(token).mkv")
        #expect(try Data(contentsOf: secondExport) == secondBytes)
        try await waitUntil("first temporary cleanup") {
            !FileManager.default.fileExists(atPath: firstFolder.path)
        }
        #expect(FileManager.default.fileExists(atPath: firstSource.path))
        #expect(try Data(contentsOf: firstSource) == firstBytes)

        store.finishSharing(firstExport, failed: true)
        #expect(store.originalFileURL == secondExport)
        #expect(store.originalErrorMessage == nil)
        store.finishSharing(secondExport, failed: true)
        #expect(store.originalErrorMessage == AppLanguage.strings.downloads.shareFailed)
        #expect(store.originalFileURL == nil)
        try await waitUntil("second temporary cleanup") {
            !FileManager.default.fileExists(atPath: secondExport.deletingLastPathComponent().path)
        }
        #expect(FileManager.default.fileExists(atPath: secondSource.path))
        #expect(try Data(contentsOf: secondSource) == secondBytes)
    }

    @Test("export reports real bytes, resets on cancel and failure, and retries into a temporary file",
          arguments: [true, false])
    func exportProgress(knownSize: Bool) async throws {
        let filename = "\(UUID().uuidString).mkv"
        let body = Data("abcdefgh".utf8)
        let original = try decodeOriginal(filename: filename, size: knownSize ? body.count : 0)
        let gate = DownloadTestGate()
        defer { gate.open() }
        let attempts = StagingCounter()
        let session = DownloadTestSession { _ in
            let attempt = attempts.increment()
            if attempt == 2 { return .init(status: 404) }
            return .init(
                headers: ["Content-Type": "video/x-matroska"],
                body: body, chunkSize: 4, gateBeforeChunk: 1, gate: gate
            )
        }
        defer { session.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: session.session)
        let store = DownloadOptionsStore()
        defer { store.discardOriginal() }
        store.prepareOriginal(itemId: "m1", original: original, client: client)
        #expect(store.originalTransfer?.receivedBytes == 0)
        try await waitUntil("partial export") { store.originalTransfer?.receivedBytes == 4 }
        #expect(store.originalTransfer?.fraction == (knownSize ? 0.5 : nil))
        #expect(store.originalFileURL == nil)
        store.discardOriginal()
        #expect(store.originalTransfer == nil)
        try await waitUntil("cancelled export stopped") { !store.isDownloadingOriginal }
        store.prepareOriginal(itemId: "m1", original: original, client: client)
        try await waitUntil("failed export") { store.originalErrorMessage != nil }
        #expect(store.originalTransfer == nil)
        #expect(store.originalFileURL == nil)
        store.prepareOriginal(itemId: "m1", original: original, client: client)
        #expect(store.originalErrorMessage == nil)
        #expect(store.originalTransfer?.receivedBytes == 0)
        gate.open()
        try await waitUntil("validated export") { store.originalFileURL != nil }
        let staged = try #require(store.originalFileURL)
        #expect(try Data(contentsOf: staged) == body)
        #expect(store.originalTransfer == nil)
        store.finishSharing(staged)
        #expect(store.originalErrorMessage == nil)
        try await waitUntil("temporary cleanup") { stagedFiles(named: filename).isEmpty }
    }

    @Test("a second staging request while the first is in flight is ignored")
    func duplicateStagingRequestIsIgnored() async throws {
        let token = UUID().uuidString
        let filename = "duplicate-\(token).mkv"
        let bytes = Data("original-body".utf8)
        let requests = StagingCounter()
        let started = StagingFlag()
        let gate = DownloadTestGate()
        defer { gate.open() }
        let testSession = DownloadTestSession { request in
            guard request.url?.path == "/api/v1/items/m1/download/original" else {
                return .init(
                    status: 404,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
                )
            }
            _ = requests.increment()
            started.set()
            return .init(
                headers: [
                    "Content-Type": "video/x-matroska",
                    "Content-Length": String(bytes.count)
                ],
                body: bytes,
                beforeResponse: gate
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: testSession.session
        )
        let original = try decodeOriginal(filename: filename, size: bytes.count)
        let store = DownloadOptionsStore()

        store.prepareOriginal(itemId: "m1", original: original, client: client)
        try await waitUntil("first request started") { started.isSet }
        store.prepareOriginal(itemId: "m1", original: original, client: client)
        #expect(requests.count == 1)
        #expect(store.isDownloadingOriginal)

        gate.open()
        try await waitUntil("original staged") {
            store.originalFileURL != nil && !store.isDownloadingOriginal
        }
        let staged = try #require(store.originalFileURL)
        #expect(requests.count == 1)
        #expect(staged.lastPathComponent == filename)
        #expect(try Data(contentsOf: staged) == bytes)
        store.discardOriginal()
        #expect(store.originalFileURL == nil)
        try await waitUntil("staged cleanup") {
            !FileManager.default.fileExists(atPath: staged.path)
        }
    }

    @Test("unauthorized original staging expires the dialog and leaves no staged file")
    func unauthorizedOriginalStaging() async throws {
        let token = UUID().uuidString
        let filename = "unauthorized-\(token).mkv"
        let testSession = DownloadTestSession { request in
            guard request.url?.path == "/api/v1/items/m1/download/original" else {
                return .init(
                    status: 404,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
                )
            }
            return .init(
                status: 401,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"unauthorized","message":"expired"}"#.utf8)
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: testSession.session
        )
        let original = try decodeOriginal(filename: filename, size: 16)
        let store = DownloadOptionsStore()

        store.prepareOriginal(itemId: "m1", original: original, client: client)
        try await waitUntil("unauthorized original") {
            !store.isDownloadingOriginal && (store.authExpired || store.originalErrorMessage != nil)
        }

        #expect(store.originalFileURL == nil)
        #expect(store.authExpired)
        #expect(store.originalErrorMessage == MarinerError.unauthorized.localizedDescription)
        #expect(stagedFiles(named: filename).isEmpty)
        store.clearOriginalError()
        #expect(store.originalErrorMessage == nil)
        store.discardOriginal()
        #expect(!store.isDownloadingOriginal)
        #expect(store.originalFileURL == nil)
    }

    @Test("downloadFile replaces an existing destination atomically and leaves no part files on failure")
    func downloadFileReplacementCleanup() async throws {
        let folder = URL.temporaryDirectory
            .appendingPathComponent("mariner-download-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("existing.mp4")
        try Data("old-copy".utf8).write(to: destination)
        let replacement = Data("new-copy".utf8)
        let successSession = DownloadTestSession { _ in
            .init(
                headers: [
                    "Content-Type": "video/mp4",
                    "Content-Length": String(replacement.count)
                ],
                body: replacement
            )
        }
        defer { successSession.invalidate() }
        let successClient = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: successSession.session
        )

        try await successClient.downloadFile(downloadId: "d1", to: destination)
        #expect(try Data(contentsOf: destination) == replacement)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["existing.mp4"]
        )

        let failureSession = DownloadTestSession { _ in
            .init(
                status: 500,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"internal","message":"failed"}"#.utf8)
            )
        }
        defer { failureSession.invalidate() }
        let failureClient = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: failureSession.session
        )
        do {
            try await failureClient.downloadFile(downloadId: "d2", to: destination)
            Issue.record("expected download failure")
        } catch {
            #expect(error is MarinerError)
        }
        #expect(try Data(contentsOf: destination) == replacement)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["existing.mp4"]
        )
    }

    @Test("failed network original staging removes its temporary folder")
    func failedNetworkOriginalStaging() async throws {
        let token = UUID().uuidString
        let filename = "failed-\(token).mkv"
        let testSession = DownloadTestSession { request in
            guard request.url?.path == "/api/v1/items/m1/download/original" else {
                return .init(
                    status: 404,
                    headers: ["Content-Type": "application/json"],
                    body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
                )
            }
            return .init(
                status: 500,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"internal","message":"original unavailable"}"#.utf8)
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: testSession.session
        )

        do {
            _ = try await client.stageOriginalDownload(itemId: "m1", filename: filename)
            Issue.record("expected staging failure")
        } catch {
            #expect(error is MarinerError)
        }
        #expect(stagedFiles(named: filename).isEmpty)
    }
}
