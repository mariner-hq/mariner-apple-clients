import AVFoundation
import Foundation
import MarinerKit
import Testing
@testable import Mariner

@Suite("Mini-player metrics and presentation")
@MainActor
struct MiniPlayerPresentationTests {
    private let strings = AppStrings.forLocale(.en)
    private let locale = AppLocale.en.foundationLocale

    @Test("progress, time text and fill width clamp safely")
    func progressMetrics() {
        #expect(MiniPlayerMetrics.progressFraction(position: 50, duration: 100) == 0.5)
        #expect(MiniPlayerMetrics.progressFraction(position: -5, duration: 100) == 0)
        #expect(MiniPlayerMetrics.progressFraction(position: 150, duration: 100) == 1)
        #expect(MiniPlayerMetrics.progressFraction(position: 5, duration: 0) == 0)
        #expect(MiniPlayerMetrics.progressFraction(position: .nan, duration: 100) == 0)
        #expect(MiniPlayerMetrics.progressFraction(position: 5, duration: .infinity) == 0)
        #expect(MiniPlayerMetrics.currentTimeText(position: 42) == "0:42")
        #expect(MiniPlayerMetrics.currentTimeText(position: .nan) == "0:00")
        #expect(MiniPlayerMetrics.progressFillWidth(availableWidth: 200, fraction: 0.25) == 50)
        #expect(MiniPlayerMetrics.progressFillWidth(availableWidth: 200, fraction: 0) == 0)
        #expect(MiniPlayerMetrics.progressFillWidth(availableWidth: 200, fraction: 0.001) == 2)
        #expect(MiniPlayerMetrics.progressFillWidth(availableWidth: 0, fraction: 1) == 0)
    }

    @Test("skip controls appear only when the row keeps readable info")
    func skipControlThresholds() {
        #expect(!MiniPlayerMetrics.showsSkipControls(
            availableWidth: 272,
            controlSize: 44,
            isAccessibilitySize: false
        ))
        #expect(MiniPlayerMetrics.showsSkipControls(
            availableWidth: 342,
            controlSize: 44,
            isAccessibilitySize: false
        ))
        #expect(MiniPlayerMetrics.showsSkipControls(
            availableWidth: 272,
            controlSize: 44,
            isAccessibilitySize: true
        ))
        #expect(!MiniPlayerMetrics.showsSkipControls(
            availableWidth: 310,
            controlSize: 52,
            isAccessibilitySize: false
        ))
    }

    @Test("playing item shows title, context, progress and accessible action labels")
    func playingPresentation() {
        let item = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            year: 2016,
            favorited: false
        )
        let state = MiniPlayerPresentation(
            item: item,
            phase: .ready,
            position: 42,
            duration: 600,
            isPlaying: true,
            strings: strings,
            locale: locale
        )
        #expect(state.title == "Arrival")
        #expect(state.context == "2016")
        #expect(state.currentTimeText == "0:42")
        #expect(state.timelineAccessibilityValue == "0:42 / 10:00")
        #expect(abs(state.progressFraction - 0.07) < 0.0001)
        #expect(state.isPlaying)
        #expect(state.isPlayable)
        #expect(state.expandAccessibilityLabel == "Expand player, Arrival")
        #expect(state.expandAccessibilityValue == "2016, 0:42 / 10:00")
    }

    @Test("episode context, loading, failure and unavailable copy stay honest")
    func statePresentation() {
        let episode = MediaItem(
            id: "e2",
            libraryId: "tv",
            title: "Harbor Lights",
            positionSeconds: 10,
            durationSeconds: 100,
            episodeNumber: 2,
            seasonNumber: 1,
            showTitle: "The Long Way Home",
            favorited: false
        )
        let episodeState = MiniPlayerPresentation(
            item: episode,
            phase: .ready,
            position: 10,
            duration: 100,
            isPlaying: false,
            strings: strings,
            locale: locale
        )
        #expect(episodeState.context == "S1 E2 · The Long Way Home")
        #expect(!episodeState.isPlaying)
        #expect(episodeState.isPlayable)

        let loading = MiniPlayerPresentation(
            item: nil,
            phase: .loading,
            position: 0,
            duration: 0,
            isPlaying: false,
            strings: strings,
            locale: locale
        )
        #expect(loading.title == strings.player.preparing)
        #expect(loading.context == nil)
        #expect(!loading.isPlayable)
        #expect(!loading.isPlaying)
        #expect(loading.timelineAccessibilityValue == nil)

        let failedWithItem = MiniPlayerPresentation(
            item: episode,
            phase: .failed("network"),
            position: 10,
            duration: 100,
            isPlaying: true,
            strings: strings,
            locale: locale
        )
        #expect(failedWithItem.title == "Harbor Lights")
        #expect(failedWithItem.context == strings.player.playbackFailed)
        #expect(!failedWithItem.isPlayable)
        #expect(!failedWithItem.isPlaying)

        let failedWithoutItem = MiniPlayerPresentation(
            item: nil,
            phase: .failed("network"),
            position: 0,
            duration: 0,
            isPlaying: false,
            strings: strings,
            locale: locale
        )
        #expect(failedWithoutItem.title == strings.player.couldNotPlay)
        #expect(failedWithoutItem.context == nil)

        let unavailable = MiniPlayerPresentation(
            item: nil,
            phase: .unavailable("gone"),
            position: 0,
            duration: 0,
            isPlaying: false,
            strings: strings,
            locale: locale
        )
        #expect(unavailable.title == strings.player.couldNotPlay)
        #expect(!unavailable.isPlayable)
    }

    @Test("minimize and expand strings exist in every locale")
    func localizedActionStrings() {
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            #expect(!catalog.player.minimizePlayer.isEmpty, "\(locale.rawValue)")
            #expect(!catalog.player.expandPlayer.isEmpty, "\(locale.rawValue)")
            #expect(catalog.player.minimizePlayer != catalog.player.expandPlayer, "\(locale.rawValue)")
        }
    }
}

