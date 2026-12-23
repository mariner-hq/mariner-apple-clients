import Foundation
import Testing
@testable import MarinerKit

private final class EligibilityTestCounter: @unchecked Sendable {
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

private final class EligibilityTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private struct EligibilityTestRecord: Codable {
    let item: DownloadItem
    let bytes: Int
}

private enum EligibilityProbeError: Error {
    case transient
}

@discardableResult
private func seedEligibilityCopy(
    root: URL,
    itemID: String = "movie",
    downloadID: String,
    title: String = "Rendition",
    createdAt: Int,
    isOriginal: Bool = false,
    container: String = "mp4",
    data: Data = Data("rendition-bytes".utf8)
) throws -> URL {
    let folder = root.appendingPathComponent(itemID, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let tier = isOriginal ? "original" : "720p"
    let job = isOriginal ? #","job_id":"local-original""# : ""
    let item = try decoder.decode(DownloadItem.self, from: Data("""
    {"id":"\(downloadID)","user_id":"u1","media_item_id":"\(itemID)",\
    "title":"\(title)","status":"ready","tier_name":"\(tier)","container":"\(container)",\
    "video_codec":"h264","audio_codec":"aac","estimated_bytes":\(data.count),\
    "file_size":\(data.count),"created_at":\(createdAt)\(job)}
    """.utf8))
    let diskName = "copy_\(OfflineDownloads.digest(downloadID))"
    let mediaURL = folder.appendingPathComponent("\(diskName).\(item.fileExtension)")
    try data.write(to: mediaURL)
    try JSONEncoder()
        .encode(EligibilityTestRecord(item: item, bytes: data.count))
        .write(to: folder.appendingPathComponent("\(diskName).json"))
    return mediaURL
}

private func eligibilityURLMatches(_ url: URL, downloadID: String) -> Bool {
    url.lastPathComponent.contains("copy_\(OfflineDownloads.digest(downloadID))")
}

private func eligibilityTemporaryRoot() -> URL {
    let root = URL.temporaryDirectory
        .appendingPathComponent("mariner-eligibility-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func decodeEligibilityOriginal(
    filename: String = "fresh.mkv",
    size: Int,
    contentType: String = "video/x-matroska",
    container: String = "mkv"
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

@MainActor
@Suite("Offline playback eligibility", .timeLimit(.minutes(1)))
struct OfflinePlaybackEligibilityTests {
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

    @Test("mixed renditions keep raw management lookup and select the newest validated playable copy")
    func mixedRenditionSelection() async throws {
        let root = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedEligibilityCopy(root: root, downloadID: "d-old", createdAt: 100)
        try seedEligibilityCopy(root: root, downloadID: "d-new", createdAt: 200)
        let calls = EligibilityTestCounter()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                _ = calls.increment()
                return eligibilityURLMatches(url, downloadID: "d-old")
            }
        )
        await store.restoreLocalCopies()

        let rawNew = try #require(store.localURL(for: "movie", downloadID: "d-new"))
        let rawOld = try #require(store.localURL(for: "movie", downloadID: "d-old"))
        #expect(store.localURL(for: "movie") == rawNew)
        #expect(store.localDownloadID(for: "movie") == "d-new")
        #expect(store.localFiles["movie"] == rawNew)
        #expect(store.playableLocalCopy(for: "movie") == nil)
        #expect(store.playableLocalDownloadID(for: "movie") == nil)
        #expect(store.playbackSummary(for: "movie")?.validation == .notChecked)
        #expect(calls.count == 0)

        await store.validatePlaybackIfNeeded(for: "movie")
        #expect(calls.count == 2)
        let newer = try #require(store.items.first { $0.id == "d-new" })
        let older = try #require(store.items.first { $0.id == "d-old" })
        #expect(store.playbackValidationState(for: newer) == .unsupported)
        #expect(store.playbackValidationState(for: older) == .playable)
        let selected = try #require(store.playableLocalCopy(for: "movie"))
        #expect(selected.downloadID == "d-old")
        #expect(selected.url == rawOld)
        #expect(store.playableLocalDownloadID(for: "movie") == "d-old")
        #expect(store.playableLocalCopy(for: "movie", downloadID: "d-new") == nil)
        #expect(store.playableLocalCopy(for: "movie", downloadID: "d-old")?.downloadID == "d-old")
        #expect(store.localDownloadID(for: "movie") == "d-new")
        #expect(store.localURL(for: "movie", downloadID: "d-new") == rawNew)
        let summary = try #require(store.playbackSummary(for: "movie"))
        #expect(summary.playableDownloadID == "d-old")
        #expect(summary.validation == .playable)
        #expect(summary.hasSavedCopies)

        await store.validatePlaybackIfNeeded(for: "movie")
        #expect(calls.count == 2)

        let missing = MediaItem(
            id: "movie",
            libraryId: "movies",
            title: "Film",
            missingSince: 1_700_000_000
        )
        let eligibility = store.itemActionEligibility(for: missing, libraryType: "movie")
        #expect(eligibility.hasLocalCopy)
        #expect(eligibility.canPlay)
        #expect(eligibility.playsOfflineCopyOnly)
        #expect(store.cardActionEligibility(for: missing, libraryType: "movie").playsOfflineCopyOnly)
        let entry = LibraryEntry.movie(missing)
        #expect(store.cardActionEligibility(for: entry, libraryType: "movie").canPlay)
    }

    @Test("item validation stops at the newest playable rendition and explicit ids check only that copy")
    func boundedValidationAndExactCopy() async throws {
        let root = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedEligibilityCopy(root: root, downloadID: "d-old", createdAt: 100)
        try seedEligibilityCopy(root: root, downloadID: "d-new", createdAt: 200)
        let calls = EligibilityTestCounter()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = calls.increment()
                return true
            }
        )
        await store.restoreLocalCopies()

        await store.validatePlaybackIfNeeded(for: "movie", downloadID: "d-old")
        #expect(calls.count == 1)
        #expect(store.playableLocalDownloadID(for: "movie") == "d-old")
        #expect(store.playableLocalCopy(for: "movie", downloadID: "d-new") == nil)
        let newer = try #require(store.items.first { $0.id == "d-new" })
        #expect(store.playbackValidationState(for: newer) == .notChecked)

        await store.validatePlaybackIfNeeded(for: "movie", downloadID: "d-new")
        #expect(calls.count == 2)
        #expect(store.playableLocalDownloadID(for: "movie") == "d-new")
        #expect(store.playableLocalCopy(for: "movie", downloadID: "d-old")?.downloadID == "d-old")

        let freshRoot = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: freshRoot) }
        try seedEligibilityCopy(root: freshRoot, downloadID: "d-old", createdAt: 100)
        try seedEligibilityCopy(root: freshRoot, downloadID: "d-new", createdAt: 200)
        let boundedCalls = EligibilityTestCounter()
        let bounded = DownloadsStore(
            directory: freshRoot,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = boundedCalls.increment()
                return true
            }
        )
        await bounded.restoreLocalCopies()
        await bounded.validatePlaybackIfNeeded(for: "movie")
        #expect(boundedCalls.count == 1)
        #expect(bounded.playableLocalDownloadID(for: "movie") == "d-new")
        let older = try #require(bounded.items.first { $0.id == "d-old" })
        #expect(bounded.playbackValidationState(for: older) == .notChecked)

        await bounded.validatePlaybackIfNeeded(for: "other", downloadID: "d-old")
        #expect(boundedCalls.count == 1)
        await bounded.validatePlaybackIfNeeded(for: "movie", downloadID: "missing")
        #expect(boundedCalls.count == 1)
    }

    @Test("unsupported original stays exportable while eligibility excludes it")
    func unsupportedOriginalEligibility() async throws {
        let root = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("unsupported-original".utf8)
        let mediaURL = try seedEligibilityCopy(
            root: root,
            downloadID: "original-movie",
            createdAt: 100,
            isOriginal: true,
            container: "mkv",
            data: bytes
        )
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in false }
        )
        await store.restoreLocalCopies()
        let expectedURL = mediaURL.resolvingSymlinksInPath()
        #expect(
            store.localURL(for: "movie", downloadID: "original-movie")?
                .resolvingSymlinksInPath() == expectedURL
        )
        #expect(
            store.currentLocalFileURL(for: store.items[0])?
                .resolvingSymlinksInPath() == expectedURL
        )
        #expect(store.playableLocalCopy(for: "movie") == nil)

        await store.validatePlaybackIfNeeded(for: "movie")
        let summary = try #require(store.playbackSummary(for: "movie"))
        #expect(summary.playableDownloadID == nil)
        #expect(summary.validation == .unsupported)
        #expect(summary.isOriginalCopy)
        #expect(store.playableLocalCopy(for: "movie") == nil)
        #expect(store.playableLocalDownloadID(for: "movie") == nil)
        #expect(try Data(contentsOf: try #require(store.currentLocalFileURL(for: store.items[0]))) == bytes)

        let missing = MediaItem(
            id: "movie",
            libraryId: "movies",
            title: "Film",
            missingSince: 1_700_000_000
        )
        let eligibility = store.itemActionEligibility(for: missing, libraryType: "movie")
        #expect(!eligibility.hasLocalCopy)
        #expect(!eligibility.canPlay)
        #expect(!eligibility.playsOfflineCopyOnly)
        let card = store.cardActionEligibility(for: missing, libraryType: "movie")
        #expect(!card.canPlay)
        #expect(!card.playsOfflineCopyOnly)

        let present = MediaItem(id: "movie", libraryId: "movies", title: "Film")
        let presentEligibility = store.itemActionEligibility(for: present, libraryType: "movie")
        #expect(!presentEligibility.hasLocalCopy)
        #expect(presentEligibility.canPlay)
        #expect(!presentEligibility.playsOfflineCopyOnly)
    }

    @Test("cancelling item validation stops further candidate probes")
    func cancelledItemValidationStopsFurtherProbes() async throws {
        let root = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedEligibilityCopy(root: root, downloadID: "d-new", createdAt: 200)
        try seedEligibilityCopy(root: root, downloadID: "d-old", createdAt: 100)
        let gate = DownloadTestGate()
        let calls = EligibilityTestCounter()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                _ = calls.increment()
                if eligibilityURLMatches(url, downloadID: "d-new") {
                    await gate.wait()
                    return false
                }
                return true
            }
        )
        await store.restoreLocalCopies()
        let validation = Task { @MainActor in
            await store.validatePlaybackIfNeeded(for: "movie")
        }
        let newer = try #require(store.items.first { $0.id == "d-new" })
        try await waitUntil("newest probe starts") {
            calls.count == 1 && store.playbackValidationState(for: newer) == .checking
        }
        validation.cancel()
        gate.open()
        await validation.value
        #expect(calls.count == 1)
        let older = try #require(store.items.first { $0.id == "d-old" })
        #expect(store.playbackValidationState(for: older) == .notChecked)
        #expect(store.playableLocalCopy(for: "movie") == nil)

        await store.validatePlaybackIfNeeded(for: "movie")
        #expect(calls.count == 2)
        #expect(store.playableLocalDownloadID(for: "movie") == "d-old")
    }

    @Test("item validation coalesces concurrent callers onto one probe per generation")
    func itemValidationCoalesces() async throws {
        let root = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedEligibilityCopy(root: root, downloadID: "d1", createdAt: 100)
        let gate = DownloadTestGate()
        let calls = EligibilityTestCounter()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = calls.increment()
                await gate.wait()
                return true
            }
        )
        await store.restoreLocalCopies()
        let first = Task { @MainActor in
            await store.validatePlaybackIfNeeded(for: "movie")
        }
        let second = Task { @MainActor in
            await store.validatePlaybackIfNeeded(for: "movie")
        }
        let saved = try #require(store.items.first)
        try await waitUntil("coalesced probe starts") {
            calls.count == 1 && store.playbackValidationState(for: saved) == .checking
        }
        gate.open()
        await first.value
        await second.value
        #expect(calls.count == 1)
        #expect(store.playbackValidationState(for: saved) == .playable)
        #expect(store.playableLocalDownloadID(for: "movie") == "d1")
    }

    @Test("delete and resave fence stale item validation completions")
    func staleCompletionAfterDeleteAndResave() async throws {
        let root = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let initialBytes = Data("old-original".utf8)
        try seedEligibilityCopy(
            root: root,
            downloadID: "original-movie",
            createdAt: 100,
            isOriginal: true,
            container: "mkv",
            data: initialBytes
        )
        let freshBytes = Data("fresh-original".utf8)
        let gate = DownloadTestGate()
        let calls = EligibilityTestCounter()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                if calls.increment() == 1 {
                    return await withTaskCancellationHandler {
                        await gate.wait()
                        return true
                    } onCancel: {}
                }
                return false
            }
        )
        await store.restoreLocalCopies()
        let saved = try #require(store.items.first)
        let oldValidation = Task { @MainActor in
            await store.validatePlaybackIfNeeded(for: "movie")
        }
        try await waitUntil("old item probe starts") {
            calls.count == 1 && store.playbackValidationState(for: saved) == .checking
        }
        let session = DownloadTestSession { request in
            if request.url?.path == "/api/v1/items/movie/download/original" {
                return .init(
                    headers: [
                        "Content-Type": "video/x-matroska",
                        "Content-Length": String(freshBytes.count),
                    ],
                    body: freshBytes
                )
            }
            return .init(
                status: 404,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"not_found","message":"missing"}"#.utf8)
            )
        }
        defer { session.invalidate() }
        let client = MarinerClient(
            baseURL: URL(string: "https://mariner.test:7797")!,
            token: "t",
            session: session.session
        )
        await store.delete(saved, client: client)
        let original = try decodeEligibilityOriginal(size: freshBytes.count)
        let resaved = try #require(
            store.startOriginalDownload(
                itemId: "movie",
                title: "Fresh",
                original: original,
                client: client
            )
        )
        try await waitUntil("resaved original publishes") { store.isSaved(resaved) }
        gate.open()
        await oldValidation.value
        #expect(store.playbackValidationState(for: resaved) == .notChecked)
        #expect(store.playableLocalCopy(for: "movie") == nil)
        #expect(store.localCopyToken(for: "movie") != nil)

        await store.validatePlaybackIfNeeded(for: "movie", downloadID: resaved.id)
        #expect(calls.count == 2)
        #expect(store.playbackValidationState(for: resaved) == .unsupported)
        #expect(store.playableLocalCopy(for: "movie") == nil)
    }

    @Test("invalidation cancels item probes and a stale store cannot satisfy the next account")
    func invalidationAndAccountIsolation() async throws {
        let root = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedEligibilityCopy(root: root, downloadID: "d1", createdAt: 100)
        let gate = DownloadTestGate()
        let calls = EligibilityTestCounter()
        let cancelled = EligibilityTestFlag()
        let oldStore = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = calls.increment()
                return try await withTaskCancellationHandler {
                    await gate.wait()
                    try Task.checkCancellation()
                    return true
                } onCancel: {
                    cancelled.set()
                }
            }
        )
        await oldStore.restoreLocalCopies()
        let validation = Task { @MainActor in
            await oldStore.validatePlaybackIfNeeded(for: "movie")
        }
        let saved = try #require(oldStore.items.first)
        try await waitUntil("old account probe starts") {
            calls.count == 1 && oldStore.playbackValidationState(for: saved) == .checking
        }
        oldStore.invalidate()
        try await waitUntil("probe cancellation observed") { cancelled.isSet }
        gate.open()
        await validation.value
        #expect(oldStore.items.isEmpty)
        #expect(oldStore.playableLocalCopy(for: "movie") == nil)
        #expect(oldStore.playbackSummary(for: "movie") == nil)
        await oldStore.validatePlaybackIfNeeded(for: "movie")
        #expect(calls.count == 1)

        let newStore = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await newStore.restoreLocalCopies()
        #expect(newStore.playableLocalCopy(for: "movie") == nil)
        await newStore.validatePlaybackIfNeeded(for: "movie")
        #expect(newStore.playableLocalDownloadID(for: "movie") == "d1")
        #expect(oldStore.playableLocalCopy(for: "movie") == nil)
    }

    @Test("transient failures retry on later validation while permanent unsupported stays terminal")
    func transientRetryAndTerminalUnsupported() async throws {
        let root = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedEligibilityCopy(root: root, downloadID: "d-retry", createdAt: 100)
        let retryCalls = EligibilityTestCounter()
        let retryStore = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                if retryCalls.increment() == 1 {
                    throw EligibilityProbeError.transient
                }
                return true
            }
        )
        defer { retryStore.invalidate() }
        await retryStore.restoreLocalCopies()
        await retryStore.validatePlaybackIfNeeded(for: "movie", downloadID: "d-retry")
        let retryItem = try #require(retryStore.items.first { $0.id == "d-retry" })
        #expect(retryStore.playbackValidationState(for: retryItem) == .failed)
        #expect(retryCalls.count == 1)

        await retryStore.validatePlaybackIfNeeded(for: "movie", downloadID: "d-retry")
        #expect(retryStore.playbackValidationState(for: retryItem) == .failed)
        #expect(retryCalls.count == 1)

        await retryStore.validatePlaybackIfNeeded(
            for: "movie",
            downloadID: "d-retry",
            retryingTransientFailure: true
        )
        #expect(retryStore.playbackValidationState(for: retryItem) == .playable)
        #expect(retryStore.playableLocalDownloadID(for: "movie", downloadID: "d-retry") == "d-retry")
        #expect(retryCalls.count == 2)

        await retryStore.validatePlaybackIfNeeded(
            for: "movie",
            downloadID: "d-retry",
            retryingTransientFailure: true
        )
        #expect(retryCalls.count == 2)

        let unsupportedRoot = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: unsupportedRoot) }
        try seedEligibilityCopy(root: unsupportedRoot, downloadID: "d-unsupported", createdAt: 100)
        let unsupportedCalls = EligibilityTestCounter()
        let unsupportedStore = DownloadsStore(
            directory: unsupportedRoot,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = unsupportedCalls.increment()
                return false
            }
        )
        defer { unsupportedStore.invalidate() }
        await unsupportedStore.restoreLocalCopies()
        await unsupportedStore.validatePlaybackIfNeeded(
            for: "movie",
            downloadID: "d-unsupported"
        )
        let unsupportedItem = try #require(unsupportedStore.items.first { $0.id == "d-unsupported" })
        #expect(unsupportedStore.playbackValidationState(for: unsupportedItem) == .unsupported)
        #expect(unsupportedCalls.count == 1)
        await unsupportedStore.validatePlaybackIfNeeded(
            for: "movie",
            downloadID: "d-unsupported",
            retryingTransientFailure: true
        )
        #expect(unsupportedStore.playbackValidationState(for: unsupportedItem) == .unsupported)
        #expect(unsupportedCalls.count == 1)
    }

    @Test("current playable copy lookup is generation fenced and rejects unsupported copies")
    func currentPlayableCopyFence() async throws {
        let root = eligibilityTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedEligibilityCopy(root: root, downloadID: "d-bad", createdAt: 200)
        try seedEligibilityCopy(root: root, downloadID: "d-good", createdAt: 100)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                eligibilityURLMatches(url, downloadID: "d-good")
            }
        )
        await store.restoreLocalCopies()
        await store.validatePlaybackIfNeeded(for: "movie")
        let good = try #require(store.playableLocalCopy(for: "movie"))
        #expect(store.currentPlayableLocalCopy(matching: good)?.downloadID == "d-good")
        let bad = try #require(store.localPlaybackCopy(for: "movie", downloadID: "d-bad"))
        #expect(store.currentPlayableLocalCopy(matching: bad) == nil)
        let stale = OfflinePlaybackCopy(
            itemID: good.itemID,
            downloadID: good.downloadID,
            url: good.url,
            title: good.title,
            resume: good.resume,
            generation: UUID()
        )
        #expect(store.currentPlayableLocalCopy(matching: stale) == nil)
        #expect(store.currentLocalCopy(matching: good)?.downloadID == "d-good")
    }
}
