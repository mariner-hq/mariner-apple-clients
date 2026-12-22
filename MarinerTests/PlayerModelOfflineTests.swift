import AVFoundation
import CryptoKit
import Foundation
import MediaPlayer
import Testing
@testable import MarinerKit
@testable import Mariner

@Suite("Player model offline playback isolation")
@MainActor
struct PlayerModelOfflineTests {
    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")

    private func writeSilence() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64_000))
        buffer.frameLength = buffer.frameCapacity
        let channel = try #require(buffer.floatChannelData)
        channel[0].update(repeating: 0, count: Int(buffer.frameLength))
        try file.write(from: buffer)
    }

    @Test("local playback sends no progress or media requests across ticks, retry, end and dismissal")
    func offlinePlaybackIsolation() async throws {
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        try writeSilence()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnexpectedPlaybackRequest.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let baseURL = try #require(URL(string: "https://mariner.test"))
        let client = MarinerClient(baseURL: baseURL, token: "viewer", session: session)
        let item = MediaItem(
            id: "offline-1",
            libraryId: "downloads",
            title: "Offline copy",
            favorited: false
        )
        let model = PlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(item: item, localURL: url)
        #expect(model.engine.sourceKind == .offline)

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(1))
        await model.engine.handle(.timeMoved(3))
        await model.selectSubtitle("remote", client: client)
        #expect(!model.authExpired)

        await model.retry(client: client)
        #expect(model.engine.sourceKind == .offline)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeMoved(2))
        await model.engine.handle(.reachedEnd)
        #expect(!model.authExpired)

        model.tearDown()
        #expect(model.engine.isTornDown)
    }

    @Test("offline speed controls stay local and preserve rate across pause, seek and retry")
    func offlinePlaybackRate() async throws {
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        try writeSilence()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnexpectedPlaybackRequest.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let baseURL = try #require(URL(string: "https://mariner.test"))
        let client = MarinerClient(baseURL: baseURL, token: "viewer", session: session)
        let item = MediaItem(
            id: "offline-rate-1",
            libraryId: "downloads",
            title: "Offline copy",
            favorited: false
        )
        let model = PlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(item: item, localURL: url)
        #expect(model.supportsPlaybackRate)
        #expect(model.setPlaybackRate(1.5))
        #expect(model.playbackRate == 1.5)
        #expect(model.avPlayer.defaultRate == 1.5)

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        #expect(model.isPlaying)
        model.togglePlayback()
        await model.engine.handle(.timeControl(.paused))
        #expect(!model.isPlaying)
        #expect(model.avPlayer.rate == 0)
        #expect(model.avPlayer.defaultRate == 1.5)

        model.togglePlayback()
        #expect(model.avPlayer.defaultRate == 1.5)
        model.updateMarkers(MarkersResponse(markers: [
            MediaMarker(id: "c1", kind: "chapter", startSeconds: 2)
        ]))
        let chapterState = model.chapterState
        await model.selectChapter(try #require(chapterState.chapters.first), state: chapterState)
        #expect(model.position == 2)
        #expect(model.playbackRate == 1.5)

        await model.retry(client: client)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.engine.sourceKind == .offline)
        #expect(model.playbackRate == 1.5)
        #expect(model.avPlayer.defaultRate == 1.5)
        #expect(!model.authExpired)
    }

    @Test("stale chapter selection is ignored after the item changes")
    func staleChapterSelectionAfterItemChange() async throws {
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        try writeSilence()
        let first = MediaItem(id: "offline-first", libraryId: "downloads", title: "First", favorited: false)
        let second = MediaItem(id: "offline-second", libraryId: "downloads", title: "Second", favorited: false)
        let model = PlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(item: first, localURL: url)
        let sharedChapter = MediaMarker(id: "c1", kind: "chapter", startSeconds: 2, title: "Shared")
        model.updateMarkers(MarkersResponse(markers: [sharedChapter]))
        let oldState = model.chapterState
        let oldChapter = try #require(oldState.chapters.first)

        await model.loadOffline(item: second, localURL: url)
        model.updateMarkers(MarkersResponse(markers: [sharedChapter]))
        await model.selectChapter(oldChapter, state: oldState)
        #expect(model.position == 0)

        let freshState = model.chapterState
        await model.selectChapter(try #require(freshState.chapters.first), state: freshState)
        #expect(model.position == 2)
        #expect(!model.authExpired)
    }

    @Test("offline saved state uses the shared resume prompt and starts locally")
    func offlineResumePromptAndStart() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let item = MediaItem(id: "offline-resume", libraryId: "downloads", title: "Resume", favorited: false)
        let model = PlayerModel()
        defer { model.tearDown() }

        let saved = PlaybackState(
            mediaItemId: item.id,
            positionSeconds: 120,
            durationSeconds: 600,
            completed: false,
            updatedAt: 1
        )
        await model.loadOffline(item: item, localURL: url, savedState: saved)
        #expect(model.resumePromptPosition == 120)
        #expect(model.position == 120)
        #expect(model.duration == 600)
        await model.restartFromPrompt()
        #expect(model.resumePromptPosition == nil)
        #expect(model.engine.sourceKind == .offline)
        #expect(model.position == 0)

        await model.loadOffline(item: item, localURL: url, savedState: saved)
        #expect(model.resumePromptPosition == 120)
        await model.resumeFromPrompt()
        #expect(model.resumePromptPosition == nil)
        #expect(model.engine.sourceKind == .offline)
        let resumedPosition = model.position
        #expect(resumedPosition > 0)
        await model.resumeFromPrompt()
        #expect(model.position == resumedPosition)

        let early = PlaybackState(
            mediaItemId: item.id,
            positionSeconds: 2,
            durationSeconds: 4,
            completed: false,
            updatedAt: 2
        )
        await model.loadOffline(item: item, localURL: url, savedState: early)
        #expect(model.resumePromptPosition == nil)
        #expect(model.engine.sourceKind == .offline)
        #expect(model.position == 2)
    }

    private func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func makeStoredCopy() async throws -> (DownloadsStore, OfflinePlaybackCopy, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("movie", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let download = try decoder.decode(DownloadItem.self, from: Data("""
        {"id":"d1","user_id":"u1","media_item_id":"movie","title":"Movie","status":"ready",
         "tier_name":"720p","container":"mp4","video_codec":"h264","audio_codec":"aac",
         "estimated_bytes":5,"file_size":5,"created_at":1700000000}
        """.utf8))
        let diskName = "copy_\(digest(download.id))"
        try Data("video".utf8).write(to: folder.appendingPathComponent("\(diskName).mp4"))
        struct DiskRecord: Codable {
            let item: DownloadItem
            let bytes: Int
        }
        try JSONEncoder().encode(DiskRecord(item: download, bytes: 5))
            .write(to: folder.appendingPathComponent("\(diskName).json"))
        let store = DownloadsStore(directory: root, userID: "u1", playbackProbe: { _ in true })
        await store.restoreLocalCopies()
        await store.validatePlaybackIfNeeded(for: "movie", downloadID: "d1")
        let copy = try #require(store.localPlaybackCopy(for: "movie", downloadID: "d1"))
        return (store, copy, root)
    }

    @Test("offline saved state for a different media item is ignored")
    func offlineMismatchedSavedState() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let item = MediaItem(id: "offline-mismatch", libraryId: "downloads", title: "Mismatch", favorited: false)
        let mismatched = PlaybackState(
            mediaItemId: "another-item",
            positionSeconds: 120,
            durationSeconds: 600,
            completed: false,
            updatedAt: 1
        )
        let model = PlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(item: item, localURL: url, savedState: mismatched)
        #expect(model.resumePromptPosition == nil)
        #expect(model.engine.sourceKind == .offline)
        #expect(model.position == 0)
    }

    @Test("offline load uses the current saved copy state instead of a stale snapshot")
    func offlineCurrentCopyStateWins() async throws {
        let (store, copy, root) = try await makeStoredCopy()
        defer { try? FileManager.default.removeItem(at: root) }
        let refreshed = try #require(store.currentLocalCopy(matching: copy))
        let stale = PlaybackState(
            mediaItemId: "movie",
            positionSeconds: 40,
            durationSeconds: 100,
            completed: false,
            updatedAt: 1
        )
        let item = MediaItem(id: "movie", libraryId: "downloads", title: "Movie", favorited: false)
        let model = PlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(
            item: item,
            localURL: refreshed.url,
            copy: refreshed,
            savedState: stale,
            resumeStore: store
        )
        #expect(model.resumePromptPosition == nil)
        #expect(model.position == 0)
    }

    @Test("explicit download playback with a missing copy is unavailable without online fallback")
    func offlineMissingCopyUnavailable() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DownloadsStore(directory: root)
        await store.restoreLocalCopies()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnexpectedPlaybackRequest.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://mariner.test")),
            token: "viewer",
            session: session
        )
        let model = PlayerModel()
        defer { model.tearDown() }

        let loaded = await model.loadOffline(
            itemId: "movie",
            downloadID: "d1",
            localURL: URL(fileURLWithPath: "/tmp/missing-copy.mp4"),
            downloads: store
        )
        #expect(!loaded)
        let expected = AppLanguage.strings.player.offlineCopyUnavailable
        #expect(model.phase == .unavailable(expected))
        #expect(model.isOfflinePlayback)
        await model.retry(client: client)
        #expect(model.phase == .unavailable(expected))
        #expect(!model.authExpired)
    }

    @Test("dismissing an offline resume prompt issues no resume write")
    func offlinePromptDismissalNoWrite() async throws {
        let (store, copy, root) = try await makeStoredCopy()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await store.saveLocalResume(for: copy, position: 40, duration: 100))
        let refreshed = try #require(store.currentLocalCopy(matching: copy))
        let resumeFile = root
            .appendingPathComponent("movie", isDirectory: true)
            .appendingPathComponent("resume_\(digest("d1")).json")
        let before = try Data(contentsOf: resumeFile)
        let item = MediaItem(id: "movie", libraryId: "downloads", title: "Movie", favorited: false)
        let model = PlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(
            item: item,
            localURL: refreshed.url,
            copy: refreshed,
            savedState: store.localResume(for: refreshed),
            resumeStore: store
        )
        #expect(model.resumePromptPosition == 40)
        #expect(model.position == 40)
        let teardown = model.tearDown()
        #expect(teardown == nil)
        #expect(try Data(contentsOf: resumeFile) == before)
        #expect(store.localResume(for: refreshed)?.positionSeconds == 40)
    }

    @Test("offline prompt refuses to start after the saved copy is removed")
    func offlinePromptDeletedCopy() async throws {
        let (store, copy, root) = try await makeStoredCopy()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await store.saveLocalResume(for: copy, position: 40, duration: 100))
        let refreshed = try #require(store.currentLocalCopy(matching: copy))
        let item = MediaItem(id: "movie", libraryId: "downloads", title: "Movie", favorited: false)
        let model = PlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(
            item: item,
            localURL: refreshed.url,
            copy: refreshed,
            savedState: store.localResume(for: refreshed),
            resumeStore: store
        )
        #expect(model.resumePromptPosition == 40)
        #expect(await store.clearLocalCopies().value)
        await model.resumeFromPrompt()
        let expected = AppLanguage.strings.player.offlineCopyUnavailable
        #expect(model.phase == .unavailable(expected))
        #expect(model.engine.sourceKind == nil)
    }

    @Test("Now Playing reports the selected speed and zero while paused")
    func nowPlayingRate() {
        let playing = PlayerSystemIntegration.nowPlayingInfo(
            title: "Film",
            subtitle: "S1 E1",
            position: 30,
            duration: 600,
            isPlaying: true,
            playbackRate: 1.5
        )
        #expect(playing[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.5)
        #expect(playing[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.5)
        #expect(playing[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 30)
        #expect(playing[MPMediaItemPropertyTitle] as? String == "Film")

        let paused = PlayerSystemIntegration.nowPlayingInfo(
            title: "Film",
            subtitle: nil,
            position: 30,
            duration: 600,
            isPlaying: false,
            playbackRate: 1.5
        )
        #expect(paused[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        #expect(paused[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.5)

        let invalid = PlayerSystemIntegration.nowPlayingInfo(
            title: nil,
            subtitle: nil,
            position: 0,
            duration: 0,
            isPlaying: true,
            playbackRate: 0
        )
        #expect(invalid[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
        #expect(invalid[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1)
    }

    @Test("subtitle selection state is scoped to the current item and load generation")
    func staleSubtitleStateAfterItemChange() async throws {
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        try writeSilence()
        let first = MediaItem(id: "offline-subtitle-first", libraryId: "downloads", title: "First", favorited: false)
        let second = MediaItem(id: "offline-subtitle-second", libraryId: "downloads", title: "Second", favorited: false)
        let model = PlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(item: first, localURL: url)
        let firstState = model.subtitleState
        #expect(model.isCurrentSubtitleState(firstState))
        #expect(model.isCurrentSubtitleState(nil))

        await model.loadOffline(item: second, localURL: url)
        #expect(!model.isCurrentSubtitleState(firstState))
        let secondState = model.subtitleState
        #expect(model.isCurrentSubtitleState(secondState))
        #expect(model.subtitleDiscoveryState == .idle)
        #expect(model.subtitleCueLoadState == .idle)
    }
}

