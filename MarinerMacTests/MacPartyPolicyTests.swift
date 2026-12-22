import Foundation
import MarinerKit
import Testing
@testable import MarinerMac

@MainActor
private func macPartyOwnedCount(
    solo: MacPlayerRoute,
    party: MacPartyRoute
) -> Int {
    (solo.presentation == nil ? 0 : 1) + (party.livePartyId == nil ? 0 : 1)
}

@Suite("Mac party route and lobby presentation")
@MainActor
struct MacPartyPolicyTests {
    @Test("route opens a lobby, presents live only for that lobby and closes back")
    func routeTransitions() {
        let route = MacPartyRoute()
        #expect(route.lobbyPartyId == nil)
        #expect(route.livePartyId == nil)

        route.openLobby("  ")
        #expect(route.lobbyPartyId == nil)

        route.openLobby(" p1 ")
        #expect(route.lobbyPartyId == "p1")
        #expect(!route.isPresentingLive)

        route.presentLive("p2")
        #expect(route.livePartyId == nil)

        route.presentLive("p1")
        #expect(route.livePartyId == "p1")
        #expect(route.isPresentingLive)

        route.closeLive()
        #expect(route.livePartyId == nil)
        #expect(route.lobbyPartyId == "p1")

        route.openLobby("p2")
        #expect(route.lobbyPartyId == "p2")
        #expect(route.livePartyId == nil)

        route.closeLobby()
        #expect(route.lobbyPartyId == nil)

        route.openLobby("p1")
        route.closeLobby(id: "p2")
        #expect(route.lobbyPartyId == "p1")
        route.closeLobby(id: "p1")
        #expect(route.lobbyPartyId == nil)
        route.openLobby("p1")
        route.presentLive("p1")
        route.openLobby("p2")
        #expect(route.livePartyId == nil)
        #expect(route.lobbyPartyId == "p2")

        route.presentLive("p2")
        route.reset()
        #expect(route.lobbyPartyId == nil)
        #expect(route.livePartyId == nil)
    }

    @Test("live presentation requires the current session and blocks solo playback")
    func presentationPolicy() {
        let route = MacPartyRoute()
        route.openLobby("p1")
        route.presentLive("p1")

        #expect(MacPartyPresentationPolicy.livePartyId(route: route, isCurrentSession: true) == "p1")
        #expect(MacPartyPresentationPolicy.livePartyId(route: route, isCurrentSession: false) == nil)
        #expect(MacPartyPresentationPolicy.blocksSoloPlayback(route: route))

        route.closeLive()
        #expect(MacPartyPresentationPolicy.livePartyId(route: route, isCurrentSession: true) == nil)
        #expect(!MacPartyPresentationPolicy.blocksSoloPlayback(route: route))
    }

