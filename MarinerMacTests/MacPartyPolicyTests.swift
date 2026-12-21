import Foundation
import MarinerKit
import Testing
@testable import MarinerMac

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
}