private final class UnexpectedPlaybackRequest: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Issue.record("Unexpected API request during local playback")
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }

    override func stopLoading() {}
}

private final class OfflineEligibilityCounter: @unchecked Sendable {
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

private final class OfflineEligibilityFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private final class OfflineEligibilityGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        let resuming: [CheckedContinuation<Void, Never>] = lock.withLock {
            opened = true
            let current = waiters
            waiters.removeAll()
            return current
        }
        for continuation in resuming {
            continuation.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow: Bool = lock.withLock {
                if opened { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }
}

private final class OfflineEligibilityNetworkCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func reset() {
        lock.withLock { value = 0 }
    }

    func increment() {
        lock.withLock { value += 1 }
    }

    var count: Int {
        lock.withLock { value }
    }
}

private final class OfflineEligibilityNetworkURLProtocol: URLProtocol {
    private static let counter = OfflineEligibilityNetworkCounter()

    static func reset() {
        counter.reset()
    }

    static var requestCount: Int {
        counter.count
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.counter.increment()
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: 404,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "application/json"]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"code":"not_found","message":"no"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private struct OfflineEligibilityDiskRecord: Codable {
    let item: DownloadItem
    let bytes: Int
}

@discardableResult
private func seedOfflineEligibilityCopy(
    root: URL,
    itemID: String = "movie",
    downloadID: String,
    title: String,
    createdAt: Int,
    data: Data = Data("rendition-bytes".utf8)
) throws -> URL {
    let folder = root.appendingPathComponent(itemID, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let item = try decoder.decode(DownloadItem.self, from: Data("""
    {"id":"\(downloadID)","user_id":"u1","media_item_id":"\(itemID)",\
    "title":"\(title)","status":"ready","tier_name":"720p","container":"mp4",\
    "video_codec":"h264","audio_codec":"aac","estimated_bytes":\(data.count),\
    "file_size":\(data.count),"created_at":\(createdAt)}
    """.utf8))
    let diskName = "copy_\(OfflineDownloads.digest(downloadID))"
    let mediaURL = folder.appendingPathComponent("\(diskName).\(item.fileExtension)")
    try data.write(to: mediaURL)
    try JSONEncoder()
        .encode(OfflineEligibilityDiskRecord(item: item, bytes: data.count))
        .write(to: folder.appendingPathComponent("\(diskName).json"))
    return mediaURL
}

private func offlineEligibilityURLMatches(_ url: URL, downloadID: String) -> Bool {
    url.lastPathComponent.contains("copy_\(OfflineDownloads.digest(downloadID))")
}

private func offlineEligibilityRoot() -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mariner-offline-eligibility-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@MainActor
private final class OfflineEligibilitySessionHarness {
    private final class Storage {
        var players: [MiniPlayerFakePlayer] = []
        var services: [MiniPlayerFakeService] = []
    }

    private let storage: Storage
    let session: PlayerSession
    var players: [MiniPlayerFakePlayer] { storage.players }
    var services: [MiniPlayerFakeService] { storage.services }

    init(downloads: DownloadsStore) {
        let storage = Storage()
        self.storage = storage
        session = PlayerSession(downloads: downloads, makeModel: {
            let player = MiniPlayerFakePlayer()
            let service = MiniPlayerFakeService()
            storage.players.append(player)
            storage.services.append(service)
            return PlayerModel(
                player: player,
                serviceOverride: service,
                systemIntegration: nil,
                avPlayer: AVPlayer()
            )
        })
    }
}

@MainActor
private func offlineEligibilityClient() -> (client: MarinerClient, session: URLSession) {
    OfflineEligibilityNetworkURLProtocol.reset()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [OfflineEligibilityNetworkURLProtocol.self]
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    let session = URLSession(configuration: configuration)
    let client = MarinerClient(
        baseURL: URL(string: "https://mariner.test")!,
        token: "viewer",
        session: session
    )
    return (client, session)
}

@Suite("Offline playback session eligibility", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct OfflinePlaybackSessionEligibilityTests {
    @Test("ordinary Play validates a cold valid copy on demand with zero network")
    func ordinaryPlayColdValidCopy() async throws {
        let root = offlineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineEligibilityCopy(
            root: root,
            downloadID: "d-valid",
            title: "Cold Copy",
            createdAt: 100
        )
        let calls = OfflineEligibilityCounter()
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
        #expect(store.playableLocalCopy(for: "movie") == nil)
        #expect(calls.count == 0)
        let rawURL = try #require(store.localURL(for: "movie", downloadID: "d-valid"))

        let (client, urlSession) = offlineEligibilityClient()
        defer { urlSession.invalidateAndCancel() }
        let harness = OfflineEligibilitySessionHarness(downloads: store)
        defer { harness.session.tearDown() }
        harness.session.play(itemId: "movie", client: client)
        #expect(harness.session.request == PlayerSession.Request(itemId: "movie", downloadID: nil))
        let loaded = await MiniPlayerTestSupport.waitUntil {
            harness.session.model.item?.title == "Cold Copy"
                && harness.session.model.engine.sourceKind == .offline
        }
        #expect(loaded)
        #expect(calls.count == 1)
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
        let player = try #require(harness.players.last)
        #expect(player.installed.last?.url == rawURL)
        #expect(harness.session.model.isOfflinePlayback)

        let repeatHarness = OfflineEligibilitySessionHarness(downloads: store)
        defer { repeatHarness.session.tearDown() }
        repeatHarness.session.play(itemId: "movie", client: client)
        let repeated = await MiniPlayerTestSupport.waitUntil {
            repeatHarness.session.model.item?.title == "Cold Copy"
                && repeatHarness.session.model.engine.sourceKind == .offline
        }
        #expect(repeated)
        #expect(calls.count == 1)
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
    }

    @Test("ordinary Play validates cold mixed renditions and preserves the playable copy resume")
    func ordinaryPlayColdMixedRenditions() async throws {
        let root = offlineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineEligibilityCopy(
            root: root,
            downloadID: "d-old",
            title: "Old Copy",
            createdAt: 100
        )
        try seedOfflineEligibilityCopy(
            root: root,
            downloadID: "d-new",
            title: "New Copy",
            createdAt: 200
        )
        let calls = OfflineEligibilityCounter()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                _ = calls.increment()
                return offlineEligibilityURLMatches(url, downloadID: "d-old")
            }
        )
        await store.restoreLocalCopies()
        let rawOld = try #require(store.localPlaybackCopy(for: "movie", downloadID: "d-old"))
        #expect(await store.saveLocalResume(for: rawOld, position: 40, duration: 100))
        #expect(calls.count == 0)
        #expect(store.playableLocalCopy(for: "movie") == nil)

        let (client, urlSession) = offlineEligibilityClient()
        defer { urlSession.invalidateAndCancel() }
        let harness = OfflineEligibilitySessionHarness(downloads: store)
        defer { harness.session.tearDown() }
        harness.session.play(itemId: "movie", client: client)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            harness.session.model.item?.title == "Old Copy"
                && harness.session.model.isOfflinePlayback
        }
        #expect(loaded)
        #expect(calls.count == 2)
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
        #expect(harness.session.model.resumePromptPosition == 40)
        let player = try #require(harness.players.last)
        #expect(player.installed.isEmpty)
        await harness.session.model.resumeFromPrompt()
        #expect(player.installed.last?.url == rawOld.url)
        #expect(harness.session.model.engine.sourceKind == .offline)
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
    }

