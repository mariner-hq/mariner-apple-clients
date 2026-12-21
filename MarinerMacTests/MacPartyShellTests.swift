import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

@MainActor
private func macPartyLiveShellRoot(
    session: SessionStore.Session,
    sessionStore: SessionStore,
    route: MacPartyRoute
) -> some View {
    let theme = ThemeStore()
    let language = LanguageStore(deviceLanguage: "en")
    return MacLibraryShell(session: session, partyRoute: route)
        .environment(sessionStore)
        .environment(theme)
        .environment(language)
        .environment(\.locale, Locale(identifier: "en"))
        .marinerThemeContext(.marinerDark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
}

@Suite("Mac party shell presentation scope", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacPartyShellTests {
    @Test("live overlay hides the sidebar and disappears when the session retires")
    func liveOverlayHidesShellAndRetires() async throws {
        let log = MacPartyRequestLog()
        let homeJSON = try macPartyJSONString([
            "libraries": [],
            "featured": [],
            "continue_watching": [],
            "up_next": [],
            "favorites": [],
            "recently_added": [],
        ])
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/home":
                return .init(json: homeJSON)
            case "/api/v1/parties/p1":
                return .init(
                    status: 422,
                    json: #"{"code":"invalid","message":"Room unavailable"}"#
                )
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        route.openLobby("p1")
        route.presentLive("p1")
        let host = MacPartyHost(
            root: macPartyLiveShellRoot(
                session: session,
                sessionStore: sessionStore,
                route: route
            ),
            size: CGSize(width: 1280, height: 820)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("live overlay failure presented over hidden shell") {
            log.count(path: "/api/v1/parties/p1") == 1
                && host.accessibilitySnapshot().contains(strings.player.couldNotPlay)
        }
        try await host.settle()
        let overlaySnapshot = host.accessibilitySnapshot()
        #expect(overlaySnapshot.contains(strings.common.tryAgain))
        #expect(overlaySnapshot.contains(strings.common.close))
        #expect(!overlaySnapshot.contains(strings.tabs.home))
        #expect(!overlaySnapshot.contains(strings.welcome("Ada")))
        #expect(log.count(path: "/api/v1/parties") == 0)

        sessionStore.handleUnauthorized(for: session.client)
        #expect(sessionStore.currentSession == nil)
        try await macPartyWait("live overlay retires with expired session") {
            host.accessibilitySnapshot().contains(strings.tabs.home)
        }
        try await host.settle()
        let retiredSnapshot = host.accessibilitySnapshot()
        #expect(retiredSnapshot.contains(strings.tabs.home))
        #expect(!retiredSnapshot.contains(strings.player.couldNotPlay))
        #expect(log.count(path: "/api/v1/parties/p1") == 1)
    }
}
