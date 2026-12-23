import AVFoundation
import Foundation
import Testing
@testable import MarinerKit

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private final class LockedCounter: @unchecked Sendable {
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

private func syntheticWAVFixture() throws -> (data: Data, folder: URL) {
    let folder = URL.temporaryDirectory
        .appendingPathComponent("mariner-probe-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("fixture.wav")
    let sampleRate = 16_000.0
    let format = try #require(
        AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
    )
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(sampleRate)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let channel = try #require(buffer.floatChannelData)
    channel[0].update(repeating: 0, count: Int(frames))
    try file.write(from: buffer)
    return (try Data(contentsOf: url), folder)
}

@Suite("Offline media probe", .timeLimit(.minutes(1)))
struct OfflineMediaProbeTests {
    @Test("valid synthetic audio is playable while unsupported, corrupt and missing files are not")
    func probeClassification() async throws {
        let fixture = try syntheticWAVFixture()
        let folder = URL.temporaryDirectory
            .appendingPathComponent("mariner-probe-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: fixture.folder)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wav = fixture.folder.appendingPathComponent("fixture.wav")
        #expect(try await OfflineMediaProbe.shared.isPlayable(wav))

        let mkv = folder.appendingPathComponent("unsupported.mkv")
        try Data("not playable matroska bytes".utf8).write(to: mkv)
        #expect(try await !OfflineMediaProbe.shared.isPlayable(mkv))

        let corrupt = folder.appendingPathComponent("corrupt.mp4")
        try Data(repeating: 0xA5, count: 64).write(to: corrupt)
        #expect(try await !OfflineMediaProbe.shared.isPlayable(corrupt))

        let empty = folder.appendingPathComponent("empty.mp4")
        try Data().write(to: empty)
        #expect(try await !OfflineMediaProbe.shared.isPlayable(empty))

        let missing = folder.appendingPathComponent("missing.mp4")
        #expect(try await !OfflineMediaProbe.shared.isPlayable(missing))

        let directory = folder.appendingPathComponent("directory.mp4", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(try await !OfflineMediaProbe.shared.isPlayable(directory))

        let remote = try #require(URL(string: "https://example.test/remote.mp4"))
        #expect(try await !OfflineMediaProbe.shared.isPlayable(remote))
    }

    @Test("probe checks cancellation before awaiting AVFoundation")
    func probeCancellation() async throws {
        let fixture = try syntheticWAVFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await OfflineMediaProbe.shared.isPlayable(
                fixture.folder.appendingPathComponent("fixture.wav")
            )
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test("permission, protection and unknown system errors stay transient")
    func probeErrorClassification() {
        let cancelledAV = NSError(
            domain: AVFoundationErrorDomain,
            code: AVError.Code.operationCancelled.rawValue
        )
        #expect(OfflineMediaProbe.isCancellation(cancelledAV))
        #expect(OfflineMediaProbe.isCancellation(CancellationError()))
        #expect(OfflineMediaProbe.isCancellation(URLError(.cancelled)))

        let missingFile = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadNoSuchFileError
        )
        #expect(OfflineMediaProbe.isPermanentUnavailability(missingFile))
        let missingPOSIX = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
        #expect(OfflineMediaProbe.isPermanentUnavailability(missingPOSIX))
        let corruptMedia = NSError(
            domain: AVFoundationErrorDomain,
            code: AVError.Code.fileFailedToParse.rawValue
        )
        #expect(OfflineMediaProbe.isPermanentUnavailability(corruptMedia))

        let permission = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        #expect(!OfflineMediaProbe.isPermanentUnavailability(permission))
        let protectedFile = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        #expect(!OfflineMediaProbe.isPermanentUnavailability(protectedFile))
        #if os(iOS) || os(tvOS)
        let interrupted = NSError(
            domain: AVFoundationErrorDomain,
            code: AVError.Code.operationInterrupted.rawValue
        )
        #expect(!OfflineMediaProbe.isPermanentUnavailability(interrupted))
        #endif
        let unknownAV = NSError(domain: AVFoundationErrorDomain, code: -99999)
        #expect(!OfflineMediaProbe.isPermanentUnavailability(unknownAV))
        let unknownDomain = NSError(domain: "test.unknown", code: 1)
        #expect(!OfflineMediaProbe.isPermanentUnavailability(unknownDomain))
        let overflowingPOSIX = NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(Int32.max) + 1
        )
        #expect(!OfflineMediaProbe.isPermanentUnavailability(overflowingPOSIX))
    }
}

@MainActor
@Suite("Download playability and export", .timeLimit(.minutes(1)))
struct DownloadPlaybackExportTests {
    private let baseURL = URL(string: "https://mariner.test:7797")!
    private let root = URL.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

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

    private func decodeOriginal(
        filename: String,
        size: Int,
        contentType: String,
        container: String
    ) throws -> DownloadOriginal {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(
            DownloadOriginal.self,
            from: Data("""
            {"filename":"\(filename)","size_bytes":\(size),"content_type":"\(contentType)",
             "container":"\(container)"}
            """.utf8)
        )
    }

    private func client(
        bytes: Data,
        contentType: String,
        itemId: String = "m1",
        requests: LockedCounter? = nil
    ) -> (session: DownloadTestSession, client: MarinerClient) {
        let testSession = DownloadTestSession { request in
            if request.url?.path == "/api/v1/items/\(itemId)/download/original" {
                if let requests {
                    _ = requests.increment()
                }
                return .init(
                    headers: [
                        "Content-Type": contentType,
                        "Content-Length": String(bytes.count)
                    ],
                    body: bytes
                )
            }
            return .init(
                status: 404,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
            )
        }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: testSession.session
        )
        return (testSession, client)
    }

    private func makeStore(
        probe: DownloadsStore.PlaybackProbe? = nil
    ) -> DownloadsStore {
        DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: probe
        )
    }

    private func saveOriginal(
        store: DownloadsStore,
        client: MarinerClient,
        itemId: String = "m1",
        filename: String,
        bytes: Data,
        contentType: String,
        container: String
    ) async throws -> (item: DownloadItem, original: DownloadOriginal) {
        await store.restoreLocalCopies()
        let original = try decodeOriginal(
            filename: filename,
            size: bytes.count,
            contentType: contentType,
            container: container
        )
        let item = try #require(
            store.startOriginalDownload(
                itemId: itemId,
                title: "Fixture",
                original: original,
                client: client
            )
        )
        try await waitUntil("original save") { store.isSaved(item) }
        return (item, original)
    }

    @Test("playback validation state is observable by view reads")
    func playbackValidationIsObservable() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("stored-bytes".utf8)
        let network = client(bytes: bytes, contentType: "video/mp4")
        defer { network.session.invalidate() }
        let store = makeStore(probe: { _ in true })
        let saved = try await saveOriginal(
            store: store,
            client: network.client,
            filename: "fixture.mp4",
            bytes: bytes,
            contentType: "video/mp4",
            container: "mp4"
        )
        let changed = LockedFlag()
        withObservationTracking {
            _ = store.playbackValidationState(for: saved.item)
        } onChange: {
            changed.set()
        }
        await store.validatePlaybackIfNeeded(for: saved.item)
        #expect(store.playbackValidationState(for: saved.item) == .playable)
        #expect(changed.isSet)
    }

    @Test("restore does not probe, validation runs on demand off-main and coalesces")
    func onDemandValidationCoalesces() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("stored-bytes".utf8)
        let network = client(bytes: bytes, contentType: "video/mp4")
        defer { network.session.invalidate() }

        let gate = DownloadTestGate()
        let calls = LockedCounter()
        let mainThread = LockedFlag()
        let probe: DownloadsStore.PlaybackProbe = { _ in
            _ = calls.increment()
            if pthread_main_np() != 0 { mainThread.set() }
            await gate.wait()
            try Task.checkCancellation()
            return true
        }
        let store = makeStore(probe: probe)
        let saved = try await saveOriginal(
            store: store,
            client: network.client,
            filename: "fixture.mp4",
            bytes: bytes,
            contentType: "video/mp4",
            container: "mp4"
        )
        #expect(calls.count == 0)
        #expect(store.playbackValidationState(for: saved.item) == .notChecked)
        let unchecked = DownloadRowState(
            download: saved.item,
            isSaved: store.isSaved(saved.item),
            hasLocalFile: store.currentLocalFileURL(for: saved.item) != nil,
            playbackValidation: store.playbackValidationState(for: saved.item)
        )
        #expect(!unchecked.canPlayOffline)

        let relaunched = makeStore(probe: probe)
        await relaunched.restoreLocalCopies()
        #expect(calls.count == 0)
        let restored = try #require(relaunched.items.first)
        #expect(relaunched.playbackValidationState(for: restored) == .notChecked)

        let first = Task { @MainActor in
            await relaunched.validatePlaybackIfNeeded(for: restored)
        }
        let second = Task { @MainActor in
            await relaunched.validatePlaybackIfNeeded(for: restored)
        }
        try await waitUntil("probe started") {
            calls.count == 1
                && relaunched.playbackValidationState(for: restored) == .checking
        }
        let checking = DownloadRowState(
            download: restored,
            isSaved: true,
            hasLocalFile: true,
            playbackValidation: relaunched.playbackValidationState(for: restored)
        )
        #expect(checking.isCheckingOfflinePlayback)
        #expect(!checking.canPlayOffline)
        gate.open()
        await first.value
        await second.value
        #expect(calls.count == 1)
        #expect(!mainThread.isSet)
        #expect(relaunched.playbackValidationState(for: restored) == .playable)
        #expect(relaunched.playableLocalCopy(for: restored) != nil)
        let playable = DownloadRowState(
            download: restored,
            isSaved: true,
            hasLocalFile: true,
            playbackValidation: relaunched.playbackValidationState(for: restored)
        )
        #expect(playable.canPlayOffline)
        await relaunched.validatePlaybackIfNeeded(for: restored)
        #expect(calls.count == 1)
    }

    @Test("unsupported original is not playable, stays saved and can still be exported")
    func unsupportedOriginalStaysExportable() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("unsupported-mkv-bytes".utf8)
        let network = client(bytes: bytes, contentType: "video/x-matroska")
        defer { network.session.invalidate() }
        let store = makeStore()
        let saved = try await saveOriginal(
            store: store,
            client: network.client,
            filename: "arrival.mkv",
            bytes: bytes,
            contentType: "video/x-matroska",
            container: "mkv"
        )
        await store.validatePlaybackIfNeeded(for: saved.item)
        #expect(store.playbackValidationState(for: saved.item) == .unsupported)
        let state = DownloadRowState(
            download: saved.item,
            isSaved: store.isSaved(saved.item),
            hasLocalFile: store.currentLocalFileURL(for: saved.item) != nil,
            playbackValidation: store.playbackValidationState(for: saved.item)
        )
        #expect(!state.canPlayOffline)
        #expect(state.showsPlaybackGuidance)
        #expect(state.canExportOriginal)
        #expect(store.playableLocalCopy(for: saved.item) == nil)
        let savedURL = try #require(store.currentLocalFileURL(for: saved.item))
        #expect(try Data(contentsOf: savedURL) == bytes)

        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(!strings.downloads.playbackUnsupported.isEmpty)
            #expect(!strings.downloads.originalUnsupportedGuidance.isEmpty)
            #expect(!strings.downloads.exportOriginal.isEmpty)
        }

        let exportStore = DownloadOptionsStore()
        exportStore.prepareExport(
            from: savedURL,
            filename: "arrival.mkv",
            expectedBytes: bytes.count
        )
        for _ in 0..<500 where exportStore.originalFileURL == nil
            && exportStore.isDownloadingOriginal {
            try await Task.sleep(for: .milliseconds(10))
        }
        let exported = try #require(exportStore.originalFileURL)
        #expect(exported != savedURL)
        #expect(exported.lastPathComponent == "arrival.mkv")
        #expect(try Data(contentsOf: exported) == bytes)
        let exportFolder = exported.deletingLastPathComponent()
        exportStore.discardOriginal()
        #expect(exportStore.originalFileURL == nil)
        try await waitUntil("export cleanup") {
            !FileManager.default.fileExists(atPath: exportFolder.path)
        }
        #expect(!FileManager.default.fileExists(atPath: exported.path))
        #expect(try Data(contentsOf: savedURL) == bytes)
    }

    @Test("valid synthetic original validates playable and survives relaunch")
    func validOriginalValidatesPlayable() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try syntheticWAVFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let network = client(bytes: fixture.data, contentType: "audio/wav")
        defer { network.session.invalidate() }
        let store = makeStore()
        let saved = try await saveOriginal(
            store: store,
            client: network.client,
            filename: "fixture.wav",
            bytes: fixture.data,
            contentType: "audio/wav",
            container: "wav"
        )
        await store.validatePlaybackIfNeeded(for: saved.item)
        #expect(store.playbackValidationState(for: saved.item) == .playable)
        let state = DownloadRowState(
            download: saved.item,
            isSaved: true,
            hasLocalFile: true,
            playbackValidation: store.playbackValidationState(for: saved.item)
        )
        #expect(state.canPlayOffline)
        #expect(store.playableLocalCopy(for: saved.item) != nil)

        let relaunched = makeStore()
        await relaunched.restoreLocalCopies()
        let restored = try #require(relaunched.items.first)
        #expect(relaunched.playbackValidationState(for: restored) == .notChecked)
        await relaunched.validatePlaybackIfNeeded(for: restored)
        #expect(relaunched.playbackValidationState(for: restored) == .playable)
        #expect(relaunched.playableLocalCopy(for: restored) != nil)
    }

    @Test("transient probe failure can be retried explicitly without deleting bytes")
    func transientFailureRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("stored-bytes".utf8)
        let network = client(bytes: bytes, contentType: "video/mp4")
        defer { network.session.invalidate() }
        let calls = LockedCounter()
        let probe: DownloadsStore.PlaybackProbe = { _ in
            if calls.increment() == 1 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
            }
            return true
        }
        let store = makeStore(probe: probe)
        let saved = try await saveOriginal(
            store: store,
            client: network.client,
            filename: "fixture.mp4",
            bytes: bytes,
            contentType: "video/mp4",
            container: "mp4"
        )
        await store.validatePlaybackIfNeeded(for: saved.item)
        #expect(store.playbackValidationState(for: saved.item) == .failed)
        let failed = DownloadRowState(
            download: saved.item,
            isSaved: true,
            hasLocalFile: true,
            playbackValidation: store.playbackValidationState(for: saved.item)
        )
        #expect(!failed.canPlayOffline)
        #expect(failed.canRetryPlaybackValidation)
        let savedURL = try #require(store.currentLocalFileURL(for: saved.item))
        #expect(try Data(contentsOf: savedURL) == bytes)

        await store.validatePlaybackIfNeeded(for: saved.item)
        #expect(calls.count == 1)
        await store.retryPlaybackValidation(for: saved.item)
        #expect(calls.count == 2)
        #expect(store.playbackValidationState(for: saved.item) == .playable)
        #expect(store.playableLocalCopy(for: saved.item) != nil)
    }

    @Test("invalidation cancels the probe and ignores stale completion")
    func validationCancellation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("stored-bytes".utf8)
        let network = client(bytes: bytes, contentType: "video/mp4")
        defer { network.session.invalidate() }
        let gate = DownloadTestGate()
        let calls = LockedCounter()
        let cancelled = LockedFlag()
        let probe: DownloadsStore.PlaybackProbe = { _ in
            _ = calls.increment()
            return try await withTaskCancellationHandler {
                await gate.wait()
                try Task.checkCancellation()
                return true
            } onCancel: {
                cancelled.set()
            }
        }
        let store = makeStore(probe: probe)
        let saved = try await saveOriginal(
            store: store,
            client: network.client,
            filename: "fixture.mp4",
            bytes: bytes,
            contentType: "video/mp4",
            container: "mp4"
        )
        let validation = Task { @MainActor in
            await store.validatePlaybackIfNeeded(for: saved.item)
        }
        try await waitUntil("probe started") {
            calls.count == 1
                && store.playbackValidationState(for: saved.item) == .checking
        }
        store.invalidate()
        try await waitUntil("probe cancellation handled") { cancelled.isSet }
        gate.open()
        await validation.value
        #expect(store.items.isEmpty)
        #expect(store.playbackValidationState(for: saved.item) == .notChecked)
    }

    @Test("deleting and resaving fences an old probe result from the new generation")
    func validationGenerationFence() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("stored-bytes".utf8)
        let network = client(bytes: bytes, contentType: "video/mp4")
        defer { network.session.invalidate() }
        let gate = DownloadTestGate()
        let calls = LockedCounter()
        let probe: DownloadsStore.PlaybackProbe = { _ in
            if calls.increment() == 1 {
                return await withTaskCancellationHandler {
                    await gate.wait()
                    return true
                } onCancel: {}
            }
            return false
        }
        let store = makeStore(probe: probe)
        let saved = try await saveOriginal(
            store: store,
            client: network.client,
            filename: "fixture.mp4",
            bytes: bytes,
            contentType: "video/mp4",
            container: "mp4"
        )
        let oldValidation = Task { @MainActor in
            await store.validatePlaybackIfNeeded(for: saved.item)
        }
        try await waitUntil("old probe started") {
            calls.count == 1
                && store.playbackValidationState(for: saved.item) == .checking
        }
        await store.delete(saved.item, client: network.client)
        #expect(store.items.isEmpty)
        let resaved = try #require(
            store.startOriginalDownload(
                itemId: "m1",
                title: "Fixture",
                original: saved.original,
                client: network.client
            )
        )
        try await waitUntil("resaved original") { store.isSaved(resaved) }
        #expect(store.localCopyToken(for: resaved) != nil)
        gate.open()
        await oldValidation.value
        #expect(store.playbackValidationState(for: resaved) == .notChecked)
        #expect(store.playableLocalCopy(for: resaved) == nil)
        await store.validatePlaybackIfNeeded(for: resaved)
        #expect(calls.count == 2)
        #expect(store.playbackValidationState(for: resaved) == .unsupported)
        #expect(store.playableLocalCopy(for: resaved) == nil)
    }

    @Test("export uses saved copy with no second download and dismissal removes only temp")
    func savedExportAvoidsDuplicateNetworkAndPreservesPublishedFile() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("original-export-bytes".utf8)
        let requests = LockedCounter()
        let network = client(
            bytes: bytes,
            contentType: "video/x-matroska",
            requests: requests
        )
        defer { network.session.invalidate() }
        let store = makeStore()
        let saved = try await saveOriginal(
            store: store,
            client: network.client,
            filename: "../../arrival final.mkv",
            bytes: bytes,
            contentType: "video/x-matroska",
            container: "mkv"
        )
        let savedURL = try #require(store.currentLocalFileURL(for: saved.item))
        #expect(requests.count == 1)

        let optionsStore = DownloadOptionsStore()
        optionsStore.prepareOriginal(
            itemId: "m1",
            original: saved.original,
            client: network.client,
            savedFileURL: savedURL
        )
        for _ in 0..<500 where optionsStore.originalFileURL == nil
            && optionsStore.isDownloadingOriginal {
            try await Task.sleep(for: .milliseconds(10))
        }
        let exported = try #require(optionsStore.originalFileURL)
        #expect(requests.count == 1)
        #expect(exported != savedURL)
        #expect(exported.lastPathComponent == "arrival final.mkv")
        #expect(exported.pathComponents.contains("MarinerOriginalDownload"))
        #expect(try Data(contentsOf: exported) == bytes)
        let exportFolder = exported.deletingLastPathComponent()

        optionsStore.discardOriginal()
        #expect(optionsStore.originalFileURL == nil)
        try await waitUntil("export cleanup") {
            !FileManager.default.fileExists(atPath: exportFolder.path)
        }
        #expect(!FileManager.default.fileExists(atPath: exported.path))
        #expect(FileManager.default.fileExists(atPath: savedURL.path))
        #expect(try Data(contentsOf: savedURL) == bytes)

        MarinerClient.removeStagedOriginalFile(at: savedURL)
        #expect(FileManager.default.fileExists(atPath: savedURL.path))
        #expect(try Data(contentsOf: savedURL) == bytes)

        let relaunched = makeStore()
        await relaunched.restoreLocalCopies()
        let restored = try #require(relaunched.items.first)
        let restoredURL = try #require(relaunched.currentLocalFileURL(for: restored))
        optionsStore.prepareExport(
            from: restoredURL,
            filename: "../other.mkv",
            expectedBytes: bytes.count
        )
        for _ in 0..<500 where optionsStore.originalFileURL == nil
            && optionsStore.isDownloadingOriginal {
            try await Task.sleep(for: .milliseconds(10))
        }
        let secondExport = try #require(optionsStore.originalFileURL)
        #expect(requests.count == 1)
        #expect(secondExport.lastPathComponent == "other.mkv")
        let secondFolder = secondExport.deletingLastPathComponent()
        optionsStore.discardOriginal()
        #expect(optionsStore.originalFileURL == nil)
        try await waitUntil("second export cleanup") {
            !FileManager.default.fileExists(atPath: secondFolder.path)
        }
        #expect(FileManager.default.fileExists(atPath: restoredURL.path))
        #expect(try Data(contentsOf: restoredURL) == bytes)
    }

    @Test("cancelling a network export cleans its temporary staging copy")
    func exportCancellationCleanup() async throws {
        let token = UUID().uuidString
        let filename = "cancel-\(token).mkv"
        let gate = DownloadTestGate()
        let started = LockedFlag()
        let stopped = LockedFlag()
        let bytes = Data("blocked-export".utf8)
        let testSession = DownloadTestSession { request in
            guard request.url?.path == "/api/v1/items/m1/download/original" else {
                return .init(
                    status: 404,
                    headers: ["Content-Type": "application/json"],
                    body: Data("{}".utf8)
                )
            }
            started.set()
            return .init(
                headers: [
                    "Content-Type": "video/x-matroska",
                    "Content-Length": String(bytes.count)
                ],
                body: bytes,
                beforeResponse: gate,
                onStop: { stopped.set() }
            )
        }
        defer { testSession.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: testSession.session
        )
        let original = try decodeOriginal(
            filename: filename,
            size: bytes.count,
            contentType: "video/x-matroska",
            container: "mkv"
        )
        let exportStore = DownloadOptionsStore()
        exportStore.prepareOriginal(
            itemId: "m1",
            original: original,
            client: client
        )
        try await waitUntil("export request started") { started.isSet }
        exportStore.discardOriginal()
        #expect(exportStore.isDownloadingOriginal)
        gate.open()
        try await waitUntil("export cancellation handled") {
            stopped.isSet && !exportStore.isDownloadingOriginal
        }
        #expect(exportStore.originalFileURL == nil)
        #expect(exportStore.originalErrorMessage == nil)
        #expect(!exportStore.isDownloadingOriginal)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarinerOriginalDownload", isDirectory: true)
        try await waitUntil("staged export cleanup") {
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: nil
            ) else { return true }
            for case let url as URL in enumerator {
                if url.lastPathComponent == filename { return false }
            }
            return true
        }
    }

    @Test("local export staging rejects empty, missing and mismatched files")
    func localExportValidation() throws {
        let folder = URL.temporaryDirectory
            .appendingPathComponent("mariner-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mkv")
        let bytes = Data("source".utf8)
        try bytes.write(to: source)
        #expect(throws: MarinerError.invalidResponse) {
            _ = try MarinerClient.stageOriginalExport(
                from: source,
                filename: "source.mkv",
                expectedBytes: bytes.count + 1
            )
        }
        #expect(throws: MarinerError.invalidResponse) {
            _ = try MarinerClient.stageOriginalExport(
                from: folder.appendingPathComponent("missing.mkv"),
                filename: "missing.mkv"
            )
        }
        let empty = folder.appendingPathComponent("empty.mkv")
        try Data().write(to: empty)
        #expect(throws: MarinerError.invalidResponse) {
            _ = try MarinerClient.stageOriginalExport(
                from: empty,
                filename: "empty.mkv"
            )
        }
        let staged = try MarinerClient.stageOriginalExport(
            from: source,
            filename: "../source.mkv",
            expectedBytes: bytes.count
        )
        defer { MarinerClient.removeStagedOriginalFile(at: staged) }
        #expect(staged.lastPathComponent == "source.mkv")
        #expect(try Data(contentsOf: staged) == bytes)
        #expect(try Data(contentsOf: source) == bytes)
    }
}