@Suite("Player session lifecycle", .serialized)
@MainActor
struct PlayerSessionLifecycleTests {
    private func offlineClient() -> (client: MarinerClient, session: URLSession) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MiniPlayerUnexpectedRequestURLProtocol.self]
        let urlSession = URLSession(configuration: configuration)
        let client = MarinerClient(
            baseURL: URL(string: "https://mariner.test")!,
            token: "viewer",
            session: urlSession
        )
        return (client, urlSession)
    }

    @Test("one model survives minimize and expand; offline close ends playback without a home refresh")
    func minimizeExpandClose() async throws {
        let payload = try MiniPlayerTestSupport.silenceData()
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "m-session", downloadID: "d1", title: "Arrival", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let session = PlayerSession(downloads: store)
        session.play(itemId: "m-session", client: network.client, downloadID: "d1")
        #expect(session.presentation == .full)
        #expect(session.request == PlayerSession.Request(itemId: "m-session", downloadID: "d1"))
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m-session"
                && session.model.isOfflinePlayback
                && session.model.engine.sourceKind == .offline
        }
        #expect(loaded)
        let model = session.model
        #expect(!model.engine.isTornDown)
        #expect(model.item?.title == "Arrival")

        let counter = MiniPlayerNotificationCounter()
        let token = NotificationCenter.default.addObserver(
            forName: .homeFeedDidChange,
            object: nil,
            queue: nil
        ) { _ in counter.increment() }
        defer { NotificationCenter.default.removeObserver(token) }

        session.minimize()
        #expect(session.presentation == .minimized)
        #expect(session.model === model)
        #expect(!model.engine.isTornDown)
        #expect(model.isNextUpSuspended)
        #expect(counter.value == 0)

        session.expand()
        #expect(session.presentation == .full)
        #expect(session.model === model)
        #expect(!model.isNextUpSuspended)
        #expect(!model.engine.isTornDown)
        #expect(model.engine.sourceKind == .offline)

        session.minimize()
        #expect(session.presentation == .minimized)
        session.close()
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(model.engine.isTornDown)
        #expect(session.model !== model)
        #expect(counter.value == 0)
        #expect(!session.pip.isActive)

        session.close()
        session.tearDown()
        #expect(counter.value == 0)

        session.play(itemId: "m-session", client: network.client, downloadID: "d1")
        let reloaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m-session"
                && session.model.isOfflinePlayback
                && session.model.engine.sourceKind == .offline
        }
        #expect(reloaded)
        #expect(session.model !== model)
        #expect(!session.model.engine.isTornDown)
        let secondModel = session.model
        session.close()
        #expect(secondModel.engine.isTornDown)
        #expect(counter.value == 0)
    }

    @Test("a new play request replaces the existing session and tears down the old model")
    func newPlayRequestReplacesSession() async throws {
        let payload = try MiniPlayerTestSupport.silenceData()
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "m-first", downloadID: "d1", title: "First Film", payload: payload),
            (itemId: "m-second", downloadID: "d2", title: "Second Film", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let session = PlayerSession(downloads: store)

        let counter = MiniPlayerNotificationCounter()
        let token = NotificationCenter.default.addObserver(
            forName: .homeFeedDidChange,
            object: nil,
            queue: nil
        ) { _ in counter.increment() }
        defer { NotificationCenter.default.removeObserver(token) }

        session.play(itemId: "m-first", client: network.client, downloadID: "d1")
        let firstLoaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m-first" && session.model.isOfflinePlayback
        }
        #expect(firstLoaded)
        let firstModel = session.model
        session.minimize()
        #expect(session.presentation == .minimized)

        session.play(itemId: "m-second", client: network.client, downloadID: "d2")
        #expect(session.presentation == .full)
        #expect(session.request == PlayerSession.Request(itemId: "m-second", downloadID: "d2"))
        #expect(firstModel.engine.isTornDown)
        #expect(session.model !== firstModel)
        #expect(!session.model.isNextUpSuspended)
        #expect(counter.value == 0)

        let secondLoaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m-second"
                && session.model.isOfflinePlayback
                && session.model.engine.sourceKind == .offline
        }
        #expect(secondLoaded)
        #expect(session.model.item?.title == "Second Film")
        #expect(!session.model.engine.isTornDown)
        #expect(firstModel.engine.isTornDown)

        let secondModel = session.model
        session.close()
        #expect(secondModel.engine.isTornDown)
        #expect(session.presentation == .hidden)
        #expect(counter.value == 0)
    }

    @Test("shell teardown clears minimized playback without a home refresh")
    func shellTeardownClearsSession() async throws {
        let payload = try MiniPlayerTestSupport.silenceData()
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "m-teardown", downloadID: "d1", title: "Teardown", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let session = PlayerSession(downloads: store)

        let counter = MiniPlayerNotificationCounter()
        let token = NotificationCenter.default.addObserver(
            forName: .homeFeedDidChange,
            object: nil,
            queue: nil
        ) { _ in counter.increment() }
        defer { NotificationCenter.default.removeObserver(token) }

        session.play(itemId: "m-teardown", client: network.client, downloadID: "d1")
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m-teardown" && session.model.isOfflinePlayback
        }
        #expect(loaded)
        let model = session.model
        session.minimize()
        #expect(session.presentation == .minimized)

        session.tearDown()
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(model.engine.isTornDown)
        #expect(!session.pip.isActive)
        #expect(counter.value == 0)
        #expect(!session.isActive)
        #expect(!session.isMinimized)
        #expect(!session.isFullPlayerPresented)

        session.tearDown()
        #expect(counter.value == 0)
    }

    private func onlineHandler(
        log: MiniPlayerRequestLog,
        savedState: (@Sendable () -> Double?)? = nil,
        technicalJSON: String = MiniPlayerTestSupport.onlineTechnicalJSON,
        itemStatus: Int = 200
    ) -> MiniPlayerStubURLProtocol.Handler {
        { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/me/preferences" {
                return .init(json: MiniPlayerTestSupport.onlinePreferencesJSON)
            }
            if method == "GET", path.hasPrefix("/api/v1/items/") {
                let parts = path.split(separator: "/").map(String.init)
                if parts.count == 4, parts[0] == "api", parts[1] == "v1", parts[2] == "items" {
                    if itemStatus != 200 {
                        return .init(
                            status: itemStatus,
                            json: #"{"code":"server_error","message":"load failed"}"#
                        )
                    }
                    return .init(json: MiniPlayerTestSupport.onlineItemJSON(id: parts[3]))
                }
                if parts.count == 5, parts[4] == "technical-info" {
                    return .init(json: technicalJSON)
                }
                if parts.count == 5, parts[4] == "playback-state" {
                    if let savedState, let position = savedState() {
                        return .init(
                            json: MiniPlayerTestSupport.playbackStateJSON(
                                itemId: parts[3],
                                position: position
                            )
                        )
                    }
                    return .init(status: 404, json: #"{"code":"not_found","message":"no resume"}"#)
                }
            }
            if path.hasSuffix("/markers") {
                return .init(json: #"{"markers":[],"analysis_status":"completed"}"#)
            }
            if path.hasSuffix("/subtitles") {
                return .init(json: "[]")
            }
            if path.hasSuffix("/next-up") {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path.hasSuffix("/trickplay") {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
    }

    private func onlineClient(
        session: URLSession,
        token: String = "viewer"
    ) throws -> MarinerClient {
        MarinerClient(
            baseURL: try #require(URL(string: "https://mariner.test")),
            token: token,
            session: session
        )
    }

    private func directHarness(downloads: DownloadsStore) -> MiniPlayerSessionHarness {
        MiniPlayerSessionHarness(downloads: downloads) { service, _ in
            service.streamURLResult = URL(string: "http://mariner.test:7797/api/v1/items/m1/stream")
        }
    }

    private func activeOwnerCount(_ session: PlayerSession) -> Int {
        (session.isActive ? 1 : 0) + (session.isPartyLiveActive ? 1 : 0)
    }

    private func observeHomeRefresh(
        _ recorder: MiniPlayerHomeRefreshRecorder
    ) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: .homeFeedDidChange,
            object: nil,
            queue: nil
        ) { notification in
            recorder.record(notification)
        }
    }

    @Test("Home refresh scopes match only the originating account")
    func homeRefreshScope() throws {
        let clientA = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797")),
            token: "viewer-a"
        )
        let clientB = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797")),
            token: "viewer-b"
        )
        #expect(HomeFeedRefreshScope.matches(nil, client: clientA))
        #expect(HomeFeedRefreshScope.matches(clientA.cacheNamespace.uuidString, client: clientA))
        #expect(!HomeFeedRefreshScope.matches(clientA.cacheNamespace.uuidString, client: clientB))
        #expect(!HomeFeedRefreshScope.matches("another-scope", client: clientA))
        #expect(!HomeFeedRefreshScope.matches(42, client: clientA))
    }

    @Test("online close hides immediately, drains final progress, then refreshes once")
    func onlineCloseDrainsProgressBeforeRefresh() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(handler: onlineHandler(log: log))
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loaded)
        let model = session.model
        let service = try #require(harness.services.last)
        await model.engine.handle(.timeMoved(42))
        #expect(model.position == 42)

        let gate = MiniPlayerSuspension()
        service.saveSuspension = gate
        session.close()
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(session.model !== model)
        #expect(model.engine.isTornDown)
        await gate.waitUntilSuspended()
        #expect(recorder.count == 0)

        session.close()
        session.close()
        #expect(recorder.count == 0)
        gate.release()
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshed)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
        #expect(HomeFeedRefreshScope.matches(scope, client: client))
        let saved = try #require(service.savedStates.last)
        #expect(saved.itemId == "m1")
        #expect(abs(saved.position - 42) < 0.001)
        #expect(abs(saved.duration - 600) < 0.001)
        session.close()
        #expect(recorder.count == 1)
    }

    @Test("online close still dismisses and refreshes once when final progress fails")
    func onlineCloseProgressFailure() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(handler: onlineHandler(log: log))
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loaded)
        let model = session.model
        let service = try #require(harness.services.last)
        await model.engine.handle(.timeMoved(42))
        service.saveError = URLError(.notConnectedToInternet)

        session.close()
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(session.model !== model)
        #expect(model.engine.isTornDown)
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshed)
        #expect(recorder.count == 1)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
        #expect(!model.authExpired)
        #expect(service.savedStates.last?.itemId == "m1")
        #expect(abs((service.savedStates.last?.position ?? 0) - 42) < 0.001)
    }

    @Test("unauthorized final progress preserves auth expiry and still refreshes once")
    func onlineCloseProgressUnauthorized() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(handler: onlineHandler(log: log))
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loaded)
        let model = session.model
        let service = try #require(harness.services.last)
        await model.engine.handle(.timeMoved(42))
        service.saveError = MarinerError.unauthorized

        session.close()
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(model.engine.isTornDown)
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshed)
        #expect(recorder.count == 1)
        #expect(model.authExpired)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
        #expect(service.savedStates.last?.itemId == "m1")
    }

    @Test("online load failure still dismisses immediately and refreshes once")
    func onlineLoadFailureRefresh() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(
            handler: onlineHandler(log: log, itemStatus: 500)
        )
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let failed = await MiniPlayerTestSupport.waitUntil {
            if case .failed = session.model.phase {
                return session.model.usedOnlineService
            }
            return false
        }
        #expect(failed)
        let model = session.model
        session.close()
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(model.engine.isTornDown)
        #expect(recorder.count == 1)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
    }

    @Test("tearDown suppresses a pending close refresh while preserving old progress")
    func tearDownSuppressesPendingCloseRefresh() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(handler: onlineHandler(log: log))
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loaded)
        let oldModel = session.model
        let oldService = try #require(harness.services.last)
        await oldModel.engine.handle(.timeMoved(42))
        let gate = MiniPlayerSuspension()
        oldService.saveSuspension = gate
        session.close()
        await gate.waitUntilSuspended()

        session.tearDown()
        gate.release()
        session.play(itemId: "m1", client: client)
        let reloaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(reloaded)
        #expect(recorder.count == 0)
        #expect(oldModel.engine.isTornDown)
        #expect(abs((oldService.savedStates.last?.position ?? 0) - 42) < 0.001)

        session.close()
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshed)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
    }

    @Test("replacing across accounts isolates pending writes and refresh scopes")
    func accountChangeReplacementIsolation() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(handler: onlineHandler(log: log))
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let clientA = try onlineClient(session: network, token: "viewer-a")
        let clientB = try onlineClient(session: network, token: "viewer-b")
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: clientA)
        let loadedA = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loadedA)
        let modelA = session.model
        let serviceA = try #require(harness.services.last)
        await modelA.engine.handle(.timeMoved(42))
        let gate = MiniPlayerSuspension()
        serviceA.saveSuspension = gate
        session.close()
        await gate.waitUntilSuspended()

        session.play(itemId: "m1", client: clientB)
        let loadedB = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loadedB)
        #expect(session.presentation == .full)
        #expect(session.request == PlayerSession.Request(itemId: "m1", downloadID: nil))
        let modelB = session.model
        #expect(modelB !== modelA)
        let serviceB = try #require(harness.services.last)
        #expect(serviceB !== serviceA)
        #expect(modelA.engine.isTornDown)
        #expect(recorder.count == 0)
        let initialA = log.requests.filter {
            $0.url?.path == "/api/v1/items/m1"
                && $0.value(forHTTPHeaderField: "Authorization") == "Bearer viewer-a"
        }
        let initialB = log.requests.filter {
            $0.url?.path == "/api/v1/items/m1"
                && $0.value(forHTTPHeaderField: "Authorization") == "Bearer viewer-b"
        }
        #expect(initialA.count == 1)
        #expect(initialB.count == 1)
        #expect(serviceA.savedStates.allSatisfy { $0.itemId == "m1" })
        #expect(abs((serviceA.savedStates.last?.position ?? 0) - 42) < 0.001)

        await modelB.engine.handle(.timeMoved(60))
        session.close()
        let refreshedB = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshedB)
        let scopeB = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scopeB == clientB.cacheNamespace.uuidString)
        #expect(HomeFeedRefreshScope.matches(scopeB, client: clientB))
        #expect(!HomeFeedRefreshScope.matches(scopeB, client: clientA))
        #expect(abs((serviceB.savedStates.last?.position ?? 0) - 60) < 0.001)

        gate.release()
        let refreshedA = await MiniPlayerTestSupport.waitUntil { recorder.count == 2 }
        #expect(refreshedA)
        let scopes = recorder.objects.compactMap { $0 }
        #expect(scopes == [clientB.cacheNamespace.uuidString, clientA.cacheNamespace.uuidString])
        #expect(HomeFeedRefreshScope.matches(scopes[1], client: clientA))
        #expect(!HomeFeedRefreshScope.matches(scopes[1], client: clientB))
    }

    @Test("replacement waits for prior final progress so resume state is fresh")
    func replacementWaitsForPriorProgress() async throws {
        let log = MiniPlayerRequestLog()
        let saved = MiniPlayerSavedStateCursor()
        let network = MiniPlayerTestSupport.makeStubSession(
            handler: onlineHandler(log: log, savedState: { saved.position() })
        )
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loaded)
        let oldModel = session.model
        let oldService = try #require(harness.services.last)
        await oldModel.engine.handle(.timeMoved(42))
        #expect(log.count(path: "/api/v1/items/m1/playback-state", method: "GET") == 1)

        let gate = MiniPlayerSuspension()
        oldService.saveSuspension = gate
        oldService.onSave = { _, position in saved.set(position) }
        session.play(itemId: "m1", client: client)
        let newModel = session.model
        #expect(newModel !== oldModel)
        #expect(session.presentation == .full)
        await gate.waitUntilSuspended()
        let progressedEarly = await MiniPlayerTestSupport.waitUntil(timeout: .milliseconds(200)) {
            newModel.item != nil || log.count(path: "/api/v1/items/m1/playback-state", method: "GET") > 1
        }
        #expect(!progressedEarly)
        #expect(oldModel.engine.isTornDown)

        gate.release()
        let resumed = await MiniPlayerTestSupport.waitUntil {
            newModel.resumePromptPosition == 42
        }
        #expect(resumed)
        #expect(log.count(path: "/api/v1/items/m1/playback-state", method: "GET") == 2)
        #expect(newModel.position == 42)
        #expect(saved.position() == 42)
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshed)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
    }

    @Test("HLS close preserves session release and refreshes after all cleanup drains")
    func hlsClosePreservesCleanup() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(
            handler: onlineHandler(
                log: log,
                technicalJSON: MiniPlayerTestSupport.onlineHLSTechnicalJSON
            )
        )
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = MiniPlayerSessionHarness(downloads: downloads) { service, _ in
            service.hlsSession = HlsSession(
                sessionId: "hls-session",
                masterPlaylistUrl: "/api/v1/hls/hls-session/master.m3u8",
                activeTiers: [],
                durationSeconds: 600,
                startSeconds: 0
            )
        }
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .hls
        }
        #expect(loaded)
        let model = session.model
        let service = try #require(harness.services.last)
        await model.engine.handle(.timeMoved(30))
        let saveGate = MiniPlayerSuspension()
        let endGate = MiniPlayerSuspension()
        service.saveSuspension = saveGate
        service.endSuspension = endGate

        session.close()
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(model.engine.isTornDown)
        await saveGate.waitUntilSuspended()
        await endGate.waitUntilSuspended()
        #expect(recorder.count == 0)
        saveGate.release()
        #expect(recorder.count == 0)
        endGate.release()
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshed)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.count == 1)
        #expect(service.endCalls.first?.sessionId == "hls-session")
        #expect(
            service.endCalls.first?.clientSessionId
                == service.startCalls.first?.clientSessionId
        )
    }

    @Test("pending teardown does not block unrelated online playback")
    func pendingTeardownDoesNotBlockUnrelatedPlayback() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(handler: onlineHandler(log: log))
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loadedFirst = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loadedFirst)
        let firstModel = session.model
        let firstService = try #require(harness.services.last)
        await firstModel.engine.handle(.timeMoved(42))
        let gate = MiniPlayerSuspension()
        firstService.saveSuspension = gate
        session.close()
        await gate.waitUntilSuspended()

        session.play(itemId: "m2", client: client)
        let loadedSecond = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m2" && session.model.engine.sourceKind == .direct
        }
        #expect(loadedSecond)
        #expect(session.presentation == .full)
        #expect(session.request == PlayerSession.Request(itemId: "m2", downloadID: nil))
        let secondModel = session.model
        let secondService = try #require(harness.services.last)
        #expect(secondModel !== firstModel)
        #expect(secondService !== firstService)
        #expect(recorder.count == 0)
        await secondModel.engine.handle(.timeMoved(15))

        gate.release()
        let firstRefreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(firstRefreshed)
        let firstScope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(firstScope == client.cacheNamespace.uuidString)
        #expect(abs((firstService.savedStates.last?.position ?? 0) - 42) < 0.001)

        session.close()
        let secondRefreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 2 }
        #expect(secondRefreshed)
        #expect(recorder.objects.compactMap { $0 } == [
            client.cacheNamespace.uuidString,
            client.cacheNamespace.uuidString,
        ])
        #expect(abs((secondService.savedStates.last?.position ?? 0) - 15) < 0.001)
    }

    @Test("pending HLS release does not block an offline start")
    func pendingHLSTeardownDoesNotBlockOfflineStart() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(
            handler: onlineHandler(
                log: log,
                technicalJSON: MiniPlayerTestSupport.onlineHLSTechnicalJSON
            )
        )
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let payload = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "m-offline", downloadID: "d1", title: "Local Film", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = MiniPlayerSessionHarness(downloads: downloads) { service, _ in
            service.hlsSession = HlsSession(
                sessionId: "hls-session",
                masterPlaylistUrl: "/api/v1/hls/hls-session/master.m3u8",
                activeTiers: [],
                durationSeconds: 600,
                startSeconds: 0
            )
        }
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loadedOnline = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .hls
        }
        #expect(loadedOnline)
        let onlineModel = session.model
        let onlineService = try #require(harness.services.last)
        await onlineModel.engine.handle(.timeMoved(30))
        let endGate = MiniPlayerSuspension()
        onlineService.endSuspension = endGate

        session.close()
        await endGate.waitUntilSuspended()
        #expect(recorder.count == 0)

        session.play(itemId: "m-offline", client: client, downloadID: "d1")
        let loadedOffline = await MiniPlayerTestSupport.waitUntil {
            session.model.isOfflinePlayback && session.model.engine.sourceKind == .offline
        }
        #expect(loadedOffline)
        #expect(session.presentation == .full)
        #expect(session.request == PlayerSession.Request(itemId: "m-offline", downloadID: "d1"))
        #expect(onlineModel.engine.isTornDown)
        #expect(recorder.count == 0)

        endGate.release()
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshed)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
        #expect(onlineService.endCalls.count == 1)

        session.close()
        #expect(recorder.count == 1)
    }

    @Test("Next Up active item keys teardown barrier for stale-resume protection")
    func nextUpActiveItemBarrier() async throws {
        let log = MiniPlayerRequestLog()
        let saved = MiniPlayerSavedStateCursor()
        let network = MiniPlayerTestSupport.makeStubSession(
            handler: onlineHandler(log: log, savedState: { saved.position() })
        )
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let payload = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "m-offline", downloadID: "d1", title: "Local Film", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loadedFirst = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loadedFirst)
        #expect(session.request == PlayerSession.Request(itemId: "m1", downloadID: nil))

        await session.model.load(itemId: "m2", client: client)
        #expect(session.request == PlayerSession.Request(itemId: "m1", downloadID: nil))
        #expect(session.model.item?.id == "m2")
        #expect(session.model.engine.sourceKind == .direct)
        let activeModel = session.model
        let activeService = try #require(harness.services.last)
        #expect(activeModel.itemId == "m2")
        await activeModel.engine.handle(.timeMoved(42))
        #expect(log.count(path: "/api/v1/items/m2/playback-state", method: "GET") == 1)

        let gate = MiniPlayerSuspension()
        activeService.saveSuspension = gate
        activeService.onSave = { _, position in saved.set(position) }
        session.close()
        #expect(session.presentation == .hidden)
        await gate.waitUntilSuspended()
        #expect(recorder.count == 0)

        session.play(itemId: "m1", client: client)
        let loadedOriginal = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loadedOriginal)
        session.close()
        let originalRefreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(originalRefreshed)

        session.play(itemId: "m-offline", client: client, downloadID: "d1")
        let loadedOffline = await MiniPlayerTestSupport.waitUntil {
            session.model.isOfflinePlayback && session.model.engine.sourceKind == .offline
        }
        #expect(loadedOffline)
        session.close()
        #expect(recorder.count == 1)

        session.play(itemId: "m2", client: client)
        let reopened = session.model
        let progressedEarly = await MiniPlayerTestSupport.waitUntil(timeout: .milliseconds(200)) {
            reopened.item != nil
                || log.count(path: "/api/v1/items/m2/playback-state", method: "GET") > 1
        }
        #expect(!progressedEarly)
        gate.release()
        let resumed = await MiniPlayerTestSupport.waitUntil {
            reopened.resumePromptPosition == 42
        }
        #expect(resumed)
        #expect(log.count(path: "/api/v1/items/m2/playback-state", method: "GET") == 2)
        #expect(reopened.position == 42)
        #expect(saved.position() == 42)
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 2 }
        #expect(refreshed)
        #expect(recorder.objects.compactMap { $0 } == [
            client.cacheNamespace.uuidString,
            client.cacheNamespace.uuidString,
        ])
    }

    @Test("live entry retires minimized online solo normally, keeps scoped refresh and blocks competing owners")
    func liveEntryRetiresMinimizedSolo() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(handler: onlineHandler(log: log))
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = directHarness(downloads: downloads)
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .direct
        }
        #expect(loaded)
        let soloModel = session.model
        let service = try #require(harness.services.last)
        await soloModel.engine.handle(.timeMoved(42))
        let gate = MiniPlayerSuspension()
        service.saveSuspension = gate
        session.minimize()
        #expect(session.presentation == .minimized)
        #expect(session.ownership == .solo)
        #expect(activeOwnerCount(session) == 1)

        let token = PlayerSession.LivePartyToken()
        #expect(session.beginPartyLive(partyId: "p1", client: client, token: token))
        #expect(session.ownership == .partyLive(partyId: "p1"))
        #expect(session.isPartyLiveActive)
        #expect(session.livePartyId == "p1")
        #expect(session.presentation == .hidden)
        #expect(!session.isActive)
        #expect(!session.isMinimized)
        #expect(!session.isFullPlayerPresented)
        #expect(session.request == nil)
        #expect(soloModel.engine.isTornDown)
        #expect(session.model !== soloModel)
        #expect(activeOwnerCount(session) == 1)
        await gate.waitUntilSuspended()
        #expect(recorder.count == 0)

        // Duplicate entry is idempotent and cannot issue another close or refresh.
        #expect(session.beginPartyLive(partyId: "p1", client: client, token: token))
        #expect(session.ownership == .partyLive(partyId: "p1"))
        #expect(activeOwnerCount(session) == 1)
        #expect(recorder.count == 0)

        // Competing solo play, expansion and solo close cannot disturb live ownership.
        session.play(itemId: "m2", client: client)
        session.expand()
        session.close()
        #expect(session.ownership == .partyLive(partyId: "p1"))
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(session.model !== soloModel)
        #expect(session.model.item == nil)
        let issuedM2Request = log.requests.contains {
            $0.url?.path.hasPrefix("/api/v1/items/m2") == true
        }
        #expect(!issuedM2Request)

        gate.release()
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshed)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
        #expect(HomeFeedRefreshScope.matches(scope, client: client))
        let saved = try #require(service.savedStates.last)
        #expect(saved.itemId == "m1")
        #expect(abs(saved.position - 42) < 0.001)
        #expect(log.count(path: "/api/v1/parties/p1/leave") == 0)

        // Leaving live releases ownership without recreating or resuming solo.
        session.endPartyLive(partyId: "p1", client: client, token: token)
        #expect(session.ownership == .none)
        #expect(!session.isPartyLiveActive)
        #expect(session.livePartyId == nil)
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(session.model.item == nil)
        #expect(activeOwnerCount(session) == 0)
        #expect(recorder.count == 1)
        session.endPartyLive(partyId: "p1", client: client, token: token)
        #expect(session.ownership == .none)
        #expect(recorder.count == 1)
    }

    @Test("live entry preserves HLS reader cleanup and waits for all solo cleanup before refresh")
    func liveEntryPreservesHLSReaderCleanup() async throws {
        let log = MiniPlayerRequestLog()
        let network = MiniPlayerTestSupport.makeStubSession(
            handler: onlineHandler(
                log: log,
                technicalJSON: MiniPlayerTestSupport.onlineHLSTechnicalJSON
            )
        )
        defer {
            MiniPlayerTestSupport.clearStubHandler()
            network.invalidateAndCancel()
        }
        let client = try onlineClient(session: network)
        let (downloads, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = MiniPlayerSessionHarness(downloads: downloads) { service, _ in
            service.hlsSession = HlsSession(
                sessionId: "hls-live-entry",
                masterPlaylistUrl: "/api/v1/hls/hls-live-entry/master.m3u8",
                activeTiers: [],
                durationSeconds: 600,
                startSeconds: 0
            )
        }
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m1", client: client)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m1" && session.model.engine.sourceKind == .hls
        }
        #expect(loaded)
        let model = session.model
        let service = try #require(harness.services.last)
        await model.engine.handle(.timeMoved(30))
        let saveGate = MiniPlayerSuspension()
        let endGate = MiniPlayerSuspension()
        service.saveSuspension = saveGate
        service.endSuspension = endGate
        session.minimize()

        let token = PlayerSession.LivePartyToken()
        #expect(session.beginPartyLive(partyId: "p1", client: client, token: token))
        #expect(session.presentation == .hidden)
        #expect(session.ownership == .partyLive(partyId: "p1"))
        #expect(model.engine.isTornDown)
        #expect(session.request == nil)
        await saveGate.waitUntilSuspended()
        await endGate.waitUntilSuspended()
        #expect(recorder.count == 0)

        saveGate.release()
        #expect(recorder.count == 0)
        endGate.release()
        let refreshed = await MiniPlayerTestSupport.waitUntil { recorder.count == 1 }
        #expect(refreshed)
        let scope = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scope == client.cacheNamespace.uuidString)
        #expect(service.startCalls.count == 1)
        #expect(service.endCalls.count == 1)
        #expect(service.endCalls.first?.sessionId == "hls-live-entry")
        #expect(
            service.endCalls.first?.clientSessionId
                == service.startCalls.first?.clientSessionId
        )

        session.endPartyLive(partyId: "p1", client: client, token: token)
        #expect(session.ownership == .none)
        #expect(session.presentation == .hidden)
        #expect(recorder.count == 1)
        #expect(service.endCalls.count == 1)
    }

    @Test("live entry retires an offline solo copy with no network refresh and no resume on leave")
    func liveEntryRetiresOfflineSoloCleanly() async throws {
        let payload = try MiniPlayerTestSupport.silenceData()
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "m-offline", downloadID: "d1", title: "Local Film", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let session = PlayerSession(downloads: store)
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m-offline", client: network.client, downloadID: "d1")
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m-offline"
                && session.model.isOfflinePlayback
                && session.model.engine.sourceKind == .offline
        }
        #expect(loaded)
        let model = session.model
        let token = PlayerSession.LivePartyToken()
        session.minimize()
        #expect(session.presentation == .minimized)
        #expect(session.beginPartyLive(partyId: "p1", client: network.client, token: token))
        #expect(session.ownership == .partyLive(partyId: "p1"))
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(model.engine.isTornDown)
        #expect(session.model !== model)
        #expect(recorder.count == 0)
        #expect(!session.pip.isActive)

        session.endPartyLive(partyId: "p1", client: network.client, token: token)
        #expect(session.ownership == .none)
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(session.model.item == nil)
        #expect(recorder.count == 0)
    }

    @Test("stale delayed solo loads, duplicate live entries and viewer changes stay fenced")
    func liveEntryFencesStaleWorkAndViewerChanges() async throws {
        let gate = ShellPlaybackProbeGate()
        let payload = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies(
            [
                (itemId: "m-slow", downloadID: "d1", title: "Slow Copy", payload: payload),
            ],
            playbackProbe: { _ in
                await gate.wait()
                gate.markFinished()
                return true
            }
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let harness = MiniPlayerSessionHarness(downloads: store) { _, _ in }
        let session = harness.session
        let recorder = MiniPlayerHomeRefreshRecorder()
        let observer = observeHomeRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        session.play(itemId: "m-slow", client: network.client)
        let entered = await MiniPlayerTestSupport.waitUntil { gate.enteredCount == 1 }
        #expect(entered)
        let delayedModel = session.model
        #expect(session.ownership == .solo)
        #expect(session.presentation == .full)

        let token = PlayerSession.LivePartyToken()
        #expect(session.beginPartyLive(partyId: "p1", client: network.client, token: token))
        #expect(session.ownership == .partyLive(partyId: "p1"))
        #expect(session.request == nil)
        #expect(delayedModel.engine.isTornDown)
        let liveModel = session.model
        #expect(liveModel !== delayedModel)
        #expect(recorder.count == 0)

        gate.open()
        let finished = await MiniPlayerTestSupport.waitUntil { gate.hasFinished }
        #expect(finished)
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.ownership == .partyLive(partyId: "p1"))
        #expect(session.model === liveModel)
        #expect(liveModel.item == nil)
        #expect(!liveModel.isOfflinePlayback)
        #expect(harness.players.allSatisfy { $0.installed.isEmpty })
        #expect(activeOwnerCount(session) == 1)
        #expect(recorder.count == 0)

        // Same-token duplicate is idempotent; a newer live entry supersedes the lease.
        #expect(session.beginPartyLive(partyId: "p1", client: network.client, token: token))
        let replacementToken = PlayerSession.LivePartyToken()
        #expect(
            session.beginPartyLive(
                partyId: "p2",
                client: network.client,
                token: replacementToken
            )
        )
        #expect(session.ownership == .partyLive(partyId: "p2"))
        #expect(session.livePartyId == "p2")
        #expect(activeOwnerCount(session) == 1)
        session.endPartyLive(partyId: "p1", client: network.client, token: token)
        #expect(session.livePartyId == "p2")

        // Another viewer cannot claim or release a session owned by the current viewer.
        let clientB = MarinerClient(
            baseURL: network.client.baseURL,
            token: "viewer-b",
            session: network.session
        )
        #expect(
            !session.beginPartyLive(
                partyId: "p1",
                client: clientB,
                token: PlayerSession.LivePartyToken()
            )
        )
        #expect(session.livePartyId == "p2")
        session.endPartyLive(
            partyId: "p2",
            client: clientB,
            token: replacementToken
        )
        #expect(session.livePartyId == "p2")
        session.endPartyLive(
            partyId: "p2",
            client: network.client,
            token: replacementToken
        )
        #expect(session.ownership == .none)
        #expect(session.presentation == .hidden)
        #expect(recorder.count == 0)

        // Expiry/sign-out clears live ownership and fences its delayed releases.
        let expiryToken = PlayerSession.LivePartyToken()
        #expect(
            session.beginPartyLive(
                partyId: "p3",
                client: network.client,
                token: expiryToken
            )
        )
        session.tearDown()
        #expect(session.ownership == .none)
        #expect(!session.isPartyLiveActive)
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(activeOwnerCount(session) == 0)
        session.endPartyLive(partyId: "p3", client: network.client, token: expiryToken)
        #expect(session.ownership == .none)

        // A new viewer's session owns only its own lease; old-viewer releases are ignored.
        let sessionB = PlayerSession(downloads: store)
        defer { sessionB.tearDown() }
        let viewerBToken = PlayerSession.LivePartyToken()
        #expect(
            sessionB.beginPartyLive(
                partyId: "p1",
                client: clientB,
                token: viewerBToken
            )
        )
        #expect(sessionB.ownership == .partyLive(partyId: "p1"))
        #expect(activeOwnerCount(sessionB) == 1)
        sessionB.endPartyLive(partyId: "p1", client: network.client, token: viewerBToken)
        #expect(sessionB.livePartyId == "p1")
        sessionB.endPartyLive(partyId: "p1", client: clientB, token: viewerBToken)
        #expect(sessionB.ownership == .none)
        #expect(sessionB.presentation == .hidden)
    }

    @Test("live replacement stops the prior owner before taking over and stale release is fenced")
    func liveReplacementStopsPriorOwner() async throws {
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let session = PlayerSession(
            downloads: store,
            currentViewer: network.client.cacheNamespace
        )
        let first = LivePlaybackOwnerSpy()
        let second = LivePlaybackOwnerSpy()
        let firstToken = PlayerSession.LivePartyToken()
        let secondToken = PlayerSession.LivePartyToken()

        let firstClaim = session.beginPartyLive(
            partyId: "p1",
            client: network.client,
            token: firstToken,
            stopLocal: { first.stop() },
            leaveAsync: { first.leave() }
        )
        #expect(firstClaim)
        #expect(session.livePartyId == "p1")
        #expect(activeOwnerCount(session) == 1)
        #expect(first.stopCount == 0)
        #expect(first.leaveCount == 0)

        // A second live token in the same room stops the prior owner
        // synchronously and suppresses a stale leave for that room.
        let secondClaim = session.beginPartyLive(
            partyId: "p1",
            client: network.client,
            token: secondToken,
            stopLocal: { second.stop() },
            leaveAsync: { second.leave() }
        )
        #expect(secondClaim)
        #expect(first.stopCount == 1)
        #expect(first.leaveCount == 0)
        #expect(second.stopCount == 0)
        #expect(second.leaveCount == 0)
        #expect(session.livePartyId == "p1")
        #expect(session.livePartyLease?.token == secondToken.id)
        #expect(activeOwnerCount(session) == 1)

        // The replaced view's delayed release cannot stop, clear or leave for
        // the successor.
        #expect(!session.endPartyLive(partyId: "p1", client: network.client, token: firstToken))
        #expect(first.stopCount == 1)
        #expect(first.leaveCount == 0)
        #expect(second.stopCount == 0)
        #expect(second.leaveCount == 0)
        #expect(session.livePartyLease?.token == secondToken.id)
        #expect(session.livePartyId == "p1")

        #expect(session.endPartyLive(partyId: "p1", client: network.client, token: secondToken))
        #expect(second.stopCount == 1)
        #expect(second.leaveCount == 1)
        #expect(session.ownership == .none)
        #expect(!session.endPartyLive(partyId: "p1", client: network.client, token: secondToken))
        #expect(second.stopCount == 1)
        #expect(second.leaveCount == 1)

        // Switching live rooms stops the old owner locally and schedules one
        // asynchronous leave for the old room; a late release never duplicates it.
        let third = LivePlaybackOwnerSpy()
        let fourth = LivePlaybackOwnerSpy()
        let thirdToken = PlayerSession.LivePartyToken()
        let fourthToken = PlayerSession.LivePartyToken()
        let thirdClaim = session.beginPartyLive(
            partyId: "p1",
            client: network.client,
            token: thirdToken,
            stopLocal: { third.stop() },
            leaveAsync: { third.leave() }
        )
        #expect(thirdClaim)
        let fourthClaim = session.beginPartyLive(
            partyId: "p2",
            client: network.client,
            token: fourthToken,
            stopLocal: { fourth.stop() },
            leaveAsync: { fourth.leave() }
        )
        #expect(fourthClaim)
        #expect(third.stopCount == 1)
        #expect(third.leaveCount == 1)
        #expect(fourth.stopCount == 0)
        #expect(fourth.leaveCount == 0)
        #expect(session.livePartyId == "p2")
        #expect(!session.endPartyLive(partyId: "p1", client: network.client, token: thirdToken))
        #expect(third.stopCount == 1)
        #expect(third.leaveCount == 1)
        #expect(fourth.stopCount == 0)
        #expect(session.livePartyId == "p2")
        #expect(session.endPartyLive(partyId: "p2", client: network.client, token: fourthToken))
        #expect(fourth.stopCount == 1)
        #expect(fourth.leaveCount == 1)
    }

    @Test("live claims enforce the current viewer and stale views never leave or stop a successor")
    func liveClaimsEnforceCurrentViewer() async throws {
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let clientA = network.client
        let clientB = MarinerClient(
            baseURL: clientA.baseURL,
            token: "viewer-b",
            session: network.session
        )
        let session = PlayerSession(
            downloads: store,
            currentViewer: clientA.cacheNamespace
        )
        let rejected = LivePlaybackOwnerSpy()
        let rejectedToken = PlayerSession.LivePartyToken()
        let rejectedByViewer = session.beginPartyLive(
            partyId: "p1",
            client: clientB,
            token: rejectedToken,
            stopLocal: { rejected.stop() },
            leaveAsync: { rejected.leave() }
        )
        #expect(!rejectedByViewer)
        #expect(rejected.stopCount == 0)
        #expect(rejected.leaveCount == 0)
        #expect(session.ownership == .none)
        #expect(session.livePartyId == nil)
        #expect(
            !session.endPartyLive(
                partyId: "p1",
                client: clientB,
                token: rejectedToken
            )
        )
        #expect(rejected.leaveCount == 0)

        let current = LivePlaybackOwnerSpy()
        let token = PlayerSession.LivePartyToken()
        let currentClaim = session.beginPartyLive(
            partyId: "p1",
            client: clientA,
            token: token,
            stopLocal: { current.stop() },
            leaveAsync: { current.leave() }
        )
        #expect(currentClaim)
        #expect(session.livePartyId == "p1")

        // A stale viewer cannot claim, stop or release the current owner.
        let staleToken = PlayerSession.LivePartyToken()
        let staleClaim = session.beginPartyLive(
            partyId: "p1",
            client: clientB,
            token: staleToken,
            stopLocal: { rejected.stop() },
            leaveAsync: { rejected.leave() }
        )
        #expect(!staleClaim)
        #expect(current.stopCount == 0)
        #expect(current.leaveCount == 0)
        #expect(rejected.stopCount == 0)
        #expect(rejected.leaveCount == 0)
        #expect(session.livePartyId == "p1")
        #expect(session.livePartyLease?.token == token.id)
        #expect(!session.endPartyLive(partyId: "p1", client: clientB, token: staleToken))
        #expect(current.stopCount == 0)
        #expect(current.leaveCount == 0)
        #expect(rejected.leaveCount == 0)
        #expect(session.livePartyId == "p1")
        #expect(session.livePartyLease?.token == token.id)
        #expect(session.endPartyLive(partyId: "p1", client: clientA, token: token))
        #expect(current.stopCount == 1)
        #expect(current.leaveCount == 1)

        // Session expiry/sign-out stops the current live owner synchronously;
        // the later view release is stale and cannot leave twice.
        let expiring = LivePlaybackOwnerSpy()
        let expiringToken = PlayerSession.LivePartyToken()
        let expiringClaim = session.beginPartyLive(
            partyId: "p1",
            client: clientA,
            token: expiringToken,
            stopLocal: { expiring.stop() },
            leaveAsync: { expiring.leave() }
        )
        #expect(expiringClaim)
        session.tearDown()
        #expect(expiring.stopCount == 1)
        #expect(expiring.leaveCount == 1)
        #expect(session.ownership == .none)
        #expect(session.livePartyLease == nil)
        #expect(!session.endPartyLive(partyId: "p1", client: clientA, token: expiringToken))
        #expect(expiring.stopCount == 1)
        #expect(expiring.leaveCount == 1)
    }

    @Test("immediate solo after live dismissal has no prior audio owner")
    func immediateSoloAfterLiveDismissal() async throws {
        let payload = try MiniPlayerTestSupport.silenceData()
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "m-offline", downloadID: "d1", title: "Local Film", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let session = PlayerSession(
            downloads: store,
            currentViewer: network.client.cacheNamespace
        )
        let liveModel = PartyLivePlayerModel(
            partyId: "p1",
            client: network.client,
            enginePlayer: MiniPlayerFakePlayer(),
            serviceOverride: MiniPlayerFakeService(),
            systemIntegration: nil
        )
        await liveModel.engine.prepareForLoad(itemId: "m1")
        #expect(!liveModel.engine.isTornDown)
        let leave = LiveOwnerLeaveCounter()
        let token = PlayerSession.LivePartyToken()
        let claimed = session.beginPartyLive(
            partyId: "p1",
            client: network.client,
            token: token,
            stopLocal: { liveModel.tearDown() },
            leaveAsync: { leave.increment() }
        )
        #expect(claimed)
        let released = session.endPartyLive(
            partyId: "p1",
            client: network.client,
            token: token
        )
        #expect(released)
        // The prior live owner is torn down synchronously before the lease
        // clears, and its network leave is scheduled asynchronously once.
        #expect(liveModel.engine.isTornDown)
        #expect(leave.value == 1)
        #expect(session.ownership == .none)
        #expect(session.livePartyLease == nil)
        #expect(activeOwnerCount(session) == 0)

        session.play(itemId: "m-offline", client: network.client, downloadID: "d1")
        #expect(session.ownership == .solo)
        #expect(session.presentation == .full)
        #expect(activeOwnerCount(session) == 1)
        #expect(liveModel.engine.isTornDown)
        #expect(leave.value == 1)
        #expect(!session.endPartyLive(partyId: "p1", client: network.client, token: token))
        #expect(session.ownership == .solo)
        #expect(session.presentation == .full)
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m-offline"
                && session.model.isOfflinePlayback
                && session.model.engine.sourceKind == .offline
        }
        #expect(loaded)
        #expect(!session.model.engine.isTornDown)
        #expect(liveModel.engine.isTornDown)
        session.tearDown()
    }

    @Test("cancelled or replaced live tasks cannot reclaim or stop a newer token")
    func staleLiveTasksCannotReplaceNewerToken() async throws {
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([])
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let session = PlayerSession(
            downloads: store,
            currentViewer: network.client.cacheNamespace
        )
        let first = LivePlaybackOwnerSpy()
        let second = LivePlaybackOwnerSpy()
        let stale = LivePlaybackOwnerSpy()
        let firstToken = PlayerSession.LivePartyToken()
        let secondToken = PlayerSession.LivePartyToken()
        let firstClaim = session.beginPartyLive(
            partyId: "p1",
            client: network.client,
            token: firstToken,
            stopLocal: { first.stop() },
            leaveAsync: { first.leave() }
        )
        #expect(firstClaim)
        let secondClaim = session.beginPartyLive(
            partyId: "p1",
            client: network.client,
            token: secondToken,
            stopLocal: { second.stop() },
            leaveAsync: { second.leave() }
        )
        #expect(secondClaim)
        #expect(first.stopCount == 1)
        #expect(first.leaveCount == 0)
        #expect(session.livePartyLease?.token == secondToken.id)

        // A delayed task carrying the replaced token cannot reclaim the shell
        // or stop the newer owner.
        let replayOldToken = session.beginPartyLive(
            partyId: "p1",
            client: network.client,
            token: firstToken,
            stopLocal: { stale.stop() },
            leaveAsync: { stale.leave() }
        )
        #expect(!replayOldToken)
        #expect(stale.stopCount == 0)
        #expect(stale.leaveCount == 0)
        #expect(second.stopCount == 0)
        #expect(second.leaveCount == 0)
        #expect(session.livePartyLease?.token == secondToken.id)
        #expect(session.livePartyId == "p1")
        #expect(activeOwnerCount(session) == 1)

        // A cancelled lifecycle task must not mutate ownership at all.
        let cancelledToken = PlayerSession.LivePartyToken()
        let cancelledClaim = await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return session.beginPartyLive(
                partyId: "p1",
                client: network.client,
                token: cancelledToken,
                stopLocal: { stale.stop() },
                leaveAsync: { stale.leave() }
            )
        }.value
        #expect(!cancelledClaim)
        #expect(stale.stopCount == 0)
        #expect(stale.leaveCount == 0)
        #expect(second.stopCount == 0)
        #expect(second.leaveCount == 0)
        #expect(session.livePartyLease?.token == secondToken.id)
        #expect(session.livePartyId == "p1")
        #expect(activeOwnerCount(session) == 1)

        #expect(session.endPartyLive(partyId: "p1", client: network.client, token: secondToken))
        #expect(second.stopCount == 1)
        #expect(second.leaveCount == 1)
        #expect(session.ownership == .none)
        #expect(firstToken.isRetired)
        #expect(secondToken.isRetired)
        #expect(!cancelledToken.isRetired)

        // A fresh live presentation joins the same room again with a new
        // lifecycle token while the retired token stays fenced.
        let fresh = LivePlaybackOwnerSpy()
        let freshToken = PlayerSession.LivePartyToken()
        let freshClaim = session.beginPartyLive(
            partyId: "p1",
            client: network.client,
            token: freshToken,
            stopLocal: { fresh.stop() },
            leaveAsync: { fresh.leave() }
        )
        #expect(freshClaim)
        #expect(session.livePartyId == "p1")
        #expect(session.livePartyLease?.token == freshToken.id)
        #expect(activeOwnerCount(session) == 1)
        let replayRetired = session.beginPartyLive(
            partyId: "p1",
            client: network.client,
            token: secondToken,
            stopLocal: { stale.stop() },
            leaveAsync: { stale.leave() }
        )
        #expect(!replayRetired)
        #expect(fresh.stopCount == 0)
        #expect(fresh.leaveCount == 0)
        #expect(stale.stopCount == 0)
        #expect(stale.leaveCount == 0)
        #expect(session.livePartyLease?.token == freshToken.id)
        #expect(session.endPartyLive(partyId: "p1", client: network.client, token: freshToken))
        #expect(fresh.stopCount == 1)
        #expect(fresh.leaveCount == 1)
        #expect(freshToken.isRetired)
        #expect(session.ownership == .none)
    }

    @Test("stale solo client namespaces are rejected before touching a bound session")
    func staleSoloClientNamespaceRejected() async throws {
        let payload = try MiniPlayerTestSupport.silenceData()
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "m-active", downloadID: "d1", title: "Active Film", payload: payload),
            (itemId: "m-stale", downloadID: "d2", title: "Stale Film", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let network = offlineClient()
        defer { network.session.invalidateAndCancel() }
        let clientA = network.client
        let clientB = MarinerClient(
            baseURL: clientA.baseURL,
            token: "viewer-b",
            session: network.session
        )
        let session = PlayerSession(
            downloads: store,
            currentViewer: clientA.cacheNamespace
        )
        let initialModel = session.model
        session.play(itemId: "m-stale", client: clientB, downloadID: "d2")
        #expect(session.ownership == .none)
        #expect(session.presentation == .hidden)
        #expect(session.request == nil)
        #expect(session.model === initialModel)
        #expect(!initialModel.engine.isTornDown)
        #expect(activeOwnerCount(session) == 0)

        session.play(itemId: "m-active", client: clientA, downloadID: "d1")
        let loaded = await MiniPlayerTestSupport.waitUntil {
            session.model.item?.id == "m-active"
                && session.model.isOfflinePlayback
                && session.model.engine.sourceKind == .offline
        }
        #expect(loaded)
        let activeModel = session.model
        let activeRequest = session.request
        #expect(activeRequest == PlayerSession.Request(itemId: "m-active", downloadID: "d1"))

        // A stale solo request leaves the active current-viewer session
        // completely untouched: no replacement, teardown or request change.
        session.play(itemId: "m-stale", client: clientB, downloadID: "d2")
        #expect(session.ownership == .solo)
        #expect(session.presentation == .full)
        #expect(session.request == activeRequest)
        #expect(session.model === activeModel)
        #expect(!activeModel.engine.isTornDown)
        #expect(activeModel.item?.id == "m-active")
        #expect(activeModel.engine.sourceKind == .offline)
        #expect(activeOwnerCount(session) == 1)
        session.close()
        #expect(session.ownership == .none)
    }
}

