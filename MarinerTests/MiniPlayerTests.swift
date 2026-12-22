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
