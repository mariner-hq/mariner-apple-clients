import Foundation
import MarinerKit
import Testing
@testable import MarinerMac

@Suite("Mac player offline engine adapter", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct MacPlayerOfflineAdapterTests {
    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-player-offline-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("exact saved copy validates, resumes per copy and keeps progress local")
    func savedCopyResumeAndIsolation() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try macPlayerSeedDownload(
            root: root,
            downloadID: "d1",
            mediaItemID: "movie",
            title: "Copy One",
            data: Data("copy-one".utf8)
        )
        try macPlayerSeedDownload(
            root: root,
            downloadID: "d2",
            mediaItemID: "movie",
            title: "Copy Two",
            data: Data("copy-two".utf8)
        )
        let store = DownloadsStore(directory: root)
        await store.restoreLocalCopies()
        let copy1 = try #require(store.localPlaybackCopy(for: "movie", downloadID: "d1"))
        let copy2 = try #require(store.localPlaybackCopy(for: "movie", downloadID: "d2"))
        #expect(await store.saveLocalResume(for: copy1, position: 40, duration: 100))
        let current1 = try #require(store.currentLocalCopy(matching: copy1))
        #expect(current1.resume?.positionSeconds == 40)

        let service = MacPlayerFakeService()
        let player = MacPlayerFakePlayer()
        player.assetDuration = 100
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        let loaded = await model.loadOffline(itemId: "movie", downloadID: "d2", downloads: store)
        #expect(loaded)
        #expect(model.item?.title == "Copy Two")
        #expect(model.isOfflinePlayback)
        #expect(!model.usedOnlineService)
        #expect(model.resumePromptPosition == nil)
        #expect(model.position == 0)
        #expect(model.engine.sourceKind == .offline)
        #expect(model.volumePercent == 70)
        #expect(player.assetDurationRequests == [copy2.url])
        #expect(player.volumeCalls == [0.7])
        #expect(service.streamRequests.isEmpty)
        #expect(service.startCalls.isEmpty)
        #expect(service.savedStates.isEmpty)
        #expect(model.client == nil)

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.phase == .ready)
        #expect(player.seekCalls.isEmpty)
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(60))
        #expect(store.localResume(for: copy2)?.positionSeconds == 60)
        #expect(store.localResume(for: copy1)?.positionSeconds == 40)
        #expect(service.savedStates.isEmpty)

        let completion = model.finishSession()
        await completion?.value
        #expect(model.engine.isTornDown)
        #expect(store.localResume(for: copy2)?.positionSeconds == 60)
        #expect(store.localResume(for: copy1)?.positionSeconds == 40)

        // Restart from the prompt starts at zero on the local file.
        let restartPlayer = MacPlayerFakePlayer()
        restartPlayer.assetDuration = 100
        let restartModel = MacPlayerModel(
            player: restartPlayer,
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        defer { restartModel.tearDown() }
        let restartLoaded = await restartModel.loadOffline(
            itemId: "movie",
            downloadID: "d1",
            downloads: store
        )
        #expect(restartLoaded)
        #expect(restartModel.item?.title == "Copy One")
        #expect(restartModel.resumePromptPosition == 40)
        #expect(restartModel.position == 40)
        #expect(restartModel.duration == 100)
        #expect(restartModel.phase == .loading)
        #expect(restartModel.engine.sourceKind == nil)
        await restartModel.restartFromPrompt()
        #expect(restartModel.resumePromptPosition == nil)
        #expect(restartModel.engine.sourceKind == .offline)
        #expect(restartModel.position == 0)
        await restartModel.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(restartPlayer.seekCalls.isEmpty)
        await restartModel.finishSession()?.value

        // Resume from the prompt seeks on the local timeline and keeps speed.
        let resumePlayer = MacPlayerFakePlayer()
        resumePlayer.assetDuration = 100
        let resumeModel = MacPlayerModel(
            player: resumePlayer,
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        defer { resumeModel.tearDown() }
        let resumeLoaded = await resumeModel.loadOffline(
            itemId: "movie",
            downloadID: "d1",
            downloads: store
        )
        #expect(resumeLoaded)
        #expect(resumeModel.resumePromptPosition == 40)
        await resumeModel.resumeFromPrompt()
        #expect(resumeModel.engine.sourceKind == .offline)
        #expect(resumeModel.position == 40)
        #expect(resumeModel.supportsPlaybackRate)
        #expect(resumeModel.setPlaybackRate(1.5))
        #expect(resumeModel.playbackRate == 1.5)
        #expect(resumePlayer.preferredRate == 1.5)
        await resumeModel.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(resumePlayer.seekCalls == [40])
        #expect(resumeModel.position == 40)
        await resumeModel.engine.handle(.timeControl(.playing))
        resumeModel.togglePlayback()
        #expect(resumePlayer.pauseCalls == 1)
        await resumeModel.engine.handle(.timeControl(.paused))
        #expect(!resumeModel.isPlaying)
        #expect(resumeModel.playbackRate == 1.5)
        #expect(resumePlayer.preferredRate == 1.5)
        await resumeModel.finishSession()?.value
    }

    @Test("prompt dismissal, deleted copy and missing copies never write or fall back online")
    func promptDismissalAndUnavailable() async throws {
        let root = temporaryRoot()
        let emptyRoot = temporaryRoot()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: emptyRoot)
        }
        try macPlayerSeedDownload(
            root: root,
            downloadID: "d1",
            mediaItemID: "movie",
            title: "Copy One",
            data: Data("copy-one".utf8)
        )
        let store = DownloadsStore(directory: root)
        await store.restoreLocalCopies()
        let copy = try #require(store.localPlaybackCopy(for: "movie", downloadID: "d1"))
        #expect(await store.saveLocalResume(for: copy, position: 40, duration: 100))
        let refreshed = try #require(store.currentLocalCopy(matching: copy))
        let resumeFile = macPlayerResumeFileURL(root: root, mediaItemID: "movie", downloadID: "d1")
        let before = try Data(contentsOf: resumeFile)

        let log = MacPlayerRequestLog()
        let stub = MacPlayerStubSession { request in
            log.append(request)
            return .init(status: 500, json: #"{"code":"unexpected","message":"no online calls"}"#)
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: URL(string: "http://mariner.player.test:7797")!, session: stub.session)

        let player = MacPlayerFakePlayer()
        player.assetDuration = 100
        let model = MacPlayerModel(player: player, serviceOverride: MacPlayerFakeService(), systemIntegration: nil)
        defer { model.tearDown() }
        let loaded = await model.loadOffline(itemId: "movie", downloadID: "d1", downloads: store)
        #expect(loaded)
        #expect(model.resumePromptPosition == 40)
        #expect(try Data(contentsOf: resumeFile) == before)
        let dismissal = model.finishSession()
        #expect(dismissal == nil)
        #expect(try Data(contentsOf: resumeFile) == before)
        #expect(store.localResume(for: refreshed)?.positionSeconds == 40)
        #expect(model.engine.isTornDown)
        #expect(!model.usedOnlineService)
        #expect(!model.authExpired)
        #expect(log.requests.isEmpty)

        let deletedPlayer = MacPlayerFakePlayer()
        deletedPlayer.assetDuration = 100
        let deletedModel = MacPlayerModel(
            player: deletedPlayer,
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        defer { deletedModel.tearDown() }
        let deletedLoaded = await deletedModel.loadOffline(
            itemId: "movie",
            downloadID: "d1",
            downloads: store
        )
        #expect(deletedLoaded)
        #expect(deletedModel.resumePromptPosition == 40)
        let purge = store.clearLocalCopies()
        #expect(await purge.value)
        await deletedModel.resumeFromPrompt()
        let expected = AppLanguage.strings.player.offlineCopyUnavailable
        #expect(deletedModel.unavailableMessage == expected)
        #expect(deletedModel.phase == .unavailable(expected))
        #expect(deletedModel.isOfflinePlayback)
        #expect(deletedModel.engine.sourceKind == nil)
        #expect(!deletedModel.usedOnlineService)
        await deletedModel.retry(client: client)
        #expect(deletedModel.phase == .unavailable(expected))
        await deletedModel.selectSubtitle(nil, client: client, state: deletedModel.subtitleState)
        #expect(!deletedModel.authExpired)
        #expect(log.requests.isEmpty)

        let emptyStore = DownloadsStore(directory: emptyRoot)
        await emptyStore.restoreLocalCopies()
        let missingPlayer = MacPlayerFakePlayer()
        let missingModel = MacPlayerModel(
            player: missingPlayer,
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        defer { missingModel.tearDown() }
        let missing = await missingModel.loadOffline(
            itemId: "movie",
            downloadID: "missing",
            downloads: emptyStore
        )
        #expect(!missing)
        #expect(missingModel.phase == .unavailable(expected))
        #expect(missingModel.engine.sourceKind == nil)
        #expect(missingPlayer.installed.isEmpty)
        let missingNilStore = await missingModel.loadOffline(
            itemId: "movie",
            downloadID: "missing",
            downloads: nil
        )
        #expect(!missingNilStore)
        #expect(missingModel.phase == .unavailable(expected))
        await missingModel.retry(client: client)
        #expect(missingModel.phase == .unavailable(expected))
        #expect(missingModel.finishSession() == nil)
        #expect(!missingModel.usedOnlineService)
        #expect(!missingModel.authExpired)
        #expect(log.requests.isEmpty)
    }

    @Test("offline speed and chapter selection stay local and stale state is ignored")
    func offlineTransportAndFencing() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let log = MacPlayerRequestLog()
        let stub = MacPlayerStubSession { request in
            log.append(request)
            return .init(status: 500, json: #"{"code":"unexpected","message":"no online calls"}"#)
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(baseURL: URL(string: "http://mariner.player.test:7797")!, session: stub.session)
        let player = MacPlayerFakePlayer()
        let service = MacPlayerFakeService()
        let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
        defer { model.tearDown() }

        let first = MediaItem(id: "offline-first", libraryId: "downloads", title: "First", favorited: false)
        let second = MediaItem(id: "offline-second", libraryId: "downloads", title: "Second", favorited: false)
        let mismatched = PlaybackState(
            mediaItemId: "another-item",
            positionSeconds: 120,
            durationSeconds: 600,
            completed: false,
            updatedAt: 1
        )
        await model.loadOffline(
            item: first,
            localURL: tempURL,
            savedState: mismatched
        )
        #expect(model.resumePromptPosition == nil)
        #expect(model.position == 0)
        #expect(model.engine.sourceKind == .offline)
        #expect(model.supportsPlaybackRate)
        #expect(model.setPlaybackRate(1.5))
        #expect(model.playbackRate == 1.5)
        #expect(player.preferredRate == 1.5)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        #expect(model.isPlaying)
        model.togglePlayback()
        #expect(player.pauseCalls == 1)
        await model.engine.handle(.timeControl(.paused))
        #expect(!model.isPlaying)
        #expect(player.preferredRate == 1.5)
        model.togglePlayback()
        #expect(player.playedRates.last == 1.5)

        let sharedChapter = MediaMarker(id: "c1", kind: "chapter", startSeconds: 2, title: "Shared")
        model.updateMarkers(MarkersResponse(markers: [sharedChapter]))
        let oldState = model.chapterState
        let oldChapter = try #require(oldState.chapters.first)
        let oldSubtitleState = model.subtitleState
        await model.selectChapter(oldChapter, state: oldState)
        #expect(model.position == 2)

        await model.loadOffline(item: second, localURL: tempURL)
        #expect(!model.isCurrentSubtitleState(oldSubtitleState))
        #expect(model.subtitleDiscoveryState == .idle)
        #expect(model.subtitleCueLoadState == .idle)
        model.updateMarkers(MarkersResponse(markers: [sharedChapter]))
        await model.selectChapter(oldChapter, state: oldState)
        #expect(model.position == 0)
        let freshState = model.chapterState
        await model.selectChapter(try #require(freshState.chapters.first), state: freshState)
        #expect(model.position == 2)
        #expect(model.playbackRate == 1.5)

        await model.retry(client: client)
        #expect(model.engine.sourceKind == .offline)
        #expect(model.playbackRate == 1.5)
        #expect(player.preferredRate == 1.5)
        #expect(!model.authExpired)
        #expect(log.requests.isEmpty)
        #expect(service.streamRequests.isEmpty)
        #expect(service.startCalls.isEmpty)
        #expect(service.savedStates.isEmpty)
        #expect(player.installed.count == 3)
        await model.finishSession()?.value
    }
}
