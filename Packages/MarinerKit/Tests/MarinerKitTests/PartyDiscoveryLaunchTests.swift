import Foundation
import Synchronization
import Testing
@testable import MarinerKit

private let launchPartyListJSON = #"[{"id":"p2","item_id":"m1","item_title":"Arrival","poster_url":"/poster.jpg","state":"lobby","seat_count":2,"created_by_name":"Nour","created_by_avatar_key":null},{"id":"p1","item_id":"m2","item_title":"Other","poster_url":"/other.jpg","state":"live","seat_count":1,"created_by_name":"Ada","created_by_avatar_key":null}]"#
private let launchLivePartyJSON = #"[{"id":"p9","item_id":"m9","item_title":"Live","poster_url":"/live.jpg","state":"live","seat_count":1,"created_by_name":"Ada","created_by_avatar_key":null}]"#

@Suite("Party discovery launch ownership", .timeLimit(.minutes(1)))
@MainActor
struct PartyDiscoveryLaunchTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    private func partiesCount(_ log: RequestLog) -> Int {
        log.requests.filter { $0.url?.path == "/api/v1/parties" }.count
    }

    @Test("standard Home launch has one refresh owner and one party request")
    func standardHomeSingleOwner() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: launchPartyListJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(sleep: { _ in throw CancellationError() })
        store.bind(to: mariner)
        let fullNavigation = true
        let showsSpotlight = true
        let selectedTab = 0
        let shellEligible = PartyDiscoveryPolicy.shellEligible(
            fullNavigation: fullNavigation,
            authExpired: store.authExpired,
            layoutReady: true
        )
        let shellOwns = PartyDiscoveryPolicy.shellOwnsForegroundRefresh(
            fullNavigation: fullNavigation,
            showsSpotlight: showsSpotlight,
            selectedTab: selectedTab
        )
        let homePolls = PartyDiscoveryPolicy.homePolling(
            isVisible: true,
            selectedTab: selectedTab,
            sceneActive: true,
            fullNavigation: fullNavigation,
            showsSpotlight: showsSpotlight,
            authExpired: store.authExpired,
            sheetPresented: false,
            layoutReady: true
        )
        #expect(shellEligible && !shellOwns && homePolls)

        async let shell: Void = shellOwns ? store.refreshForShellForeground(client: mariner) : ()
        async let home: Void = homePolls ? store.monitor(client: mariner) : ()
        _ = await (shell, home)

        #expect(partiesCount(log) == 1)
        #expect(store.hasLoaded && store.summaries.count == 2)
        #expect(store.activeRoom?.id == "p1")
    }

    @Test("shell owns foreground refresh on other tabs and spotlight-less full navigation")
    func shellOwnsForegroundCases() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: launchPartyListJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(sleep: { _ in throw CancellationError() })
        store.bind(to: mariner)

        let accountTabPolls = PartyDiscoveryPolicy.homePolling(
            isVisible: true,
            selectedTab: 3,
            sceneActive: true,
            fullNavigation: true,
            showsSpotlight: true,
            authExpired: false,
            sheetPresented: false,
            layoutReady: true
        )
        #expect(!accountTabPolls)
        #expect(PartyDiscoveryPolicy.shellOwnsForegroundRefresh(
            fullNavigation: true,
            showsSpotlight: true,
            selectedTab: 3
        ))
        await store.refreshForShellForeground(client: mariner)
        #expect(partiesCount(log) == 1)
        #expect(store.summaries.count == 2)

        // A later activation refreshes the loaded snapshot once, not as a
        // duplicate load.
        await store.refreshForShellForeground(client: mariner)
        #expect(partiesCount(log) == 2)

        let noSpotlightPolls = PartyDiscoveryPolicy.homePolling(
            isVisible: true,
            selectedTab: 0,
            sceneActive: true,
            fullNavigation: true,
            showsSpotlight: false,
            authExpired: false,
            sheetPresented: false,
            layoutReady: true
        )
        #expect(!noSpotlightPolls)
        #expect(PartyDiscoveryPolicy.shellOwnsForegroundRefresh(
            fullNavigation: true,
            showsSpotlight: false,
            selectedTab: 0
        ))
        #expect(PartyDiscoveryPolicy.shellEligible(
            fullNavigation: true,
            authExpired: false,
            layoutReady: true
        ))
    }

    @Test("restricted profiles and unsettled appearances never request party discovery")
    func restrictedAndUnsettledSkipDiscovery() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: launchPartyListJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let cases: [(name: String, fullNavigation: Bool, layoutReady: Bool, authExpired: Bool, spotlight: Bool)] = [
            ("kid", false, true, false, false),
            ("simple", false, true, false, true),
            ("unsettled theme", true, false, false, true),
            ("expired auth", true, true, true, true),
            ("restricted spotlight", false, true, false, true),
        ]
        for item in cases {
            let store = PartyDiscoveryStore(sleep: { _ in throw CancellationError() })
            store.bind(to: mariner)
            let shellEligible = PartyDiscoveryPolicy.shellEligible(
                fullNavigation: item.fullNavigation,
                authExpired: item.authExpired,
                layoutReady: item.layoutReady
            )
            let homePolls = PartyDiscoveryPolicy.homePolling(
                isVisible: true,
                selectedTab: 0,
                sceneActive: true,
                fullNavigation: item.fullNavigation,
                showsSpotlight: item.spotlight,
                authExpired: item.authExpired,
                sheetPresented: false,
                layoutReady: item.layoutReady
            )
            let detailEligible = PartyDiscoveryPolicy.itemDetailEligible(
                fullNavigation: item.fullNavigation,
                authExpired: item.authExpired,
                canTogether: true,
                layoutReady: item.layoutReady
            )
            #expect(!shellEligible, "\(item.name)")
            #expect(!homePolls, "\(item.name)")
            #expect(!detailEligible, "\(item.name)")
            if shellEligible {
                await store.refreshForShellForeground(client: mariner)
            }
            if homePolls {
                await store.monitor(client: mariner)
            }
            #expect(!store.hasLoaded, "\(item.name)")
        }
        #expect(log.requests.isEmpty)
    }

    @Test("shell foreground refresh loads once, refreshes, retries failures and stops on expiry")
    func shellRefreshLifecycle() async {
        enum Phase: Sendable {
            case list
            case live
            case failure
            case unauthorized
        }
        let phase = Mutex(Phase.list)
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch phase.withLock({ $0 }) {
            case .list:
                return .init(json: launchPartyListJSON)
            case .live:
                return .init(json: launchLivePartyJSON)
            case .failure:
                return .init(status: 422, json: #"{"code":"invalid","message":"temporarily unavailable"}"#)
            case .unauthorized:
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)

        await store.refreshForShellForeground(client: mariner)
        #expect(partiesCount(log) == 1)
        #expect(store.hasLoaded && store.summaries.count == 2)
        #expect(store.activeRoom?.id == "p1")

        phase.withLock { $0 = .live }
        await store.refreshForShellForeground(client: mariner)
        #expect(partiesCount(log) == 2)
        #expect(store.summaries.map(\.id) == ["p9"])
        #expect(store.activeRoom?.id == "p9")

        phase.withLock { $0 = .failure }
        await store.refreshForShellForeground(client: mariner)
        #expect(partiesCount(log) == 3)
        #expect(store.hasLoaded)
        #expect(!store.isAvailable)
        #expect(store.errorMessage != nil)
        #expect(!store.authExpired)

        phase.withLock { $0 = .unauthorized }
        await store.refreshForShellForeground(client: mariner)
        #expect(partiesCount(log) == 4)
        #expect(store.authExpired)
        #expect(store.activeRoom == nil)

        await store.refreshForShellForeground(client: mariner)
        #expect(partiesCount(log) == 4)
        #expect(log.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.path == "/api/v1/parties" })
    }

    @Test("cancelling a shell foreground refresh cancels the request and retries cleanly")
    func shellRefreshCancellation() async {
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return barrier.hold(.init(json: launchPartyListJSON))
        }
        defer {
            barrier.release()
            stub.invalidate()
        }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)

        let task = Task { await store.refreshForShellForeground(client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isRefreshing)
        task.cancel()
        await task.value
        #expect(!store.isRefreshing)
        #expect(!store.hasLoaded)
        #expect(partiesCount(log) == 1)

        barrier.release()
        stub.setHandler { request in
            log.append(request)
            return .init(json: launchPartyListJSON)
        }
        await store.refreshForShellForeground(client: mariner)
        #expect(partiesCount(log) == 2)
        #expect(store.hasLoaded)
        #expect(store.summaries.count == 2)
    }
}
