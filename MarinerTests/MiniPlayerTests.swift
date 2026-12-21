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

    @Test("one model survives minimize and expand; close ends playback with one home refresh")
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
        #expect(counter.value == 1)
        #expect(!session.pip.isActive)

        session.close()
        session.tearDown()
        #expect(counter.value == 1)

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
        #expect(counter.value == 2)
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
        #expect(counter.value == 1)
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
}
