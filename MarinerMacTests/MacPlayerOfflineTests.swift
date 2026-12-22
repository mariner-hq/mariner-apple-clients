import Foundation
import Testing
@testable import MarinerKit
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
        let store = DownloadsStore(directory: root, userID: "u1", playbackProbe: { _ in true })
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
        let store = DownloadsStore(directory: root, userID: "u1", playbackProbe: { _ in true })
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

private final class MacOfflineEligibilityCounter: @unchecked Sendable {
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

private struct MacOfflineEligibilityRecord: Codable {
    let item: DownloadItem
    let bytes: Int
}

private func macOfflineEligibilityRoot() -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-offline-eligibility-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@discardableResult
private func seedMacOfflineEligibilityCopy(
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
        .encode(MacOfflineEligibilityRecord(item: item, bytes: data.count))
        .write(to: folder.appendingPathComponent("\(diskName).json"))
    return mediaURL
}

private func macOfflineEligibilityURLMatches(_ url: URL, downloadID: String) -> Bool {
    url.lastPathComponent.contains("copy_\(OfflineDownloads.digest(downloadID))")
}

@MainActor
private func macOfflineEligibilityOnlineSession(
    log: MacPartyRequestLog
) throws -> (session: MacPartyStubSession, store: SessionStore, active: SessionStore.Session) {
    let stub = MacPartyStubSession { request in
        log.append(request)
        return .init(status: 404, json: #"{"code":"not_found","message":"no offline fallback"}"#)
    }
    let (store, active) = try macPartyMakeSession(stub: stub)
    return (stub, store, active)
}

@MainActor
private final class MacOfflineEligibilityPlayBox {
    var played: [(String, String)] = []
}

private final class MacOfflineEligibilityFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private final class MacOfflineEligibilityGate: @unchecked Sendable {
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

@MainActor
private func macOfflineEligibilityPlayer() -> (player: MacPlayerFakePlayer, service: MacPlayerFakeService, model: MacPlayerModel) {
    let player = MacPlayerFakePlayer()
    player.assetDuration = 100
    let service = MacPlayerFakeService()
    let model = MacPlayerModel(player: player, serviceOverride: service, systemIntegration: nil)
    return (player, service, model)
}

@Suite("Mac offline eligibility", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacOfflineEligibilityTests {
    @Test("online request validates a cold valid copy on demand with zero network")
    func onlineRequestColdValidCopy() async throws {
        let root = macOfflineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedMacOfflineEligibilityCopy(
            root: root,
            downloadID: "d-valid",
            title: "Cold Copy",
            createdAt: 100
        )
        let calls = MacOfflineEligibilityCounter()
        let downloads = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = calls.increment()
                return true
            }
        )
        await downloads.restoreLocalCopies()
        #expect(downloads.playableLocalCopy(for: "movie") == nil)
        #expect(calls.count == 0)
        let rawURL = try #require(downloads.localURL(for: "movie", downloadID: "d-valid"))

        let log = MacPartyRequestLog()
        let online = try macOfflineEligibilityOnlineSession(log: log)
        defer { Task { await online.session.invalidate() } }
        let local = macOfflineEligibilityPlayer()
        let session = MacPlayerSession(
            request: .online(MediaItem(id: "movie", libraryId: "movies", title: "Movie", favorited: false)),
            windowController: MacPlayerWindowController(),
            model: local.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        defer { _ = session.finish() }
        await session.start(session: online.active, downloads: downloads, sessionStore: online.store)
        #expect(local.model.item?.title == "Cold Copy")
        #expect(local.model.isOfflinePlayback)
        #expect(local.model.engine.sourceKind == .offline)
        #expect(!local.model.usedOnlineService)
        #expect(calls.count == 1)
        #expect(local.service.startCalls.isEmpty)
        #expect(local.service.streamRequests.isEmpty)
        #expect(log.requests.isEmpty)
        #expect(local.player.installed.last?.url == rawURL)

        let repeatPlayer = macOfflineEligibilityPlayer()
        let repeatSession = MacPlayerSession(
            request: .online(MediaItem(id: "movie", libraryId: "movies", title: "Movie", favorited: false)),
            windowController: MacPlayerWindowController(),
            model: repeatPlayer.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        defer { _ = repeatSession.finish() }
        await repeatSession.start(session: online.active, downloads: downloads, sessionStore: online.store)
        #expect(repeatPlayer.model.engine.sourceKind == .offline)
        #expect(calls.count == 1)
        #expect(log.requests.isEmpty)
    }

    @Test("online request validates cold mixed renditions and preserves playable copy resume")
    func onlineRequestColdMixedRendition() async throws {
        let root = macOfflineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedMacOfflineEligibilityCopy(
            root: root,
            downloadID: "d-old",
            title: "Old Copy",
            createdAt: 100
        )
        try seedMacOfflineEligibilityCopy(
            root: root,
            downloadID: "d-new",
            title: "New Copy",
            createdAt: 200
        )
        let calls = MacOfflineEligibilityCounter()
        let downloads = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                _ = calls.increment()
                return macOfflineEligibilityURLMatches(url, downloadID: "d-old")
            }
        )
        await downloads.restoreLocalCopies()
        let rawOld = try #require(downloads.localPlaybackCopy(for: "movie", downloadID: "d-old"))
        #expect(await downloads.saveLocalResume(for: rawOld, position: 40, duration: 100))
        #expect(calls.count == 0)
        #expect(downloads.playableLocalCopy(for: "movie") == nil)

        let log = MacPartyRequestLog()
        let online = try macOfflineEligibilityOnlineSession(log: log)
        defer { Task { await online.session.invalidate() } }
        let local = macOfflineEligibilityPlayer()
        let session = MacPlayerSession(
            request: .online(MediaItem(id: "movie", libraryId: "movies", title: "Movie", favorited: false)),
            windowController: MacPlayerWindowController(),
            model: local.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        defer { _ = session.finish() }
        await session.start(session: online.active, downloads: downloads, sessionStore: online.store)
        #expect(local.model.item?.title == "Old Copy")
        #expect(local.model.isOfflinePlayback)
        #expect(!local.model.usedOnlineService)
        #expect(local.model.resumePromptPosition == 40)
        #expect(calls.count == 2)
        #expect(local.service.startCalls.isEmpty)
        #expect(local.service.streamRequests.isEmpty)
        #expect(local.service.savedStates.isEmpty)
        #expect(log.requests.isEmpty)
        await local.model.resumeFromPrompt()
        #expect(local.model.engine.sourceKind == .offline)
        #expect(local.player.installed.last?.url == rawOld.url)
        #expect(log.requests.isEmpty)
    }

    @Test("online request falls back online only after all cold copies validate unsupported")
    func onlineRequestAllUnsupportedFallsBackOnline() async throws {
        let root = macOfflineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedMacOfflineEligibilityCopy(
            root: root,
            downloadID: "d-new",
            title: "Unsupported New",
            createdAt: 200
        )
        try seedMacOfflineEligibilityCopy(
            root: root,
            downloadID: "d-old",
            title: "Unsupported Old",
            createdAt: 100
        )
        let calls = MacOfflineEligibilityCounter()
        let downloads = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = calls.increment()
                return false
            }
        )
        await downloads.restoreLocalCopies()
        #expect(downloads.playableLocalCopy(for: "movie") == nil)
        #expect(calls.count == 0)

        let log = MacPartyRequestLog()
        let online = try macOfflineEligibilityOnlineSession(log: log)
        defer { Task { await online.session.invalidate() } }
        let local = macOfflineEligibilityPlayer()
        let session = MacPlayerSession(
            request: .online(MediaItem(id: "movie", libraryId: "movies", title: "Movie", favorited: false)),
            windowController: MacPlayerWindowController(),
            model: local.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        defer { _ = session.finish() }
        await session.start(session: online.active, downloads: downloads, sessionStore: online.store)
        #expect(calls.count == 2)
        #expect(downloads.playableLocalCopy(for: "movie") == nil)
        #expect(local.model.usedOnlineService)
        #expect(!local.model.isOfflinePlayback)
        #expect(!log.requests.isEmpty)
        #expect(local.player.installed.isEmpty)
    }

    @Test("online request delayed validation is superseded by close or account change")
    func onlineRequestDelayedValidationSuperseded() async throws {
        let closeRoot = macOfflineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: closeRoot) }
        try seedMacOfflineEligibilityCopy(
            root: closeRoot,
            downloadID: "d-close",
            title: "Closing Copy",
            createdAt: 100
        )
        let closeGate = MacOfflineEligibilityGate()
        let closeCalls = MacOfflineEligibilityCounter()
        let closeDownloads = DownloadsStore(
            directory: closeRoot,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                _ = closeCalls.increment()
                await closeGate.wait()
                return true
            }
        )
        await closeDownloads.restoreLocalCopies()
        let closeSaved = try #require(closeDownloads.items.first)
        let closeLog = MacPartyRequestLog()
        let closeOnline = try macOfflineEligibilityOnlineSession(log: closeLog)
        defer { Task { await closeOnline.session.invalidate() } }
        let closePlayer = macOfflineEligibilityPlayer()
        let closeSession = MacPlayerSession(
            request: .online(MediaItem(id: "movie", libraryId: "movies", title: "Movie", favorited: false)),
            windowController: MacPlayerWindowController(),
            model: closePlayer.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        let closeStart = Task { @MainActor in
            await closeSession.start(
                session: closeOnline.active,
                downloads: closeDownloads,
                sessionStore: closeOnline.store
            )
        }
        try await macPartyWait("close delayed probe starts") {
            closeCalls.count == 1
                && closeDownloads.playbackValidationState(for: closeSaved) == .checking
        }
        _ = closeSession.finish()
        closeGate.open()
        await closeStart.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(closePlayer.model.item == nil)
        #expect(closePlayer.model.engine.sourceKind == nil)
        #expect(!closePlayer.model.isOfflinePlayback)
        #expect(!closePlayer.model.usedOnlineService)
        #expect(closePlayer.player.installed.isEmpty)
        #expect(closeLog.requests.isEmpty)

        let accountRoot = macOfflineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: accountRoot) }
        try seedMacOfflineEligibilityCopy(
            root: accountRoot,
            downloadID: "d-account",
            title: "Account Copy",
            createdAt: 100
        )
        let accountGate = MacOfflineEligibilityGate()
        let accountCalls = MacOfflineEligibilityCounter()
        let accountProbeFinished = MacOfflineEligibilityFlag()
        let accountDownloads = DownloadsStore(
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
        await accountDownloads.restoreLocalCopies()
        let accountSaved = try #require(accountDownloads.items.first)
        let accountLog = MacPartyRequestLog()
        let accountOnline = try macOfflineEligibilityOnlineSession(log: accountLog)
        defer { Task { await accountOnline.session.invalidate() } }
        let accountPlayer = macOfflineEligibilityPlayer()
        let accountSession = MacPlayerSession(
            request: .online(MediaItem(id: "movie", libraryId: "movies", title: "Movie", favorited: false)),
            windowController: MacPlayerWindowController(),
            model: accountPlayer.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        let accountStart = Task { @MainActor in
            await accountSession.start(
                session: accountOnline.active,
                downloads: accountDownloads,
                sessionStore: accountOnline.store
            )
        }
        try await macPartyWait("account delayed probe starts") {
            accountCalls.count == 1
                && accountDownloads.playbackValidationState(for: accountSaved) == .checking
        }
        accountOnline.store.handleUnauthorized(for: accountOnline.active.client)
        accountDownloads.invalidate()
        accountGate.open()
        await accountStart.value
        try await macPartyWait("account probe completion") {
            accountProbeFinished.isSet
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(accountOnline.store.currentSession == nil)
        #expect(accountPlayer.model.item == nil)
        #expect(accountPlayer.model.engine.sourceKind == nil)
        #expect(!accountPlayer.model.isOfflinePlayback)
        #expect(!accountPlayer.model.usedOnlineService)
        #expect(accountPlayer.player.installed.isEmpty)
        #expect(accountLog.requests.isEmpty)
        #expect(accountDownloads.playableLocalCopy(for: "movie") == nil)
    }

    @Test("explicit offline request validates only the exact copy and fails safely offline")
    func explicitOfflineSelection() async throws {
        let root = macOfflineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedMacOfflineEligibilityCopy(
            root: root,
            downloadID: "d-good",
            title: "Good Copy",
            createdAt: 100
        )
        try seedMacOfflineEligibilityCopy(
            root: root,
            downloadID: "d-bad",
            title: "Bad Copy",
            createdAt: 200
        )
        let calls = MacOfflineEligibilityCounter()
        let downloads = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                _ = calls.increment()
                return macOfflineEligibilityURLMatches(url, downloadID: "d-good")
            }
        )
        await downloads.restoreLocalCopies()
        let log = MacPartyRequestLog()
        let online = try macOfflineEligibilityOnlineSession(log: log)
        defer { Task { await online.session.invalidate() } }

        let goodPlayer = macOfflineEligibilityPlayer()
        let goodSession = MacPlayerSession(
            request: .offline(itemId: "movie", downloadID: "d-good"),
            windowController: MacPlayerWindowController(),
            model: goodPlayer.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        defer { _ = goodSession.finish() }
        await goodSession.start(session: online.active, downloads: downloads, sessionStore: online.store)
        #expect(goodPlayer.model.item?.title == "Good Copy")
        #expect(goodPlayer.model.isOfflinePlayback)
        #expect(goodPlayer.model.engine.sourceKind == .offline)
        #expect(calls.count == 1)
        #expect(log.requests.isEmpty)
        #expect(
            goodPlayer.player.installed.last?.url
                == downloads.localURL(for: "movie", downloadID: "d-good")
        )

        let badPlayer = macOfflineEligibilityPlayer()
        let badSession = MacPlayerSession(
            request: .offline(itemId: "movie", downloadID: "d-bad"),
            windowController: MacPlayerWindowController(),
            model: badPlayer.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        defer { _ = badSession.finish() }
        await badSession.start(session: online.active, downloads: downloads, sessionStore: online.store)
        #expect(calls.count == 2)
        #expect(badPlayer.model.phase == .unavailable(
            AppLanguage.strings.player.offlineCopyUnavailable
        ))
        #expect(badPlayer.model.isOfflinePlayback)
        #expect(!badPlayer.model.usedOnlineService)
        #expect(badPlayer.model.engine.sourceKind == nil)
        #expect(badPlayer.player.installed.isEmpty)
        #expect(log.requests.isEmpty)
    }

    @Test("Mac Downloads playback gate rejects unsupported copies and accepts the exact validated copy")
    func macDownloadsPlaybackGate() async throws {
        let root = macOfflineEligibilityRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedMacOfflineEligibilityCopy(
            root: root,
            downloadID: "d-bad",
            title: "Unsupported Copy",
            createdAt: 200
        )
        try seedMacOfflineEligibilityCopy(
            root: root,
            downloadID: "d-good",
            title: "Playable Copy",
            createdAt: 100
        )
        let downloads = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                macOfflineEligibilityURLMatches(url, downloadID: "d-good")
            }
        )
        await downloads.restoreLocalCopies()
        await downloads.validatePlaybackIfNeeded(for: "movie")
        let bad = try #require(downloads.items.first { $0.id == "d-bad" })
        let good = try #require(downloads.items.first { $0.id == "d-good" })
        let played = MacOfflineEligibilityPlayBox()
        let handler: @MainActor @Sendable (String, String) -> Void = { itemID, downloadID in
            played.played.append((itemID, downloadID))
        }
        #expect(!MacDownloadPlayback.canPlay(download: bad, downloads: downloads, handler: handler))
        #expect(!MacDownloadPlayback.play(download: bad, downloads: downloads, handler: handler))
        #expect(played.played.isEmpty)
        let badRow = MacDownloadRowModel(
            download: bad,
            isSaved: downloads.isSaved(bad),
            isBusy: false,
            hasLocalFile: downloads.localURL(for: "movie", downloadID: bad.id) != nil,
            localTransfer: downloads.localTransfers[bad.id],
            playbackValidation: downloads.playbackValidationState(for: bad),
            hasPlayHandler: true
        )
        #expect(!badRow.canPlayOffline)
        #expect(badRow.showsPlaybackGuidance)
        #expect(MacDownloadPlayback.canPlay(download: good, downloads: downloads, handler: handler))
        #expect(MacDownloadPlayback.play(download: good, downloads: downloads, handler: handler))
        #expect(played.played.count == 1)
        #expect(played.played.first?.0 == "movie")
        #expect(played.played.first?.1 == "d-good")
        #expect(!MacDownloadPlayback.play(download: good, downloads: downloads, handler: nil))
        let goodRow = MacDownloadRowModel(
            download: good,
            isSaved: downloads.isSaved(good),
            isBusy: false,
            hasLocalFile: downloads.localURL(for: "movie", downloadID: good.id) != nil,
            localTransfer: downloads.localTransfers[good.id],
            playbackValidation: downloads.playbackValidationState(for: good),
            hasPlayHandler: true
        )
        #expect(goodRow.canPlayOffline)
    }
}
