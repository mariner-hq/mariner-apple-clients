import Foundation
import Testing
@testable import MarinerKit

private final class LifecycleCounter: @unchecked Sendable {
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

private final class LifecycleFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private final class LifecycleBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?

    func set(_ value: Value) { lock.withLock { self.value = value } }
    func get() -> Value? { lock.withLock { value } }
}

private final class LifecycleFailures: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int

    init(_ remaining: Int) { self.remaining = remaining }

    func consume() -> Bool {
        lock.withLock {
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
    }
}

private func lifecyclePOSIX(_ code: Int32) -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(code))
}

@MainActor
@Suite("Original staging lifecycle", .timeLimit(.minutes(1)))
struct DownloadStagingLifecycleTests {
    private let baseURL = URL(string: "https://mariner.test:7797")!

    private func temporaryFolder() throws -> URL {
        let folder = URL.temporaryDirectory
            .appendingPathComponent("mariner-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func lifecycleStaging(
        root: URL,
        prepare: OriginalStaging.URLOperation? = nil,
        protect: OriginalStaging.URLOperation? = nil,
        copy: OriginalStaging.CopyOperation? = nil,
        remove: OriginalStaging.URLOperation? = nil,
        inspect: OriginalStaging.InspectOperation? = nil
    ) -> OriginalStaging {
        let system = OriginalStaging.system
        return OriginalStaging(
            root: root,
            prepare: prepare ?? system.prepare,
            protect: protect ?? system.protect,
            copy: copy ?? system.copy,
            remove: remove ?? system.remove,
            inspect: inspect ?? system.inspect
        )
    }

    private func folders(in root: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        )) ?? []
    }

    @MainActor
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

    @Test("setup failure after folder creation removes the folder and retries cleanup")
    func setupFailureCleansCreatedFolder() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data("setup-leak-source".utf8)
        try bytes.write(to: source)
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let removals = LifecycleCounter()
        let staging = lifecycleStaging(
            root: root,
            prepare: { url in
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                if url.path != root.path {
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
                }
            },
            protect: { _ in },
            copy: { _, _ in },
            remove: { url in
                if removals.increment() == 1 {
                    throw lifecyclePOSIX(EIO)
                }
                try FileManager.default.removeItem(at: url)
            }
        )
        do {
            _ = try MarinerClient.stageOriginalExport(
                from: source,
                filename: "setup.mkv",
                expectedBytes: bytes.count,
                staging: staging
            )
            Issue.record("expected setup failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
        }
        #expect(removals.count == 2)
        #expect(folders(in: root).isEmpty)
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test("download setup failure after folder creation leaves no owned folder")
    func downloadSetupFailureCleansCreatedFolder() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let staging = lifecycleStaging(
            root: root,
            prepare: { url in
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                if url.path != root.path {
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
                }
            },
            protect: { _ in }
        )
        let client = MarinerClient(baseURL: baseURL, token: "t")
        do {
            _ = try await client.stageOriginalDownload(
                itemId: "m1",
                filename: "setup.mkv",
                staging: staging
            )
            Issue.record("expected setup failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
        }
        #expect(folders(in: root).isEmpty)
    }

    @Test("chunked copy observes cancellation between chunks, removes partials and preserves the source")
    func chunkedCopyCancellation() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data(repeating: 0x6B, count: 40)
        try bytes.write(to: source)
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let chunks = LifecycleCounter()
        let staging = lifecycleStaging(
            root: root,
            copy: { source, destination in
                try OriginalStaging.copyFile(
                    from: source,
                    to: destination,
                    chunkSize: 4
                ) {
                    if chunks.increment() == 2 {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
            }
        )
        let task = Task {
            try MarinerClient.stageOriginalExport(
                from: source,
                filename: "cancel.mkv",
                expectedBytes: bytes.count,
                staging: staging
            )
        }
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(chunks.count == 2)
        #expect(folders(in: root).isEmpty)
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test("discarding during a copy keeps staging active until stop and prevents overlap")
    func discardDuringCopyDrains() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data("mid-copy-source-bytes".utf8)
        try bytes.write(to: source)
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let attempts = LifecycleCounter()
        let started = LifecycleFlag()
        let release = DispatchSemaphore(value: 0)
        defer {
            release.signal()
            release.signal()
        }
        let staging = lifecycleStaging(
            root: root,
            copy: { source, destination in
                if attempts.increment() == 1 {
                    try Data("partial".utf8).write(to: destination)
                    started.set()
                    release.wait()
                    try Task.checkCancellation()
                } else {
                    try FileManager.default.copyItem(at: source, to: destination)
                }
            }
        )
        let cleanup = StagedOriginalCleanup(
            root: root,
            removeItem: { try FileManager.default.removeItem(at: $0) }
        )
        let store = DownloadOptionsStore(staging: staging, cleanup: cleanup)

        store.prepareExport(from: source, filename: "midcopy.mkv", expectedBytes: bytes.count)
        try await waitUntil("copy started") { started.isSet }
        #expect(store.isDownloadingOriginal)
        store.discardOriginal()
        #expect(store.isDownloadingOriginal)
        #expect(store.originalFileURL == nil)
        store.prepareExport(from: source, filename: "overlap.mkv", expectedBytes: bytes.count)
        #expect(attempts.count == 1)
        #expect(store.isDownloadingOriginal)
        release.signal()
        try await waitUntil("copy cancellation drained") { !store.isDownloadingOriginal }
        #expect(store.originalFileURL == nil)
        #expect(store.originalErrorMessage == nil)
        #expect(attempts.count == 1)
        #expect(folders(in: root).isEmpty)
        #expect(try Data(contentsOf: source) == bytes)

        store.prepareExport(from: source, filename: "after.mkv", expectedBytes: bytes.count)
        try await waitUntil("next export staged") {
            store.originalFileURL != nil && !store.isDownloadingOriginal
        }
        let next = try #require(store.originalFileURL)
        #expect(next.lastPathComponent == "after.mkv")
        #expect(try Data(contentsOf: next) == bytes)
        #expect(attempts.count == 2)
        let nextFolder = next.deletingLastPathComponent()
        store.discardOriginal()
        #expect(store.originalFileURL == nil)
        try await waitUntil("next export cleanup") {
            !FileManager.default.fileExists(atPath: nextFolder.path)
        }
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test("a stale late attempt is cleaned without replacing or deleting the active share")
    func staleAttemptFencing() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data("active-share-source".utf8)
        try bytes.write(to: source)
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let gate = DownloadTestGate()
        defer { gate.open() }
        let attempts = LifecycleCounter()
        let staleURL = LifecycleBox<URL>()
        let staging = lifecycleStaging(root: root)
        let cleanup = StagedOriginalCleanup(
            root: root,
            removeItem: { try FileManager.default.removeItem(at: $0) }
        )
        let store = DownloadOptionsStore(
            staging: staging,
            cleanup: cleanup,
            stageExport: { source, filename, expectedBytes in
                if attempts.increment() == 1 {
                    await gate.wait()
                    let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let url = folder.appendingPathComponent(filename)
                    try Data("stale-late-copy".utf8).write(to: url)
                    staleURL.set(url)
                    return url
                }
                return try MarinerClient.stageOriginalExport(
                    from: source,
                    filename: filename,
                    expectedBytes: expectedBytes,
                    staging: staging
                )
            }
        )

        store.prepareExport(from: source, filename: "stale.mkv", expectedBytes: bytes.count)
        try await waitUntil("first attempt started") { attempts.count == 1 }
        store.discardOriginal()
        #expect(store.isDownloadingOriginal)
        #expect(store.originalFileURL == nil)
        store.prepareExport(from: source, filename: "overlap.mkv", expectedBytes: bytes.count)
        #expect(attempts.count == 1)
        gate.open()
        try await waitUntil("stale attempt drained") {
            guard !store.isDownloadingOriginal, let stale = staleURL.get() else { return false }
            return !FileManager.default.fileExists(atPath: stale.path)
        }
        let oldURL = try #require(staleURL.get())
        #expect(store.originalFileURL == nil)
        #expect(store.originalErrorMessage == nil)
        #expect(folders(in: root).isEmpty)

        store.prepareExport(from: source, filename: "active.mkv", expectedBytes: bytes.count)
        try await waitUntil("active export staged") {
            store.originalFileURL != nil && !store.isDownloadingOriginal
        }
        let activeURL = try #require(store.originalFileURL)
        let activeFolder = activeURL.deletingLastPathComponent()
        #expect(activeURL != oldURL)
        #expect(try Data(contentsOf: activeURL) == bytes)
        #expect(try Data(contentsOf: source) == bytes)

        store.finishSharing(oldURL, failed: true)
        #expect(store.originalFileURL == activeURL)
        #expect(store.originalErrorMessage == nil)
        #expect(FileManager.default.fileExists(atPath: activeURL.path))
        store.finishSharing(activeURL)
        #expect(store.originalFileURL == nil)
        try await waitUntil("active share cleanup") {
            !FileManager.default.fileExists(atPath: activeFolder.path)
        }
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test("cleanup runs off-main, retries pending failures and logs without paths")
    func cleanupOffMainAndRecovery() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let firstFolder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let secondFolder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: firstFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
        let firstFile = firstFolder.appendingPathComponent("first.mkv")
        let secondFile = secondFolder.appendingPathComponent("second.mkv")
        try Data("first".utf8).write(to: firstFile)
        try Data("second".utf8).write(to: secondFile)
        let outsideFolder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: outsideFolder, withIntermediateDirectories: true)
        let outsideFile = outsideFolder.appendingPathComponent("outside.mkv")
        try Data("outside".utf8).write(to: outsideFile)

        let failures = LifecycleFailures(2)
        let logged = LifecycleCounter()
        let ranOnMain = LifecycleFlag()
        let cleanup = StagedOriginalCleanup(
            root: root,
            removeItem: { url in
                if pthread_main_np() != 0 { ranOnMain.set() }
                if failures.consume() { throw lifecyclePOSIX(EACCES) }
                try FileManager.default.removeItem(at: url)
            },
            logFailure: { _ = logged.increment() }
        )

        let firstResult = await cleanup.discard(firstFile)
        #expect(!firstResult)
        #expect(FileManager.default.fileExists(atPath: firstFolder.path))
        #expect(await cleanup.pendingCount == 1)
        #expect(logged.count == 1)
        #expect(!ranOnMain.isSet)

        let secondResult = await cleanup.discard(secondFile)
        #expect(secondResult)
        #expect(!FileManager.default.fileExists(atPath: firstFolder.path))
        #expect(!FileManager.default.fileExists(atPath: secondFolder.path))
        #expect(await cleanup.pendingCount == 0)
        #expect(logged.count == 1)
        #expect(!ranOnMain.isSet)

        let outsideResult = await cleanup.discard(outsideFile)
        #expect(outsideResult)
        #expect(FileManager.default.fileExists(atPath: outsideFile.path))
    }

    @Test("completed share cleanup runs off the main actor and preserves the source")
    func completedShareCleanupOffMain() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data("completed-share-source".utf8)
        try bytes.write(to: source)
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let ranOnMain = LifecycleFlag()
        let staging = lifecycleStaging(root: root)
        let cleanup = StagedOriginalCleanup(
            root: root,
            removeItem: { url in
                if pthread_main_np() != 0 { ranOnMain.set() }
                try FileManager.default.removeItem(at: url)
            }
        )
        let store = DownloadOptionsStore(staging: staging, cleanup: cleanup)
        store.prepareExport(from: source, filename: "share.mkv", expectedBytes: bytes.count)
        try await waitUntil("share staged") {
            store.originalFileURL != nil && !store.isDownloadingOriginal
        }
        let staged = try #require(store.originalFileURL)
        let folderURL = staged.deletingLastPathComponent()
        store.discardOriginal()
        #expect(store.originalFileURL == nil)
        try await waitUntil("share cleanup") {
            !FileManager.default.fileExists(atPath: folderURL.path)
        }
        #expect(!ranOnMain.isSet)
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test("network staging failure cleanup runs off the main actor")
    func networkStagingFailureCleanupOffMain() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("staging-root", isDirectory: true)
        let body = Data("network-cleanup-body".utf8)
        let testSession = DownloadTestSession { _ in
            .init(
                headers: [
                    "Content-Type": "video/x-matroska",
                    "Content-Length": String(body.count)
                ],
                body: body
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: testSession.session
        )
        let ranOnMain = LifecycleFlag()
        let staging = lifecycleStaging(
            root: root,
            prepare: { url in
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            },
            protect: { _ in throw lifecyclePOSIX(EACCES) },
            remove: { url in
                if pthread_main_np() != 0 { ranOnMain.set() }
                try FileManager.default.removeItem(at: url)
            }
        )
        do {
            _ = try await client.stageOriginalDownload(
                itemId: "m1",
                filename: "failure.mkv",
                staging: staging
            )
            Issue.record("expected local storage failure")
        } catch {
            #expect(error as? DownloadTransferError == .localStorageFailed)
        }
        #expect(folders(in: root).isEmpty)
        #expect(!ranOnMain.isSet)
    }
}
