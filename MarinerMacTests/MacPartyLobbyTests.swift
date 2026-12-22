import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private final class MacPartyLobbyReloadGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var attempts = 0
    private var waiting = false

    func nextAttempt() -> Int {
        lock.withLock {
            attempts += 1
            return attempts
        }
    }

    func markWaiting() {
        lock.withLock { waiting = true }
    }

    var hasWaitingRequest: Bool {
        lock.withLock { waiting }
    }

    func waitForRelease() {
        _ = release.wait(timeout: .now() + 3)
    }

    func releaseBlocked() {
        release.signal()
    }
}

private final class MacPartyLobbyServerState: @unchecked Sendable {
    private let lock = NSLock()
    private var stage = "open"
    private var joinAttempts = 0

    func currentStage() -> String {
        lock.withLock { stage }
    }

    func setStage(_ next: String) {
        lock.withLock { stage = next }
    }

    func nextJoinAttempt() -> Int {
        lock.withLock {
            joinAttempts += 1
            return joinAttempts
        }
    }
}

@MainActor
private func macPartyHubRoot(
    session: SessionStore.Session,
    sessionStore: SessionStore,
    route: MacPartyRoute,
    locale: AppLocale = .en,
    typeSize: DynamicTypeSize = .large
) -> some View {
    MacPartyHubView(session: session, route: route, refreshRevision: 0)
        .environment(sessionStore)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .environment(\.dynamicTypeSize, typeSize)
        .marinerThemeContext(.marinerDark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
}

@Suite("Mac party list and lobby journey", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct MacPartyLobbyTests {
    private let hostSize = CGSize(width: 1180, height: 900)

    @Test("room list opens lobby, joins, readies, starts live and leaves back to the list")
    func lobbyJourney() async throws {
        let log = MacPartyRequestLog()
        let state = MacPartyLobbyServerState()
        let openDetail = try macPartyDetailJSON(
            id: "p1",
            state: "lobby",
            createdBy: macPartyMemberObject(userId: "u-host", displayName: "Nora"),
            seats: [macPartySeatObject(userId: "u-host", displayName: "Nora")]
        )
        let joinedDetail = try macPartyDetailJSON(
            id: "p1",
            state: "lobby",
            createdBy: macPartyMemberObject(userId: "u-host", displayName: "Nora"),
            seats: [
                macPartySeatObject(userId: "u-host", displayName: "Nora"),
                macPartySeatObject(
                    userId: "u1",
                    displayName: "Ada",
                    ready: false,
                    connected: true
                ),
            ]
        )
        let readyDetail = try macPartyDetailJSON(
            id: "p1",
            state: "lobby",
            createdBy: macPartyMemberObject(userId: "u-host", displayName: "Nora"),
            seats: [
                macPartySeatObject(userId: "u-host", displayName: "Nora"),
                macPartySeatObject(
                    userId: "u1",
                    displayName: "Ada",
                    ready: true,
                    connected: true
                ),
            ]
        )
        let liveDetail = try macPartyDetailJSON(
            id: "p1",
            state: "live",
            createdBy: macPartyMemberObject(userId: "u-host", displayName: "Nora"),
            seats: [
                macPartySeatObject(userId: "u-host", displayName: "Nora"),
                macPartySeatObject(
                    userId: "u1",
                    displayName: "Ada",
                    ready: true,
                    connected: true
                ),
            ],
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 30,
                session: macPartySessionObject()
            )
        )
        let summaries = try macPartySummariesJSON([
            macPartySummaryObject(id: "p1", itemTitle: "Arrival", state: "lobby", seatCount: 2),
            macPartySummaryObject(
                id: "p2",
                itemId: "m2",
                itemTitle: "Dune",
                state: "live",
                seatCount: 3
            ),
        ])
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties"):
                return .init(json: summaries)
            case ("GET", "/api/v1/parties/p1"):
                switch state.currentStage() {
                case "joined": return .init(json: joinedDetail)
                case "ready": return .init(json: readyDetail)
                case "live": return .init(json: liveDetail)
                default: return .init(json: openDetail)
                }
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/join"):
                state.setStage("joined")
                return .init(json: joinedDetail)
            case ("POST", "/api/v1/parties/p1/ready"):
                state.setStage("ready")
                return .init(json: readyDetail)
            case ("POST", "/api/v1/parties/p1/start"):
                state.setStage("live")
                return .init(json: liveDetail)
            case ("POST", "/api/v1/parties/p1/leave"):
                state.setStage("open")
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        let host = MacPartyHost(
            root: macPartyHubRoot(
                session: session,
                sessionStore: sessionStore,
                route: route
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("room list loaded") {
            log.count(path: "/api/v1/parties") == 1
                && host.accessibilitySnapshot().contains("Arrival")
                && host.accessibilitySnapshot().contains("Dune")
        }
        try await host.settle()
        let listRequest = try #require(log.requests(path: "/api/v1/parties").first)
        #expect(listRequest.header("Authorization") == "Bearer party-token")
        #expect(listRequest.header("X-Mariner-Device") == "party-device")

        let roomLabel = [
            "Arrival",
            strings.party.lobby,
            strings.partyWatching(2),
            strings.partyStartedBy("Nora"),
        ].joined(separator: ", ")
        #expect(host.press(label: roomLabel))
        try await macPartyWait("lobby detail loaded") {
            route.lobbyPartyId == "p1"
                && log.count(path: "/api/v1/parties/p1") >= 1
                && host.accessibilitySnapshot().contains(strings.party.join)
        }
        try await host.settle()
        #expect(host.accessibilitySnapshot().contains(strings.partyStartedBy("Nora")))
        #expect(host.accessibilitySnapshot().contains("Arrival"))

        #expect(host.press(label: strings.party.join))
        try await macPartyWait("joined lobby shows ready action") {
            log.count(path: "/api/v1/parties/p1/join", method: "POST") == 1
                && host.accessibilitySnapshot().contains(strings.party.markReady)
        }
        try await host.settle()
        #expect(host.accessibilitySnapshot().contains(strings.partySeatsReady(1, 2)))
        #expect(host.isEnabled(label: strings.party.startWatching) == false)

        #expect(host.press(label: strings.party.markReady))
        try await macPartyWait("everyone ready enables start") {
            log.count(path: "/api/v1/parties/p1/ready", method: "POST") == 1
                && host.accessibilitySnapshot().contains(strings.party.everyoneReady)
        }
        try await host.settle()
        let readyRequest = try #require(
            log.requests(path: "/api/v1/parties/p1/ready", method: "POST").first
        )
        #expect(readyRequest.jsonObject?["ready"] as? Bool == true)
        #expect(host.isEnabled(label: strings.party.startWatching) != false)

        #expect(host.press(label: strings.party.startWatching))
        try await macPartyWait("started lobby offers back to watching") {
            log.count(path: "/api/v1/parties/p1/start", method: "POST") == 1
                && host.accessibilitySnapshot().contains(strings.party.backToWatching)
        }
        try await host.settle()
        #expect(!host.accessibilitySnapshot().contains(strings.party.markReady))

        #expect(host.press(label: strings.party.leave))
        try await macPartyWait("leaving returns to room list") {
            log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1
                && route.lobbyPartyId == nil
                && log.count(path: "/api/v1/parties") == 2
                && host.accessibilitySnapshot().contains("Dune")
        }
        let paths = log.requests.map { "\($0.method) \($0.path)" }
        let joinIndex = try #require(paths.firstIndex(of: "POST /api/v1/parties/p1/join"))
        let readyIndex = try #require(paths.firstIndex(of: "POST /api/v1/parties/p1/ready"))
        let startIndex = try #require(paths.firstIndex(of: "POST /api/v1/parties/p1/start"))
        let leaveIndex = try #require(paths.firstIndex(of: "POST /api/v1/parties/p1/leave"))
        #expect(joinIndex < readyIndex && readyIndex < startIndex && startIndex < leaveIndex)
    }

    @Test("switching rooms replaces lobby state instead of retaining stale detail")
    func directRoomSwitchUsesFreshState() async throws {
        let log = MacPartyRequestLog()
        let firstDetail = try macPartyDetailJSON(
            id: "p1",
            itemId: "m1",
            itemTitle: "Arrival",
            state: "lobby",
            seats: [macPartySeatObject(userId: "u-host", displayName: "Nora")]
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/parties/p1" { return .init(json: firstDetail) }
            if path == "/api/v1/parties/p2" {
                return .init(status: 422, json: #"{"code":"invalid","message":"Party unavailable"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        route.openLobby("p1")
        let host = MacPartyHost(
            root: macPartyHubRoot(session: session, sessionStore: sessionStore, route: route),
            size: hostSize
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macPartyWait("first lobby loaded") {
            log.count(path: "/api/v1/parties/p1") == 1
                && host.accessibilitySnapshot().contains("Arrival")
        }
        route.openLobby("p2")
        try await macPartyWait("second room load failed cleanly") {
            log.count(path: "/api/v1/parties/p2") == 1
                && host.accessibilitySnapshot().contains(strings.party.couldNotLoad)
        }
        try await host.settle()
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.party.couldNotLoad))
        #expect(snapshot.contains(strings.errors.requestRejected))
        #expect(!snapshot.contains("Arrival"))
    }

    @Test("leaving a lobby while retrying cancels the reload and never arms a stream")
    func leavingDuringReloadCancelsStream() async throws {
        let log = MacPartyRequestLog()
        let gate = MacPartyLobbyReloadGate()
        defer { gate.releaseBlocked() }
        let joinedDetail = try macPartyDetailJSON(
            id: "p1",
            itemTitle: "Arrival",
            state: "lobby",
            seats: [
                macPartySeatObject(userId: "u-host", displayName: "Nora"),
                macPartySeatObject(
                    userId: "u1",
                    displayName: "Ada",
                    ready: false,
                    connected: true
                ),
            ]
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties"):
                return .init(json: "[]")
            case ("GET", "/api/v1/parties/p1"):
                if gate.nextAttempt() == 1 {
                    return .init(status: 422, json: #"{"code":"invalid","message":"Party unavailable"}"#)
                }
                gate.markWaiting()
                gate.waitForRelease()
                return .init(json: joinedDetail)
            case ("GET", "/api/v1/parties/p1/events"):
                return .init(text: "")
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        route.openLobby("p1")
        let host = MacPartyHost(
            root: macPartyHubRoot(session: session, sessionStore: sessionStore, route: route),
            size: hostSize
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macPartyWait("failed lobby offers retry") {
            log.count(path: "/api/v1/parties/p1") == 1
                && host.accessibilitySnapshot().contains(strings.common.tryAgain)
        }
        try await host.settle()
        #expect(host.press(label: strings.common.tryAgain))
        try await macPartyWait("retry request in flight") {
            log.count(path: "/api/v1/parties/p1") == 2 && gate.hasWaitingRequest
        }
        route.closeLobby()
        try await host.settle()
        gate.releaseBlocked()
        try await Task.sleep(for: .milliseconds(180))
        #expect(log.count(path: "/api/v1/parties/p1/events") == 0)
    }

    @Test("joining a live room keeps the confirmation open through a failed attempt and retries")
    func liveJoinConfirmationRetry() async throws {
        let log = MacPartyRequestLog()
        let state = MacPartyLobbyServerState()
        let liveOpen = try macPartyDetailJSON(
            id: "p2",
            itemId: "m2",
            itemTitle: "Dune",
            state: "live",
            seats: [macPartySeatObject(userId: "u-host", displayName: "Nora")],
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 45,
                session: macPartySessionObject()
            )
        )
        let liveJoined = try macPartyDetailJSON(
            id: "p2",
            itemId: "m2",
            itemTitle: "Dune",
            state: "live",
            seats: [
                macPartySeatObject(userId: "u-host", displayName: "Nora"),
                macPartySeatObject(
                    userId: "u1",
                    displayName: "Ada",
                    ready: true,
                    connected: true
                ),
            ],
            transport: macPartyTransportObject(
                playing: true,
                positionSeconds: 45,
                session: macPartySessionObject()
            )
        )
        let summaries = try macPartySummariesJSON([
            macPartySummaryObject(
                id: "p2",
                itemId: "m2",
                itemTitle: "Dune",
                state: "live",
                seatCount: 2
            ),
        ])
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties"):
                return .init(json: summaries)
            case ("GET", "/api/v1/parties/p2"):
                return .init(json: state.currentStage() == "joined" ? liveJoined : liveOpen)
            case ("POST", "/api/v1/parties/p2/join"):
                if state.nextJoinAttempt() == 1 {
                    return .init(status: 422, json: #"{"code":"invalid","message":"Room is full"}"#)
                }
                state.setStage("joined")
                return .init(json: liveJoined)
            case ("GET", "/api/v1/parties/p2/events"):
                return .init(text: "")
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        route.openLobby("p2")
        let host = MacPartyHost(
            root: macPartyHubRoot(session: session, sessionStore: sessionStore, route: route),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("live lobby loaded") {
            host.accessibilitySnapshot().contains(strings.party.join)
        }
        try await host.settle()
        #expect(host.press(label: strings.party.join))
        try await macPartyWait("live join confirmation presented") {
            host.accessibilitySnapshot().contains(strings.party.joinLiveTitle)
                && host.accessibilitySnapshot().contains(strings.party.joinLiveBody)
        }
        try await host.settle()
        #expect(host.press(label: strings.party.joinLive))
        try await macPartyWait("failed live join stays in confirmation with error") {
            log.count(path: "/api/v1/parties/p2/join", method: "POST") == 1
                && host.accessibilitySnapshot().contains(strings.errors.requestRejected)
                && host.accessibilitySnapshot().contains(strings.party.joinLiveTitle)
        }
        try await host.settle()
        #expect(route.livePartyId == nil)
        #expect(log.count(path: "/api/v1/parties/p2", method: "GET") == 1)

        #expect(host.press(label: strings.party.joinLive))
        try await macPartyWait("accepted live join closes sheet and offers watching") {
            log.count(path: "/api/v1/parties/p2/join", method: "POST") == 2
                && host.accessibilitySnapshot().contains(strings.party.backToWatching)
                && !host.accessibilitySnapshot().contains(strings.party.joinLiveTitle)
        }
        #expect(route.lobbyPartyId == "p2")
        #expect(route.livePartyId == nil)
    }

    @Test("lost membership and ended rooms surface honest states")
    func membershipLostAndEnded() async throws {
        let log = MacPartyRequestLog()
        let memberLobby = try macPartyDetailJSON(
            id: "p3",
            itemTitle: "Arrival",
            state: "lobby",
            seats: [
                macPartySeatObject(userId: "u-host", displayName: "Nora"),
                macPartySeatObject(
                    userId: "u1",
                    displayName: "Ada",
                    ready: true,
                    connected: true
                ),
            ],
            transport: nil
        )
        let lostEvent = try macPartySSEEvent([
            "event": "party.updated",
            "state": "lobby",
            "seats": [macPartySeatObject(userId: "u-host", displayName: "Nora")],
            "transport": NSNull(),
        ])
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/parties/p3" {
                return .init(json: memberLobby)
            }
            if method == "GET", path == "/api/v1/parties/p3/events" {
                return .init(text: log.count(path: "/api/v1/parties/p3/events") == 1 ? lostEvent : "")
            }
            if method == "GET", path == "/api/v1/parties/p4" {
                return .init(status: 404, json: #"{"code":"not_found","message":"party not found"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        route.openLobby("p3")
        let host = MacPartyHost(
            root: macPartyHubRoot(session: session, sessionStore: sessionStore, route: route),
            size: hostSize
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macPartyWait("membership loss shown") {
            log.count(path: "/api/v1/parties/p3/events") >= 1
                && host.accessibilitySnapshot().contains(strings.party.notAMember)
                && host.accessibilitySnapshot().contains(strings.party.join)
        }
        try await host.settle()
        #expect(host.accessibilitySnapshot().contains("Arrival"))

        route.closeLobby()
        route.openLobby("p4")
        try await macPartyWait("removed room shows ended state") {
            log.count(path: "/api/v1/parties/p4") == 1
                && host.accessibilitySnapshot().contains(strings.party.partyEnded)
                && host.accessibilitySnapshot().contains(strings.party.endedNote)
        }
        try await host.settle()
        #expect(host.press(label: strings.party.title))
        try await macPartyWait("ended back action closes lobby") {
            route.lobbyPartyId == nil
        }
    }

    @Test("lobby 401 expires the session through the current client guard")
    func lobbyUnauthorized() async throws {
        let log = MacPartyRequestLog()
        let stub = MacPartyStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/parties/p1" {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        route.openLobby("p1")
        let host = MacPartyHost(
            root: macPartyHubRoot(session: session, sessionStore: sessionStore, route: route),
            size: hostSize
        )
        defer { host.tearDown() }
        try await macPartyWait("lobby 401 expires session") {
            log.count(path: "/api/v1/parties/p1") == 1
                && sessionStore.currentSession == nil
        }
        #expect(sessionStore.notice != nil)
    }

    @Test("Arabic RTL accessibility-size lobby renders with semantic surfaces and existing strings")
    func localizedLobbyRendering() async throws {
        let log = MacPartyRequestLog()
        let detail = try macPartyDetailJSON(
            id: "p1",
            itemTitle: "Arrival",
            state: "lobby",
            seats: [
                macPartySeatObject(userId: "u-host", displayName: "Nora"),
                macPartySeatObject(
                    userId: "u1",
                    displayName: "Ada",
                    ready: false,
                    connected: true
                ),
            ]
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/parties/p1" { return .init(json: detail) }
            if request.url?.path == "/api/v1/parties/p1/events" { return .init(text: "") }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        route.openLobby("p1")
        let host = MacPartyHost(
            root: macPartyHubRoot(
                session: session,
                sessionStore: sessionStore,
                route: route,
                locale: .ar,
                typeSize: .accessibility3
            ),
            size: CGSize(width: 920, height: 1100)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.ar)
        try await macPartyWait("Arabic lobby rendered") {
            host.accessibilitySnapshot().contains(strings.party.markReady)
        }
        try await host.settle()
        let bitmap = try host.bitmap()
        #expect(bitmap.pixelWidth >= 920)
        #expect(bitmap.pixelHeight >= 1100)
        #expect(bitmap.distinctColors >= 12)
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.party.everyoneReady) == false)
        #expect(snapshot.contains(strings.partySeatsReady(1, 2)))
    }

    @Test("a delayed lobby leave cannot close a different room opened later")
    func delayedLeaveCannotCloseLaterRoom() async throws {
        let log = MacPartyRequestLog()
        let gate = MacPartyLobbyReloadGate()
        let p1Detail = try macPartyDetailJSON(
            id: "p1",
            itemTitle: "Arrival",
            state: "lobby",
            seats: [
                macPartySeatObject(userId: "u-host", displayName: "Nora"),
                macPartySeatObject(
                    userId: "u1",
                    displayName: "Ada",
                    ready: false,
                    connected: true
                ),
            ],
            transport: nil
        )
        let p2Detail = try macPartyDetailJSON(
            id: "p2",
            itemId: "m2",
            itemTitle: "Dune",
            state: "lobby",
            seats: [macPartySeatObject(userId: "u-host", displayName: "Nora")],
            transport: nil
        )
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return .init(json: p1Detail)
            case ("GET", "/api/v1/parties/p2"):
                return .init(json: p2Detail)
            case ("GET", "/api/v1/parties/p1/events"), ("GET", "/api/v1/parties/p2/events"):
                return .init(text: "")
            case ("POST", "/api/v1/parties/p1/leave"):
                gate.markWaiting()
                gate.waitForRelease()
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { gate.releaseBlocked() }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let route = MacPartyRoute()
        route.openLobby("p1")
        let host = MacPartyHost(
            root: macPartyHubRoot(session: session, sessionStore: sessionStore, route: route),
            size: hostSize
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macPartyWait("first lobby loaded for leave") {
            log.count(path: "/api/v1/parties/p1") == 1
                && host.accessibilitySnapshot().contains(strings.party.leave)
        }
        try await host.settle()
        #expect(host.press(label: strings.party.leave))
        try await macPartyWait("delayed leave request in flight") {
            log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1
                && gate.hasWaitingRequest
        }
        route.closeLobby()
        route.openLobby("p2")
        try await macPartyWait("second lobby opened before first leave completes") {
            log.count(path: "/api/v1/parties/p2") == 1
                && host.accessibilitySnapshot().contains("Dune")
        }
        gate.releaseBlocked()
        try await Task.sleep(for: .milliseconds(180))
        #expect(route.lobbyPartyId == "p2")
        #expect(route.livePartyId == nil)
        #expect(host.accessibilitySnapshot().contains("Dune"))
        #expect(log.count(path: "/api/v1/parties/p1/leave", method: "POST") == 1)
    }
}
