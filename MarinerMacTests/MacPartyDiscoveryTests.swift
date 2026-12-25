import Foundation
@testable import MarinerKit
import Observation
import SwiftUI
import Testing
@testable import MarinerMac

@MainActor
private final class MacPartyDiscoveryRecorder {
    var opened: [String] = []
}

@MainActor
private func macPartyShellRoot(
    session: SessionStore.Session,
    sessionStore: SessionStore
) -> some View {
    let theme = ThemeStore()
    let language = LanguageStore(deviceLanguage: "en")
    return MacLibraryShell(session: session)
        .environment(sessionStore)
        .environment(theme)
        .environment(language)
        .environment(\.scenePhase, .active)
        .environment(\.locale, Locale(identifier: "en"))
        .marinerThemeContext(.marinerDark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
}

@MainActor
private func macPartyDetailRoot<Content: View>(
    _ content: Content,
    sessionStore: SessionStore,
    discovery: PartyDiscoveryStore,
    partyEnabled: Bool,
    openParty: MacPartyOpenAction?
) -> some View {
    content
        .environment(sessionStore)
        .environment(discovery)
        .environment(\.macPartyEnabled, partyEnabled)
        .environment(\.macOpenParty, openParty)
        .environment(\.scenePhase, .active)
        .environment(\.locale, Locale(identifier: "en"))
        .marinerThemeContext(.marinerDark)
}

@Suite("Mac party discovery and together entry points", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacPartyDiscoveryTests {
    private let hostSize = CGSize(width: 1280, height: 900)

    @Test("Home shares one account-scoped discovery and opens the lobby without polling away")
    func homeDiscoveryAndLobbyRoute() async throws {
        let log = MacPartyRequestLog()
        let homeJSON = try macPartyHomeJSON(
            continueWatching: [
                macPartyMovieObject(position: 60, duration: 600),
            ]
        )
        let summaryJSON = try macPartySummariesJSON([
            macPartySummaryObject(state: "live", seatCount: 1),
        ])
        let lobbyJSON = try macPartyDetailJSON(state: "lobby")
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/home":
                return .init(json: homeJSON)
            case "/api/v1/parties":
                return .init(json: summaryJSON)
            case "/api/v1/parties/p1":
                return .init(json: lobbyJSON)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let host = MacPartyHost(
            root: macPartyShellRoot(session: session, sessionStore: sessionStore),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("Home feed and discovery loaded") {
            log.count(path: "/api/v1/home") == 1
                && log.count(path: "/api/v1/parties") == 1
                && host.accessibilitySnapshot().contains(strings.home.openRoom)
        }
        try await host.settle()

        let discoveryRequests = log.requests(path: "/api/v1/parties")
        #expect(discoveryRequests.count == 1)
        #expect(discoveryRequests.first?.header("Authorization") == "Bearer party-token")
        #expect(discoveryRequests.first?.header("X-Mariner-Device") == "party-device")
        let homeSnapshot = host.accessibilitySnapshot()
        #expect(homeSnapshot.contains(strings.home.watchTogether.uppercased()))
        #expect(homeSnapshot.contains("Arrival"))
        #expect(homeSnapshot.contains("\(strings.home.openRoom), Arrival"))

        #expect(host.press(label: "\(strings.home.openRoom), Arrival"))
        try await macPartyWait("lobby loaded from Home card") {
            log.count(path: "/api/v1/parties/p1") == 1
                && host.accessibilitySnapshot().contains(strings.party.join)
        }
        try await host.settle()
        let lobbySnapshot = host.accessibilitySnapshot()
        #expect(lobbySnapshot.contains(strings.party.title))
        #expect(lobbySnapshot.contains(strings.party.join))
        #expect(!lobbySnapshot.contains(strings.welcome("Ada")))
        #expect(log.count(path: "/api/v1/parties") == 1)
        #expect(log.count(path: "/api/v1/home") == 1)
    }

    @Test("Home discovery stays idle when hidden, ineligible, or outside full navigation")
    func homeDiscoveryGating() async throws {
        let log = MacPartyRequestLog()
        let homeJSON = try macPartyHomeJSON(
            continueWatching: [macPartyMovieObject(position: 60, duration: 600)]
        )
        let summaryJSON = try macPartySummariesJSON([macPartySummaryObject()])
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/home":
                return .init(json: homeJSON)
            case "/api/v1/parties":
                return .init(json: summaryJSON)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }

        let (kidStore, kidSession) = try macPartyMakeSession(
            stub: stub,
            user: macPartyUser(id: "u-kid", username: "kid", displayName: "Kid", kind: "kid")
        )
        let kidHost = MacPartyHost(
            root: macPartyShellRoot(session: kidSession, sessionStore: kidStore),
            size: hostSize
        )
        defer { kidHost.tearDown() }
        try await macPartyWait("kid Home loaded") {
            log.count(path: "/api/v1/home") == 1
                && kidHost.accessibilitySnapshot().contains("Arrival")
        }
        try await kidHost.settle()
        #expect(log.count(path: "/api/v1/parties") == 0)
        #expect(!kidHost.accessibilitySnapshot().contains(AppStrings.forLocale(.en).party.title))

        kidHost.tearDown()

        let gatingLog = MacPartyRequestLog()
        let gatingStub = MacPartyStubSession { request in
            gatingLog.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/home":
                return .init(json: homeJSON)
            case "/api/v1/parties":
                return .init(json: summaryJSON)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await gatingStub.invalidate() }

        let (store, session) = try macPartyMakeSession(stub: gatingStub)
        let home = HomeStore()
        await home.load(client: session.client)

        let hiddenHost = MacPartyHost(
            root: MacHomeView(
                store: home,
                session: session,
                isVisible: false,
                fullNavigation: true,
                onOpen: { _ in }
            )
            .environment(store)
            .environment(PartyDiscoveryStore(client: session.client))
            .environment(\.macOpenParty, { _ in })
            .environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "en"))
            .marinerThemeContext(.marinerDark),
            size: CGSize(width: 1000, height: 800)
        )
        defer { hiddenHost.tearDown() }
        try await hiddenHost.settle()
        try await Task.sleep(for: .milliseconds(160))
        #expect(gatingLog.count(path: "/api/v1/parties") == 0)

        let noSpotlightHost = MacPartyHost(
            root: MacHomeView(
                store: home,
                session: session,
                isVisible: true,
                fullNavigation: true,
                onOpen: { _ in }
            )
            .environment(store)
            .environment(PartyDiscoveryStore(client: session.client))
            .environment(\.macOpenParty, { _ in })
            .environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.marinerLayout, MarinerThemeLayout(hero: .none))
            .marinerThemeContext(.marinerDark)
            .environment(\.marinerLayout, MarinerThemeLayout(hero: .none)),
            size: CGSize(width: 1000, height: 800)
        )
        defer { noSpotlightHost.tearDown() }
        try await noSpotlightHost.settle()
        try await Task.sleep(for: .milliseconds(160))
        #expect(gatingLog.count(path: "/api/v1/parties") == 0)

        let eligibleHost = MacPartyHost(
            root: MacHomeView(
                store: home,
                session: session,
                isVisible: true,
                fullNavigation: true,
                onOpen: { _ in }
            )
            .environment(store)
            .environment(PartyDiscoveryStore(client: session.client))
            .environment(\.macOpenParty, { _ in })
            .environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "en"))
            .marinerThemeContext(.marinerDark),
            size: CGSize(width: 1000, height: 800)
        )
        defer { eligibleHost.tearDown() }
        try await macPartyWait("eligible Home discovery refresh") {
            gatingLog.count(path: "/api/v1/parties") == 1
                && eligibleHost.accessibilitySnapshot().contains(AppStrings.forLocale(.en).home.openRoom)
        }
        try await eligibleHost.settle()
        #expect(eligibleHost.accessibilitySnapshot().contains(AppStrings.forLocale(.en).home.openRoom))
    }

    @Test("Home invitation starts a watch party and opens the shared lobby route")
    func homeInvitationStartsParty() async throws {
        let log = MacPartyRequestLog()
        let homeJSON = try macPartyHomeJSON(
            continueWatching: [macPartyMovieObject(position: 60, duration: 600)]
        )
        let createdJSON = try macPartyDetailJSON(
            id: "p-home",
            createdBy: macPartyMemberObject(userId: "u1", displayName: "Ada"),
            seats: [
                macPartySeatObject(userId: "u1", displayName: "Ada", ready: false, connected: true),
            ]
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/home" { return .init(json: homeJSON) }
            if method == "GET", path == "/api/v1/parties" {
                return .init(json: try macPartySummariesJSON([]))
            }
            if method == "POST", path == "/api/v1/parties" { return .init(json: createdJSON) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let home = HomeStore()
        await home.load(client: session.client)
        let discovery = PartyDiscoveryStore(client: session.client)
        let recorder = MacPartyDiscoveryRecorder()
        let host = MacPartyHost(
            root: MacHomeView(
                store: home,
                session: session,
                isVisible: true,
                fullNavigation: true,
                onOpen: { _ in }
            )
            .environment(sessionStore)
            .environment(home)
            .environment(discovery)
            .environment(\.macOpenParty, { id in recorder.opened.append(id) })
            .environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "en"))
            .marinerThemeContext(.marinerDark),
            size: CGSize(width: 1000, height: 900)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("Home invitation visible after discovery") {
            log.count(path: "/api/v1/parties") == 1
                && host.accessibilitySnapshot().contains(strings.home.roomInvitation)
                && host.accessibilitySnapshot().contains(strings.party.start)
        }
        try await host.settle()
        #expect(host.press(label: strings.party.start))
        try await macPartyWait("Home invitation created and opened party") {
            log.count(path: "/api/v1/parties", method: "POST") == 1
                && recorder.opened == ["p-home"]
                && discovery.summaries.contains { $0.id == "p-home" }
        }
        let createRequest = try #require(
            log.requests(path: "/api/v1/parties", method: "POST").first
        )
        #expect(createRequest.jsonObject?["item_id"] as? String == "m1")
        #expect(createRequest.header("Authorization") == "Bearer party-token")
    }

    @Test("discovery 401 routes session expiry through the current session only")
    func discoveryUnauthorized() async throws {
        let log = MacPartyRequestLog()
        let homeJSON = try macPartyHomeJSON()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/home" { return .init(json: homeJSON) }
            if path == "/api/v1/parties" {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let host = MacPartyHost(
            root: macPartyShellRoot(session: session, sessionStore: sessionStore),
            size: hostSize
        )
        defer { host.tearDown() }
        try await macPartyWait("discovery unauthorized routed") {
            log.count(path: "/api/v1/parties") == 1 && sessionStore.currentSession == nil
        }
        #expect(sessionStore.notice != nil)
    }

    @Test("item detail joins an existing room and refreshes eligible discovery once")
    func detailJoinExistingRoom() async throws {
        let log = MacPartyRequestLog()
        let movieJSON = try macPartyMovieJSON()
        let summaryJSON = try macPartySummariesJSON([
            macPartySummaryObject(state: "live", seatCount: 3),
        ])
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/items/m1":
                return .init(json: movieJSON)
            case "/api/v1/items/m1/technical-info":
                return .init(json: macPartyTechnicalJSON)
            case "/api/v1/parties":
                return .init(json: summaryJSON)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let discovery = PartyDiscoveryStore(client: session.client)
        let recorder = MacPartyDiscoveryRecorder()
        let host = MacPartyHost(
            root: macPartyDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                discovery: discovery,
                partyEnabled: true,
                openParty: { id in recorder.opened.append(id) }
            ),
            size: CGSize(width: 1180, height: 1200)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        let joinTitle = strings.partyJoinWatching(3)
        try await macPartyWait("detail loaded with Join action") {
            log.count(path: "/api/v1/items/m1") == 1
                && log.count(path: "/api/v1/parties") == 1
                && host.accessibilitySnapshot().contains(joinTitle)
        }
        try await host.settle()
        #expect(host.accessibilitySnapshot().contains(strings.party.start) == false)
        #expect(host.press(label: joinTitle))
        try await macPartyWait("existing room opened") {
            recorder.opened == ["p1"]
        }
        #expect(log.count(path: "/api/v1/parties", method: "POST") == 0)
        #expect(log.requests(path: "/api/v1/parties").first?.header("Authorization") == "Bearer party-token")
    }

    @Test("item detail starts a room, extracts item id and retries a failed create")
    func detailCreateAndRetry() async throws {
        let log = MacPartyRequestLog()
        let movieJSON = try macPartyMovieJSON()
        let emptyList = try macPartySummariesJSON([])
        let createdJSON = try macPartyDetailJSON(
            id: "p-new",
            createdBy: macPartyMemberObject(userId: "u1", displayName: "Ada"),
            seats: [
                macPartySeatObject(userId: "u1", displayName: "Ada", ready: false, connected: true),
                macPartySeatObject(),
            ]
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" { return .init(json: movieJSON) }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macPartyTechnicalJSON)
            }
            if method == "GET", path == "/api/v1/parties" { return .init(json: emptyList) }
            if method == "POST", path == "/api/v1/parties" {
                if log.count(path: "/api/v1/parties", method: "POST") == 1 {
                    return .init(status: 422, json: #"{"code":"invalid","message":"Room is full"}"#)
                }
                return .init(json: createdJSON)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let discovery = PartyDiscoveryStore(client: session.client)
        let recorder = MacPartyDiscoveryRecorder()
        let host = MacPartyHost(
            root: macPartyDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                discovery: discovery,
                partyEnabled: true,
                openParty: { id in recorder.opened.append(id) }
            ),
            size: CGSize(width: 1180, height: 1200)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("detail loaded with Watch together") {
            log.count(path: "/api/v1/parties") == 1
                && host.accessibilitySnapshot().contains(strings.party.start)
        }
        try await host.settle()
        #expect(host.press(label: strings.party.start))
        try await macPartyWait("create failure shown inline") {
            host.accessibilitySnapshot().contains(strings.errors.requestRejected)
        }
        try await host.settle()
        #expect(recorder.opened.isEmpty)
        #expect(log.count(path: "/api/v1/parties", method: "POST") == 1)
        let failedRequest = try #require(log.requests(path: "/api/v1/parties", method: "POST").first)
        #expect(failedRequest.header("Authorization") == "Bearer party-token")
        #expect(failedRequest.header("X-Mariner-Device") == "party-device")
        #expect(failedRequest.jsonObject?["item_id"] as? String == "m1")

        #expect(host.press(label: strings.common.tryAgain))
        try await macPartyWait("retry created room and opened lobby") {
            recorder.opened == ["p-new"] && discovery.summaries.contains { $0.id == "p-new" }
        }
        #expect(log.count(path: "/api/v1/parties", method: "POST") == 2)
        #expect(!host.accessibilitySnapshot().contains(strings.errors.requestRejected))
    }

    @Test("ineligible or non-full-navigation detail hides Watch together and skips discovery")
    func detailEligibilityGating() async throws {
        let log = MacPartyRequestLog()
        let missingJSON = try macPartyMovieJSON(missing: 1_700_000_000)
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" { return .init(json: missingJSON) }
            if path == "/api/v1/items/m1/technical-info" { return .init(json: macPartyTechnicalJSON) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let discovery = PartyDiscoveryStore(client: session.client)
        let recorder = MacPartyDiscoveryRecorder()
        let host = MacPartyHost(
            root: macPartyDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                discovery: discovery,
                partyEnabled: true,
                openParty: { id in recorder.opened.append(id) }
            ),
            size: CGSize(width: 1180, height: 1200)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("missing detail loaded") {
            log.count(path: "/api/v1/items/m1") == 1
                && host.accessibilitySnapshot().contains("Arrival")
        }
        try await host.settle()
        #expect(log.count(path: "/api/v1/parties") == 0)
        #expect(!host.accessibilitySnapshot().contains(strings.party.start))

        let stub2 = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" { return .init(json: try macPartyMovieJSON()) }
            if path == "/api/v1/items/m1/technical-info" { return .init(json: macPartyTechnicalJSON) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub2.invalidate() }
        let (sessionStore2, session2) = try macPartyMakeSession(stub: stub2)
        let host2 = MacPartyHost(
            root: macPartyDetailRoot(
                MacItemDetailView(itemId: "m1", session: session2, refreshRevision: 0),
                sessionStore: sessionStore2,
                discovery: PartyDiscoveryStore(client: session2.client),
                partyEnabled: false,
                openParty: { id in recorder.opened.append(id) }
            ),
            size: CGSize(width: 1180, height: 1200)
        )
        defer { host2.tearDown() }
        try await macPartyWait("non-full-navigation detail loaded") {
            host2.accessibilitySnapshot().contains("Arrival")
        }
        try await host2.settle()
        #expect(log.count(path: "/api/v1/parties") == 0)
        #expect(!host2.accessibilitySnapshot().contains(strings.party.start))
        #expect(recorder.opened.isEmpty)
    }

    @Test("detail party create 401 expires the current session only")
    func detailCreateUnauthorized() async throws {
        let log = MacPartyRequestLog()
        let movieJSON = try macPartyMovieJSON()
        let emptyList = try macPartySummariesJSON([])
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" { return .init(json: movieJSON) }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macPartyTechnicalJSON)
            }
            if method == "GET", path == "/api/v1/parties" { return .init(json: emptyList) }
            if method == "POST", path == "/api/v1/parties" {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let discovery = PartyDiscoveryStore(client: session.client)
        let host = MacPartyHost(
            root: macPartyDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                discovery: discovery,
                partyEnabled: true,
                openParty: { _ in Issue.record("Expired create must not open a lobby") }
            ),
            size: CGSize(width: 1180, height: 1200)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("detail loaded with Watch together") {
            host.accessibilitySnapshot().contains(strings.party.start)
        }
        try await host.settle()
        #expect(host.press(label: strings.party.start))
        try await macPartyWait("create unauthorized expires session") {
            sessionStore.currentSession == nil
        }
        #expect(sessionStore.notice != nil)
    }

    @Test("item detail discovery waits for foreground and refreshes once on return")
    func detailDiscoveryForegroundRecovery() async throws {
        let log = MacPartyRequestLog()
        let movieJSON = try macPartyMovieJSON()
        let summaryJSON = try macPartySummariesJSON([
            macPartySummaryObject(state: "live", seatCount: 3),
        ])
        let stub = MacPartyStubSession { request in
            log.append(request)
            switch request.url?.path ?? "" {
            case "/api/v1/items/m1":
                return .init(json: movieJSON)
            case "/api/v1/items/m1/technical-info":
                return .init(json: macPartyTechnicalJSON)
            case "/api/v1/parties":
                return .init(json: summaryJSON)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let discovery = PartyDiscoveryStore(client: session.client)
        let phase = MacPartyDetailPhaseModel(.background)
        let host = MacPartyHost(
            root: MacPartyDetailSceneRoot(
                model: phase,
                session: session,
                sessionStore: sessionStore,
                discovery: discovery
            ),
            size: CGSize(width: 1180, height: 1200)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        let joinTitle = strings.partyJoinWatching(3)
        try await macPartyWait("detail loaded in background") {
            log.count(path: "/api/v1/items/m1") == 1
                && host.accessibilitySnapshot().contains("Arrival")
        }
        try await Task.sleep(for: .milliseconds(80))
        #expect(log.count(path: "/api/v1/parties") == 0)
        #expect(!host.accessibilitySnapshot().contains(joinTitle))

        phase.scenePhase = .active
        try await macPartyWait("foreground detail refreshes discovery once") {
            log.count(path: "/api/v1/parties") == 1
                && host.accessibilitySnapshot().contains(joinTitle)
        }
        try await host.settle()
        #expect(log.count(path: "/api/v1/parties") == 1)

        phase.scenePhase = .background
        try await Task.sleep(for: .milliseconds(120))
        let backgroundCount = log.count(path: "/api/v1/parties")
        #expect(backgroundCount == 1)
        try await Task.sleep(for: .milliseconds(120))
        #expect(log.count(path: "/api/v1/parties") == backgroundCount)

        phase.scenePhase = .active
        try await macPartyWait("foreground detail refreshes discovery once more") {
            log.count(path: "/api/v1/parties") == backgroundCount + 1
        }
        try await host.settle()
        #expect(log.count(path: "/api/v1/parties") == backgroundCount + 1)
    }
}

@MainActor
@Observable
private final class MacPartyDetailPhaseModel {
    var scenePhase: ScenePhase

    init(_ scenePhase: ScenePhase) {
        self.scenePhase = scenePhase
    }
}

private struct MacPartyDetailSceneRoot: View {
    let model: MacPartyDetailPhaseModel
    let session: SessionStore.Session
    let sessionStore: SessionStore
    let discovery: PartyDiscoveryStore

    var body: some View {
        MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0)
            .environment(sessionStore)
            .environment(discovery)
            .environment(\.macPartyEnabled, true)
            .environment(\.macOpenParty, { _ in })
            .environment(\.scenePhase, model.scenePhase)
            .environment(\.locale, Locale(identifier: "en"))
            .marinerThemeContext(.marinerDark)
    }
}

@MainActor
@Observable
private final class MacPartyHomeGateModel {
    var scenePhase: ScenePhase = .active
    var sheetPresented = false
}

private struct MacPartyHomeGateRoot: View {
    let model: MacPartyHomeGateModel
    let home: HomeStore
    let session: SessionStore.Session
    let sessionStore: SessionStore
    let discovery: PartyDiscoveryStore

    var body: some View {
        MacHomeView(
            store: home,
            session: session,
            isVisible: true,
            fullNavigation: true,
            onOpen: { _ in }
        )
        .environment(sessionStore)
        .environment(discovery)
        .environment(\.macOpenParty, { _ in })
        .environment(\.scenePhase, model.scenePhase)
        .environment(\.macSheetPresented, model.sheetPresented)
        .environment(\.locale, Locale(identifier: "en"))
        .marinerThemeContext(.marinerDark)
    }
}

@Suite("Mac Home party polling sheet and scene gating", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacHomePartyPollingGatingTests {
    private let hostSize = CGSize(width: 1100, height: 800)

    private func makeHome(
        stub: MacPartyStubSession,
        session: SessionStore.Session,
        log: MacPartyRequestLog
    ) async throws -> HomeStore {
        let homeJSON = try macPartyHomeJSON(
            continueWatching: [macPartyMovieObject(position: 60, duration: 600)]
        )
        stub.setHandler { request in
            log.append(request)
            if request.url?.path == "/api/v1/home" { return .init(json: homeJSON) }
            return .init(json: "[]")
        }
        let home = HomeStore()
        await home.load(client: session.client)
        return home
    }

    @Test("Home party polling stops behind an inactive scene and a presented sheet")
    func homePartyPollingPausesForSceneAndSheet() async throws {
        let log = MacPartyRequestLog()
        let stub = MacPartyStubSession { request in
            log.append(request)
            return .init(json: "[]")
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let home = try await makeHome(stub: stub, session: session, log: log)
        let discovery = PartyDiscoveryStore(sleep: { _ in
            try await Task.sleep(for: .milliseconds(40))
        })
        discovery.bind(to: session.client)
        let model = MacPartyHomeGateModel()
        let host = MacPartyHost(
            root: MacPartyHomeGateRoot(
                model: model,
                home: home,
                session: session,
                sessionStore: sessionStore,
                discovery: discovery
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        try await macPartyWait("initial Home discovery polling") {
            log.count(path: "/api/v1/parties") >= 1
        }
        try await macPartyWait("active polling advances") {
            log.count(path: "/api/v1/parties") >= 2
        }
        model.scenePhase = .inactive
        try await Task.sleep(for: .milliseconds(120))
        let pausedForScene = log.count(path: "/api/v1/parties")
        try await Task.sleep(for: .milliseconds(240))
        #expect(log.count(path: "/api/v1/parties") == pausedForScene)

        model.scenePhase = .active
        try await macPartyWait("polling resumes on activation") {
            log.count(path: "/api/v1/parties") > pausedForScene
        }
        try await Task.sleep(for: .milliseconds(100))
        model.sheetPresented = true
        try await Task.sleep(for: .milliseconds(120))
        let pausedForSheet = log.count(path: "/api/v1/parties")
        try await Task.sleep(for: .milliseconds(240))
        #expect(log.count(path: "/api/v1/parties") == pausedForSheet)

        model.sheetPresented = false
        try await macPartyWait("polling resumes on dismissal") {
            log.count(path: "/api/v1/parties") > pausedForSheet
        }
    }

    @Test("Home party polling resumes once on activation or sheet dismissal")
    func homePartyPollingResumesOnce() async throws {
        let log = MacPartyRequestLog()
        let stub = MacPartyStubSession { request in
            log.append(request)
            return .init(json: "[]")
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let home = try await makeHome(stub: stub, session: session, log: log)
        let discovery = PartyDiscoveryStore(sleep: { _ in
            try await Task.sleep(for: .seconds(60))
        })
        discovery.bind(to: session.client)
        let model = MacPartyHomeGateModel()
        let host = MacPartyHost(
            root: MacPartyHomeGateRoot(
                model: model,
                home: home,
                session: session,
                sessionStore: sessionStore,
                discovery: discovery
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        try await macPartyWait("initial discovery refresh") {
            log.count(path: "/api/v1/parties") == 1
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(log.count(path: "/api/v1/parties") == 1)

        model.scenePhase = .inactive
        try await Task.sleep(for: .milliseconds(120))
        model.sheetPresented = true
        try await Task.sleep(for: .milliseconds(80))
        model.scenePhase = .active
        try await Task.sleep(for: .milliseconds(150))
        #expect(log.count(path: "/api/v1/parties") == 1)
        model.sheetPresented = false
        try await macPartyWait("one discovery refresh after dismissal") {
            log.count(path: "/api/v1/parties") == 2
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(log.count(path: "/api/v1/parties") == 2)

        model.scenePhase = .inactive
        try await Task.sleep(for: .milliseconds(120))
        model.scenePhase = .active
        try await macPartyWait("one discovery refresh after activation") {
            log.count(path: "/api/v1/parties") == 3
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(log.count(path: "/api/v1/parties") == 3)

        model.sheetPresented = true
        try await Task.sleep(for: .milliseconds(120))
        model.sheetPresented = false
        try await macPartyWait("one discovery refresh after sheet dismissal") {
            log.count(path: "/api/v1/parties") == 4
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(log.count(path: "/api/v1/parties") == 4)

        // Keep Home mounted while expiry dismisses a sheet, as during shell teardown.
        model.sheetPresented = true
        try await host.settle()
        sessionStore.handleUnauthorized(for: session.client)
        #expect(sessionStore.currentSession == nil)
        model.sheetPresented = false
        try await host.settle()
        #expect(log.count(path: "/api/v1/parties") == 4)
    }
}