    @Test("ordinary Play falls back online only after all cold copies validate unsupported")
    func ordinaryPlayAllUnsupportedFallsBackOnline() async throws {
        let root = offlineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineEligibilityCopy(
            root: root,
            downloadID: "d-new",
            title: "Unsupported New",
            createdAt: 200
        )
        try seedOfflineEligibilityCopy(
            root: root,
            downloadID: "d-old",
            title: "Unsupported Old",
            createdAt: 100
        )
        let calls = OfflineEligibilityCounter()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = calls.increment()
                return false
            }
        )
        await store.restoreLocalCopies()
        #expect(store.playableLocalCopy(for: "movie") == nil)
        #expect(calls.count == 0)

        let (client, urlSession) = offlineEligibilityClient()
        defer { urlSession.invalidateAndCancel() }
        let harness = OfflineEligibilitySessionHarness(downloads: store)
        defer { harness.session.tearDown() }
        harness.session.play(itemId: "movie", client: client)
        let online = await MiniPlayerTestSupport.waitUntil {
            OfflineEligibilityNetworkURLProtocol.requestCount > 0
        }
        #expect(online)
        #expect(calls.count == 2)
        #expect(store.playableLocalCopy(for: "movie") == nil)
        #expect(!harness.session.model.isOfflinePlayback)
        #expect(harness.players.allSatisfy { $0.installed.isEmpty })
    }

    @Test("ordinary Play delayed validation is superseded by close or account change")
    func ordinaryPlayDelayedValidationSuperseded() async throws {
        let closeRoot = offlineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: closeRoot) }
        try seedOfflineEligibilityCopy(
            root: closeRoot,
            downloadID: "d-close",
            title: "Closing Copy",
            createdAt: 100
        )
        let closeGate = OfflineEligibilityGate()
        let closeCalls = OfflineEligibilityCounter()
        let closeStore = DownloadsStore(
            directory: closeRoot,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = closeCalls.increment()
                await closeGate.wait()
                return true
            }
        )
        await closeStore.restoreLocalCopies()
        let closeSaved = try #require(closeStore.items.first)
        let (client, urlSession) = offlineEligibilityClient()
        defer { urlSession.invalidateAndCancel() }
        let closeHarness = OfflineEligibilitySessionHarness(downloads: closeStore)
        defer { closeHarness.session.tearDown() }
        closeHarness.session.play(itemId: "movie", client: client)
        let closeChecking = await MiniPlayerTestSupport.waitUntil {
            closeCalls.count == 1
                && closeStore.playbackValidationState(for: closeSaved) == .checking
        }
        #expect(closeChecking)
        let closingModel = closeHarness.session.model
        closeHarness.session.close()
        #expect(closeHarness.session.presentation == .hidden)
        #expect(closeHarness.session.request == nil)
        #expect(closingModel.engine.isTornDown)
        closeGate.open()
        let closeValidated = await MiniPlayerTestSupport.waitUntil {
            closeStore.playbackValidationState(for: closeSaved) == .playable
        }
        #expect(closeValidated)
        try await Task.sleep(for: .milliseconds(50))
        #expect(closeHarness.session.model !== closingModel)
        #expect(closeHarness.session.model.item == nil)
        #expect(!closeHarness.session.model.isOfflinePlayback)
        #expect(closeHarness.players.allSatisfy { $0.installed.isEmpty })
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
        closeHarness.session.tearDown()

        OfflineEligibilityNetworkURLProtocol.reset()
        let accountRoot = offlineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: accountRoot) }
        try seedOfflineEligibilityCopy(
            root: accountRoot,
            downloadID: "d-account",
            title: "Account Copy",
            createdAt: 100
        )
        let accountGate = OfflineEligibilityGate()
        let accountCalls = OfflineEligibilityCounter()
        let accountProbeFinished = OfflineEligibilityFlag()
        let accountStore = DownloadsStore(
            directory: accountRoot,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = accountCalls.increment()
                await accountGate.wait()
                accountProbeFinished.set()
                return true
            }
        )
        await accountStore.restoreLocalCopies()
        let accountSaved = try #require(accountStore.items.first)
        let accountHarness = OfflineEligibilitySessionHarness(downloads: accountStore)
        defer { accountHarness.session.tearDown() }
        accountHarness.session.play(itemId: "movie", client: client)
        let accountChecking = await MiniPlayerTestSupport.waitUntil {
            accountCalls.count == 1
                && accountStore.playbackValidationState(for: accountSaved) == .checking
        }
        #expect(accountChecking)
        let accountModel = accountHarness.session.model
        accountStore.invalidate()
        accountHarness.session.tearDown()
        #expect(accountHarness.session.presentation == .hidden)
        #expect(accountHarness.session.request == nil)
        #expect(accountModel.engine.isTornDown)
        accountGate.open()
        let probeFinished = await MiniPlayerTestSupport.waitUntil {
            accountProbeFinished.isSet
        }
        #expect(probeFinished)
        try await Task.sleep(for: .milliseconds(50))
        #expect(accountHarness.session.model !== accountModel)
        #expect(accountHarness.session.model.item == nil)
        #expect(!accountHarness.session.model.isOfflinePlayback)
        #expect(accountHarness.players.allSatisfy { $0.installed.isEmpty })
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
        #expect(accountStore.playableLocalCopy(for: "movie") == nil)
    }

    @Test("ordinary Play delayed validation is superseded by a replacement request")
    func ordinaryPlayDelayedValidationSupersededByReplacement() async throws {
        let root = offlineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineEligibilityCopy(
            root: root,
            downloadID: "d-slow",
            title: "Slow Copy",
            createdAt: 100
        )
        let gate = OfflineEligibilityGate()
        let calls = OfflineEligibilityCounter()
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
        let saved = try #require(store.items.first)
        let (client, urlSession) = offlineEligibilityClient()
        defer { urlSession.invalidateAndCancel() }
        let harness = OfflineEligibilitySessionHarness(downloads: store)
        defer { harness.session.tearDown() }
        harness.session.play(itemId: "movie", client: client)
        let checking = await MiniPlayerTestSupport.waitUntil {
            calls.count == 1 && store.playbackValidationState(for: saved) == .checking
        }
        #expect(checking)
        let oldModel = harness.session.model
        harness.session.play(itemId: "other", client: client, downloadID: "missing")
        #expect(harness.session.request == PlayerSession.Request(itemId: "other", downloadID: "missing"))
        #expect(oldModel.engine.isTornDown)
        gate.open()
        let unavailable = await MiniPlayerTestSupport.waitUntil {
            if case .unavailable = harness.session.model.phase { return true }
            return false
        }
        #expect(unavailable)
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.session.model !== oldModel)
        #expect(harness.session.model.item == nil)
        #expect(harness.players.allSatisfy { $0.installed.isEmpty })
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
    }

    @Test("explicit offline Play validates the exact copy and fails safely without online fallback")
    func explicitOfflineValidatesExactCopy() async throws {
        let root = offlineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineEligibilityCopy(
            root: root,
            downloadID: "d-good",
            title: "Exact Copy",
            createdAt: 100
        )
        try seedOfflineEligibilityCopy(
            root: root,
            downloadID: "d-bad",
            title: "Unsupported Copy",
            createdAt: 200
        )
        let calls = OfflineEligibilityCounter()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                _ = calls.increment()
                return offlineEligibilityURLMatches(url, downloadID: "d-good")
            }
        )
        await store.restoreLocalCopies()
        let (client, urlSession) = offlineEligibilityClient()
        defer { urlSession.invalidateAndCancel() }
        let goodHarness = OfflineEligibilitySessionHarness(downloads: store)
        defer { goodHarness.session.tearDown() }
        goodHarness.session.play(itemId: "movie", client: client, downloadID: "d-good")
        let loaded = await MiniPlayerTestSupport.waitUntil {
            goodHarness.session.model.item?.title == "Exact Copy"
                && goodHarness.session.model.engine.sourceKind == .offline
        }
        #expect(loaded)
        #expect(calls.count == 1)
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
        #expect(goodHarness.players.last?.installed.last?.url == store.localURL(for: "movie", downloadID: "d-good"))
        goodHarness.session.close()

        let badHarness = OfflineEligibilitySessionHarness(downloads: store)
        defer { badHarness.session.tearDown() }
        badHarness.session.play(itemId: "movie", client: client, downloadID: "d-bad")
        let unavailable = await MiniPlayerTestSupport.waitUntil {
            if case .unavailable = badHarness.session.model.phase { return true }
            return false
        }
        #expect(unavailable)
        #expect(badHarness.session.model.isOfflinePlayback)
        #expect(badHarness.session.model.phase == .unavailable(
            AppLanguage.strings.player.offlineCopyUnavailable
        ))
        #expect(badHarness.players.allSatisfy { $0.installed.isEmpty })
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
        #expect(calls.count == 2)
    }

    @Test("cancelling an explicit offline request ignores stale validation completion")
    func explicitOfflineCancellationIgnoresStaleCompletion() async throws {
        let root = offlineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineEligibilityCopy(
            root: root,
            downloadID: "d1",
            title: "Pending Copy",
            createdAt: 100
        )
        let gate = OfflineEligibilityGate()
        let calls = OfflineEligibilityCounter()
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
        let saved = try #require(store.items.first)
        let (client, urlSession) = offlineEligibilityClient()
        defer { urlSession.invalidateAndCancel() }
        let harness = OfflineEligibilitySessionHarness(downloads: store)
        defer { harness.session.tearDown() }
        harness.session.play(itemId: "movie", client: client, downloadID: "d1")
        let checking = await MiniPlayerTestSupport.waitUntil {
            calls.count == 1 && store.playbackValidationState(for: saved) == .checking
        }
        #expect(checking)
        let oldModel = harness.session.model
        harness.session.close()
        #expect(harness.session.presentation == .hidden)
        #expect(harness.session.request == nil)
        #expect(oldModel.engine.isTornDown)
        gate.open()
        let validated = await MiniPlayerTestSupport.waitUntil {
            store.playbackValidationState(for: saved) == .playable
        }
        #expect(validated)
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.session.model !== oldModel)
        #expect(harness.session.model.item == nil)
        #expect(!harness.session.model.isOfflinePlayback)
        #expect(harness.players.allSatisfy { $0.installed.isEmpty })
        #expect(OfflineEligibilityNetworkURLProtocol.requestCount == 0)
    }
}