@MainActor
private final class LivePlaybackOwnerSpy {
    private(set) var stopCount = 0
    private(set) var leaveCount = 0

    func stop() {
        stopCount += 1
    }

    func leave() {
        leaveCount += 1
    }
}

@MainActor
private final class LiveOwnerLeaveCounter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

private extension PlayerSession {
    @MainActor
    @discardableResult
    func beginPartyLive(
        partyId: String,
        client: MarinerClient,
        token: LivePartyToken
    ) -> Bool {
        beginPartyLive(
            partyId: partyId,
            client: client,
            token: token,
            stopLocal: {},
            leaveAsync: {}
        )
    }
}

private final class ShellPlaybackProbeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var entered = 0
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        let shouldReturn: Bool = lock.withLock {
            entered += 1
            return opened
        }
        guard !shouldReturn else { return }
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

    func markFinished() {
        lock.withLock { finished = true }
    }

    var enteredCount: Int {
        lock.withLock { entered }
    }

    var hasFinished: Bool {
        lock.withLock { finished }
    }
}

@MainActor
private final class MiniPlayerSessionHarness {
    private final class Storage {
        var players: [MiniPlayerFakePlayer] = []
        var services: [MiniPlayerFakeService] = []
    }

    private let storage: Storage
    let session: PlayerSession
    var players: [MiniPlayerFakePlayer] { storage.players }
    var services: [MiniPlayerFakeService] { storage.services }

    init(
        downloads: DownloadsStore,
        configure: ((MiniPlayerFakeService, Int) -> Void)? = nil
    ) {
        let storage = Storage()
        self.storage = storage
        self.session = PlayerSession(downloads: downloads, makeModel: {
            let player = MiniPlayerFakePlayer()
            let service = MiniPlayerFakeService()
            configure?(service, storage.services.count)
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
