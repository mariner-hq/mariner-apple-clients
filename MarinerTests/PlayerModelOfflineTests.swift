import AVFoundation
import CryptoKit
import Foundation
import MediaPlayer
import MarinerKit
import Testing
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
        let store = DownloadsStore(directory: root)
        await store.restoreLocalCopies()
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