    @Test("lobby presentation prefers ended over stale detail and keeps failures retryable")
    func lobbyPresentation() {
        #expect(
            MacPartyLobbyPresentation(endedReason: nil, hasDetail: false, errorMessage: nil)
                == .loading
        )
        #expect(
            MacPartyLobbyPresentation(
                endedReason: nil,
                hasDetail: false,
                errorMessage: "Offline"
            ) == .failed("Offline")
        )
        #expect(
            MacPartyLobbyPresentation(
                endedReason: nil,
                hasDetail: true,
                errorMessage: "Refresh failed"
            ) == .lobby
        )
        #expect(
            MacPartyLobbyPresentation(
                endedReason: "room_removed",
                hasDetail: true,
                errorMessage: nil
            ) == .ended
        )
        #expect(
            MacPartyLobbyPresentation(
                endedReason: "room_removed",
                hasDetail: false,
                errorMessage: "Not found"
            ) == .ended
        )
        #expect(MacPartyLobbyPresentation.loading.isStandaloneState)
        #expect(MacPartyLobbyPresentation.ended.isStandaloneState)
        #expect(MacPartyLobbyPresentation.failed("x").isStandaloneState)
        #expect(!MacPartyLobbyPresentation.lobby.isStandaloneState)
    }

    @Test("library shell wires the live-entry handoff onto its party route")
    func libraryShellWiresLiveHandoff() async throws {
        let stub = MacPartyStubSession { _ in
            .init(status: 500, json: #"{"code":"server_error","message":"unused"}"#)
        }
        defer { await stub.invalidate() }
        let (_, active) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        var handoffs = 0
        _ = MacLibraryShell(
            session: active,
            partyRoute: route,
            onWillPresentLive: { handoffs += 1 }
        )
        route.openLobby("p1")
        #expect(handoffs == 0)
        route.presentLive("p1")
        #expect(handoffs == 1)
        #expect(route.livePartyId == "p1")
        route.closeLive()
        #expect(handoffs == 1)
    }

    @Test("closing solo releases only solo ownership and blocks later expand")
    func soloCloseReleasesOwnership() throws {
        let item = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            favorited: false
        )
        let route = MacPlayerRoute()
        route.play(item)
        route.minimize()
        #expect(route.isMinimized)
        route.dismiss()
        #expect(route.presentation == nil)
        #expect(!route.isMinimized)
        route.expand()
        #expect(route.presentation == nil)
        route.dismiss()
        #expect(route.presentation == nil)
    }

    @Test("live entry retires minimized solo synchronously, skips lobby alone and never auto-resumes")
    func liveEntryRetiresMinimizedSolo() async throws {
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        player.currentTimeSeconds = 42
        let service = MacPlayerFakeService()
        let model = MacPlayerModel(
            player: player,
            serviceOverride: service,
            systemIntegration: nil
        )
        let item = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            favorited: false
        )
        await model.loadOffline(item: item, localURL: URL(fileURLWithPath: "/dev/null"))
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeMoved(42))
        await model.engine.handle(.timeControl(.playing))
        #expect(player.hasItem)

        let soloRoute = MacPlayerRoute { request, controller, sessionID in
            MacPlayerSession(
                request: request,
                windowController: controller,
                sessionID: sessionID,
                model: model,
                pictureInPicture: MacPictureInPictureController(isSupported: false)
            )
        }
        let partyRoute = MacPartyRoute()
        var liveEntries = 0
        var liveIdDuringCallback: String? = "unset"
        var soloPresentedDuringCallback = false
        partyRoute.onWillPresentLive = { [weak partyRoute, weak soloRoute] in
            liveIdDuringCallback = partyRoute?.livePartyId
            soloPresentedDuringCallback = soloRoute?.presentation != nil
            liveEntries += 1
            soloRoute?.dismiss()
        }

        soloRoute.play(item)
        let session = try #require(soloRoute.presentation)
        soloRoute.minimize()
        #expect(soloRoute.isMinimized)
        #expect(session.mode == .minimized)
        #expect(!model.engine.isTornDown)
        #expect(macPartyOwnedCount(solo: soloRoute, party: partyRoute) == 1)

        // Opening or viewing a lobby alone must not end minimized solo playback.
        partyRoute.openLobby("p1")
        #expect(liveEntries == 0)
        #expect(partyRoute.lobbyPartyId == "p1")
        #expect(partyRoute.livePartyId == nil)
        #expect(soloRoute.isMinimized)
        #expect(soloRoute.presentation === session)
        #expect(!model.engine.isTornDown)
        #expect(macPartyOwnedCount(solo: soloRoute, party: partyRoute) == 1)

        // A real lobby-to-live transition hands off synchronously before live mounts.
        partyRoute.presentLive("p1")
        #expect(liveEntries == 1)
        #expect(liveIdDuringCallback == nil)
        #expect(soloPresentedDuringCallback)
        #expect(partyRoute.livePartyId == "p1")
        #expect(soloRoute.presentation == nil)
        #expect(!soloRoute.isMinimized)
        #expect(model.engine.isTornDown)
        #expect(!player.hasItem)
        #expect(macPartyOwnedCount(solo: soloRoute, party: partyRoute) == 1)

        // Duplicate live entry is idempotent and does not retire or notify twice.
        partyRoute.presentLive("p1")
        #expect(liveEntries == 1)
        #expect(partyRoute.livePartyId == "p1")
        #expect(macPartyOwnedCount(solo: soloRoute, party: partyRoute) == 1)

        // Leaving live keeps solo stopped and never resurrects hidden playback.
        partyRoute.closeLive()
        #expect(partyRoute.livePartyId == nil)
        #expect(soloRoute.presentation == nil)
        #expect(!soloRoute.isMinimized)
        #expect(model.engine.isTornDown)
        #expect(macPartyOwnedCount(solo: soloRoute, party: partyRoute) == 0)

        // Re-entering from the same lobby retires nothing extra and stays exclusive.
        partyRoute.presentLive("p1")
        #expect(liveEntries == 2)
        #expect(partyRoute.livePartyId == "p1")
        #expect(soloRoute.presentation == nil)
        #expect(macPartyOwnedCount(solo: soloRoute, party: partyRoute) == 1)

        partyRoute.openLobby("p2")
        #expect(partyRoute.lobbyPartyId == "p2")
        #expect(partyRoute.livePartyId == nil)
        #expect(soloRoute.presentation == nil)
        #expect(model.engine.isTornDown)
    }

    @Test("expiry, sign-out reset and stale delayed solo work cannot revive old ownership")
    func expiryAndStaleWorkFenceOwnership() async throws {
        let log = MacPartyRequestLog()
        let stub = MacPartyStubSession { request in
            log.append(request)
            return .init(status: 500, json: #"{"code":"server_error","message":"unexpected"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, active) = try macPartyMakeSession(stub: stub)

        let liveModel = MacPlayerModel(
            player: MacPlayerFakePlayer(),
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        let item = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            favorited: false
        )
        let soloRoute = MacPlayerRoute { request, controller, sessionID in
            MacPlayerSession(
                request: request,
                windowController: controller,
                sessionID: sessionID,
                model: liveModel,
                pictureInPicture: MacPictureInPictureController(isSupported: false)
            )
        }
        let partyRoute = MacPartyRoute()
        partyRoute.onWillPresentLive = { soloRoute.dismiss() }
        soloRoute.play(item, sessionID: active.id)
        soloRoute.minimize()
        partyRoute.openLobby("p1")
        partyRoute.presentLive("p1")
        #expect(partyRoute.livePartyId == "p1")
        #expect(soloRoute.presentation == nil)
        #expect(liveModel.engine.isTornDown)
        #expect(macPartyOwnedCount(solo: soloRoute, party: partyRoute) == 1)

        // Viewer change/expiry recreates the shell route and resets solo ownership.
        soloRoute.reset()
        partyRoute.reset()
        #expect(partyRoute.lobbyPartyId == nil)
        #expect(partyRoute.livePartyId == nil)
        #expect(soloRoute.presentation == nil)
        #expect(macPartyOwnedCount(solo: soloRoute, party: partyRoute) == 0)
        partyRoute.presentLive("p1")
        #expect(partyRoute.livePartyId == nil)
        #expect(macPartyOwnedCount(solo: soloRoute, party: partyRoute) == 0)

        // A route retired by live entry cannot start loading stale item data.
        let staleModel = MacPlayerModel(
            player: MacPlayerFakePlayer(),
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        let staleRoute = MacPlayerRoute { request, controller, sessionID in
            MacPlayerSession(
                request: request,
                windowController: controller,
                sessionID: sessionID,
                model: staleModel,
                pictureInPicture: MacPictureInPictureController(isSupported: false)
            )
        }
        let stalePartyRoute = MacPartyRoute()
        stalePartyRoute.onWillPresentLive = { staleRoute.dismiss() }
        staleRoute.play(item, sessionID: active.id)
        let staleSession = try #require(staleRoute.presentation)
        staleRoute.minimize()
        stalePartyRoute.openLobby("p1")
        stalePartyRoute.presentLive("p1")
        #expect(stalePartyRoute.livePartyId == "p1")
        #expect(staleRoute.presentation == nil)
        #expect(staleModel.engine.isTornDown)
        #expect(macPartyOwnedCount(solo: staleRoute, party: stalePartyRoute) == 1)

        await staleSession.start(
            session: active,
            downloads: nil,
            sessionStore: sessionStore
        )
        #expect(staleModel.item == nil)
        #expect(staleSession.request == .online(item))
        #expect(log.requests.isEmpty)
        #expect(staleModel.engine.isTornDown)

        // A new shell route/session starts clean with no hidden solo or live owner.
        stalePartyRoute.reset()
        #expect(macPartyOwnedCount(solo: staleRoute, party: stalePartyRoute) == 0)
        #expect(staleRoute.presentation == nil)
        #expect(stalePartyRoute.livePartyId == nil)
        #expect(stalePartyRoute.lobbyPartyId == nil)
    }
}
