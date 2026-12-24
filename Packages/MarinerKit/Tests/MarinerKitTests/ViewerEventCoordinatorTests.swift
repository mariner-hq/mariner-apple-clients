import Foundation
import Testing
@testable import MarinerKit

@MainActor
private final class CoordinatorFlag {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

@MainActor
private final class ViewerCoordinatorHarness {
    let stub: StubSession
    let log = RequestLog()
    let root: URL
    let client: MarinerClient
    let home = HomeStore()
    let activity = ActivityStore()
    let devices = DevicesStore()
    let downloads: DownloadsStore
    let partyDiscovery: PartyDiscoveryStore
    let itemEnrichment = LocalItemEnrichmentStore()
    let source = ViewerTestSource()
    let partyEligible = CoordinatorFlag(true)
    var unauthorizedCalls = 0
    var coordinator: ViewerEventCoordinator?
    var runTask: Task<Void, Never>?

    init() {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let stub = StubSession { _ in .init(status: 500, json: #"{"code":"unexpected","message":"no route"}"#) }
        let client = MarinerClient(
            baseURL: URL(string: "http://mariner.test:7797")!,
            token: "token",
            session: stub.session
        )
        self.root = root
        self.stub = stub
        self.client = client
        self.downloads = DownloadsStore(directory: root)
        self.partyDiscovery = PartyDiscoveryStore(client: client)
        resetHandler()
    }

    nonisolated static func feed(_ favoriteId: String) -> String {
        #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[{"id":"\#(favoriteId)","library_id":"lib","title":"Film","favorited":true}],"recently_added":[]}"#
    }

    nonisolated static func activity(_ entries: [(id: String, createdAt: Int)], total: Int? = nil) -> String {
        let items = entries.map {
            #"{"id":"\#($0.id)","event_name":"stream.started","event_data":{},"created_at":\#($0.createdAt)}"#
        }.joined(separator: ",")
        return #"{"items":[\#(items)],"total":\#(total ?? entries.count)}"#
    }

    nonisolated static func download(_ id: String, status: String = "preparing") -> String {
        #"[{"id":"\#(id)","user_id":"u1","media_item_id":"m1","title":"Arrival","status":"\#(status)","tier_name":"720p","container":"mp4","video_codec":"h264","audio_codec":"aac","estimated_bytes":1000,"created_at":1700000000}]"#
    }

    nonisolated static func route(_ request: URLRequest) -> MockURLProtocol.Stub {
        switch request.url?.path {
        case "/api/v1/home":
            return .init(json: feed("base"))
        case "/api/v1/downloads":
            return .init(json: download("d1"))
        case "/api/v1/activity-feed":
            return .init(json: activity([(id: "a1", createdAt: 1000)]))
        case "/api/v1/parties":
            return .init(json: "[]")
        case "/api/v1/me/devices":
            return .init(json: "[]")
        default:
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
    }

    func resetHandler() {
        stub.setHandler { [log] request in
            log.append(request)
            return Self.route(request)
        }
    }

    func setHandler(_ handler: @escaping @Sendable (URLRequest) -> MockURLProtocol.Stub) {
        stub.setHandler { [log] request in
            log.append(request)
            return handler(request)
        }
    }

    func count(_ path: String) -> Int {
        log.requests.filter { $0.url?.path == path }.count
    }

    func loadAll() async {
        await home.load(client: client)
        await downloads.load(client: client)
        await activity.load(client: client)
        await partyDiscovery.refresh(client: client)
        await devices.load(client: client)
    }

    func makeCoordinator(
        refreshesPartyOnLifecycleResume: Bool = true
    ) -> ViewerEventCoordinator {
        let coordinator = ViewerEventCoordinator(
            client: client,
            downloads: downloads,
            home: home,
            activity: activity,
            partyDiscovery: partyDiscovery,
            devices: devices,
            itemEnrichment: itemEnrichment,
            source: source,
            policy: ViewerReconnectPolicy(initialDelay: 0, maxDelay: 0, maxAttempts: 2, maxJitter: 0),
            sleep: { _ in },
            jitter: { 0 },
            isPartyEligible: { [weak self] in self?.partyEligible.value ?? true },
            refreshesPartyOnLifecycleResume: refreshesPartyOnLifecycleResume,
            onUnauthorized: { [weak self] in self?.unauthorizedCalls += 1 }
        )
        self.coordinator = coordinator
        return coordinator
    }

    func startAfterStop() async {
        runTask?.cancel()
        await runTask?.value
        let coordinator = self.coordinator ?? makeCoordinator()
        runTask = Task { await coordinator.run() }
        await source.waitForStreams(2)
        source.open()
        await waitUntil { coordinator.status == .connected }
    }

    func start() async {
        let coordinator = coordinator ?? makeCoordinator()
        runTask = Task { await coordinator.run() }
        await source.waitForStreams(1)
        source.open()
        await waitUntil { coordinator.status == .connected }
    }

    func openReconnect(previousScripts: Int = 1) async {
        source.fail(MarinerError.transport("dropped"))
        await source.waitForStreams(previousScripts + 1)
        source.open()
        await waitUntil { coordinator?.status == .connected }
    }

    func stop() async {
        coordinator?.stop()
        runTask?.cancel()
        await runTask?.value
    }

    func cleanup() {
        coordinator?.stop()
        runTask?.cancel()
        stub.invalidate()
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private func drainMainActor(_ times: Int = 16) async {
    for _ in 0..<times {
        await Task.yield()
    }
}

@Suite("Viewer event coordinator", .timeLimit(.minutes(1)))
@MainActor
struct ViewerEventCoordinatorTests {
    @Test("initial open does not refetch; reconnect open refetches loaded stores")
    func reconnectRefetch() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.loadAll()
        #expect(harness.count("/api/v1/home") == 1)
        #expect(harness.count("/api/v1/downloads") == 1)
        #expect(harness.count("/api/v1/activity-feed") == 1)
        #expect(harness.count("/api/v1/parties") == 1)
        #expect(harness.count("/api/v1/me/devices") == 1)

        await harness.start()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.coordinator?.status == .connected)
        #expect(harness.count("/api/v1/home") == 1)
        #expect(harness.count("/api/v1/downloads") == 1)
        #expect(harness.count("/api/v1/activity-feed") == 1)
        #expect(harness.count("/api/v1/parties") == 1)
        #expect(harness.count("/api/v1/me/devices") == 1)

        await harness.openReconnect()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/home") == 2)
        #expect(harness.count("/api/v1/downloads") == 2)
        #expect(harness.count("/api/v1/activity-feed") == 2)
        #expect(harness.count("/api/v1/parties") == 2)
        #expect(harness.count("/api/v1/me/devices") == 2)
        await harness.stop()
    }

    @Test("reconnect rearms enrichment demand and metadata updates invalidate cached metadata")
    func reconnectRearmsEnrichment() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        harness.itemEnrichment.seed(
            LocalItemMetadata(id: "m1", title: "Cached"),
            client: harness.client
        )
        await harness.loadAll()
        let initialRevision = harness.itemEnrichment.demandRevision
        await harness.start()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.itemEnrichment.demandRevision == initialRevision)
        #expect(harness.itemEnrichment.staleItemCount == 0)

        await harness.openReconnect()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.itemEnrichment.demandRevision > initialRevision)
        #expect(harness.itemEnrichment.staleItemCount == 1)

        harness.source.send(.server("item.metadata_updated"))
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.itemEnrichment.cachedItemCount == 0)
        #expect(harness.itemEnrichment.staleItemCount == 0)
        await harness.stop()
    }

    @Test("scan and library events invalidate stale Home index and local enrichment before refresh")
    func scanEventsInvalidateDerivedMetadata() async throws {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        harness.itemEnrichment.seed(
            LocalItemMetadata(id: "m1", title: "Cached"),
            client: harness.client
        )
        await harness.loadAll()
        #expect(harness.home.localItemMetadata(for: "base")?.displayTitle == "Film")
        let initialRevision = harness.itemEnrichment.demandRevision
        await harness.start()

        let scanBarrier = ResponseBarrier()
        harness.setHandler { request in
            if request.url?.path == "/api/v1/home" {
                return scanBarrier.hold(.init(json: ViewerCoordinatorHarness.feed("fresh")))
            }
            return ViewerCoordinatorHarness.route(request)
        }
        harness.source.send(.server("scan.completed"))
        await scanBarrier.waitForRequest()
        await drainMainActor()
        #expect(harness.home.localItemMetadata(for: "base") == nil)
        #expect(harness.itemEnrichment.cachedItemCount == 0)
        #expect(harness.itemEnrichment.demandRevision > initialRevision)
        scanBarrier.release()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.home.localItemMetadata(for: "fresh")?.displayTitle == "Film")

        harness.itemEnrichment.seed(
            LocalItemMetadata(id: "m2", title: "Cached Again"),
            client: harness.client
        )
        let libraryBarrier = ResponseBarrier()
        harness.setHandler { request in
            if request.url?.path == "/api/v1/home" {
                return libraryBarrier.hold(.init(json: ViewerCoordinatorHarness.feed("rescanned")))
            }
            return ViewerCoordinatorHarness.route(request)
        }
        harness.source.send(.server("library.scanned"))
        await libraryBarrier.waitForRequest()
        await drainMainActor()
        #expect(harness.home.localItemMetadata(for: "fresh") == nil)
        #expect(harness.itemEnrichment.cachedItemCount == 0)
        libraryBarrier.release()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.home.localItemMetadata(for: "rescanned")?.displayTitle == "Film")

        harness.itemEnrichment.seed(
            LocalItemMetadata(id: "m3", title: "Cached Metadata"),
            client: harness.client
        )
        let metadataBarrier = ResponseBarrier()
        harness.setHandler { request in
            if request.url?.path == "/api/v1/home" {
                return metadataBarrier.hold(.init(json: ViewerCoordinatorHarness.feed("metadata")))
            }
            return ViewerCoordinatorHarness.route(request)
        }
        harness.source.send(.server("item.metadata_updated"))
        await metadataBarrier.waitForRequest()
        await drainMainActor()
        #expect(harness.home.localItemMetadata(for: "rescanned") == nil)
        #expect(harness.itemEnrichment.cachedItemCount == 0)
        metadataBarrier.release()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.home.localItemMetadata(for: "metadata")?.displayTitle == "Film")
        await harness.stop()
    }

    @Test("lifecycle resume keeps shell-owned party refresh but in-run reconnect refreshes party")
    func lifecycleResumePartyOwnership() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.loadAll()
        _ = harness.makeCoordinator(refreshesPartyOnLifecycleResume: false)
        await harness.start()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/parties") == 1)

        await harness.stop()
        await harness.startAfterStop()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/home") == 2)
        #expect(harness.count("/api/v1/downloads") == 2)
        #expect(harness.count("/api/v1/activity-feed") == 2)
        #expect(harness.count("/api/v1/me/devices") == 2)
        #expect(harness.count("/api/v1/parties") == 1)

        await harness.openReconnect(previousScripts: 2)
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/parties") == 2)
        await harness.stop()
    }

    @Test("default lifecycle resume still refreshes loaded party discovery")
    func lifecycleResumeDefaultRefreshesParty() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.loadAll()
        await harness.start()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/parties") == 1)

        await harness.stop()
        await harness.startAfterStop()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/parties") == 2)
        await harness.stop()
    }

    @Test("unloaded stores are not loaded by reconnect refetch")
    func reconnectDoesNotLoadUnseenStores() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.start()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.log.requests.isEmpty)

        await harness.openReconnect()
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/downloads") == 1)
        #expect(harness.count("/api/v1/home") == 0)
        #expect(harness.count("/api/v1/activity-feed") == 0)
        #expect(harness.count("/api/v1/parties") == 0)
        #expect(harness.count("/api/v1/me/devices") == 0)
        await harness.stop()
    }

    @Test("download hints coalesce trailing authoritative refreshes")
    func downloadCoalescing() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.loadAll()
        await harness.start()
        let baseline = harness.count("/api/v1/downloads")
        #expect(baseline == 1)

        let barrier = ResponseBarrier()
        let log = harness.log
        harness.setHandler { request in
            if request.url?.path == "/api/v1/downloads" {
                let count = log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count
                if count == 2 {
                    return barrier.hold(.init(json: ViewerCoordinatorHarness.download("d2")))
                }
                return .init(json: ViewerCoordinatorHarness.download("d3"))
            }
            return ViewerCoordinatorHarness.route(request)
        }

        harness.source.send(.downloadUpdated(DownloadUpdatedEvent(downloadId: "d2", status: "preparing")))
        await barrier.waitForRequest()
        harness.source.send(.downloadUpdated(DownloadUpdatedEvent(downloadId: "d2", status: "preparing")))
        harness.source.send(.downloadUpdated(DownloadUpdatedEvent(downloadId: "d2", status: "ready")))
        await drainMainActor()
        barrier.release()
        await harness.coordinator?.waitForPendingRefreshes()

        #expect(harness.count("/api/v1/downloads") == 3)
        #expect(harness.downloads.items.map(\.id) == ["d3"])
        #expect(harness.downloads.errorMessage == nil)
        await harness.stop()
    }

    @Test("download event refresh failures preserve rows and expose the error")
    func downloadFailurePreservesRows() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.loadAll()
        await harness.start()
        #expect(harness.downloads.items.map(\.id) == ["d1"])

        harness.setHandler { request in
            if request.url?.path == "/api/v1/downloads" {
                return .init(status: 422, json: viewerInvalidBody("downloads unavailable"))
            }
            return ViewerCoordinatorHarness.route(request)
        }
        harness.source.send(.downloadUpdated(DownloadUpdatedEvent(downloadId: "d1", status: "preparing")))
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()

        #expect(harness.count("/api/v1/downloads") == 2)
        #expect(harness.downloads.items.map(\.id) == ["d1"])
        #expect(harness.downloads.errorMessage == AppLanguage.strings.errors.requestRejected)
        await harness.stop()
    }

    @Test("home hints coalesce trailing refreshes, skip incomplete enrichment and keep rows")
    func homeCoalescing() async throws {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.loadAll()
        await harness.start()
        #expect(harness.count("/api/v1/home") == 1)

        harness.source.send(.enrichmentProgress(EnrichmentProgressEvent(runComplete: false)))
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/home") == 1)

        let barrier = ResponseBarrier()
        let log = harness.log
        harness.setHandler { request in
            if request.url?.path == "/api/v1/home" {
                let count = log.requests.filter { $0.url?.path == "/api/v1/home" }.count
                if count == 2 {
                    return barrier.hold(.init(json: ViewerCoordinatorHarness.feed("first")))
                }
                return .init(json: ViewerCoordinatorHarness.feed("second"))
            }
            return ViewerCoordinatorHarness.route(request)
        }
        harness.source.send(.server("library.scanned"))
        await barrier.waitForRequest()
        harness.source.send(.server("scan.completed"))
        harness.source.send(.enrichmentProgress(EnrichmentProgressEvent(runComplete: true)))
        await drainMainActor()
        barrier.release()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/home") == 3)

        harness.setHandler { request in
            if request.url?.path == "/api/v1/home" {
                return .init(status: 422, json: viewerInvalidBody("feed failed"))
            }
            return ViewerCoordinatorHarness.route(request)
        }
        harness.source.send(.server("scan.completed"))
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/home") == 4)
        guard case let .loaded(feed) = harness.home.state else {
            Issue.record("expected the loaded feed to survive a failed refresh")
            return
        }
        #expect(feed.favorites.first?.id == "second")
        await harness.stop()
    }

    @Test("activity hints never load before first use and coalesce unread updates")
    func activityCoalescing() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.start()
        harness.source.send(.server("settings.updated"))
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/activity-feed") == 0)
        #expect(!harness.activity.hasLoaded)

        harness.setHandler { request in
            if request.url?.path == "/api/v1/activity-feed" {
                return .init(json: ViewerCoordinatorHarness.activity([(id: "a1", createdAt: 1000)]))
            }
            return ViewerCoordinatorHarness.route(request)
        }
        await harness.activity.load(client: harness.client)
        #expect(harness.activity.unreadCount == 0)
        let baseline = harness.count("/api/v1/activity-feed")
        #expect(baseline == 1)

        let barrier = ResponseBarrier()
        let log = harness.log
        harness.setHandler { request in
            if request.url?.path == "/api/v1/activity-feed" {
                let count = log.requests.filter { $0.url?.path == "/api/v1/activity-feed" }.count
                let payload = ViewerCoordinatorHarness.activity(
                    [(id: "a2", createdAt: 2000), (id: "a1", createdAt: 1000)]
                )
                if count == 2 { return barrier.hold(.init(json: payload)) }
                return .init(json: payload)
            }
            return ViewerCoordinatorHarness.route(request)
        }
        harness.source.send(.server("stream.started"))
        await barrier.waitForRequest()
        harness.source.send(.server("settings.updated"))
        harness.source.send(.server("scan.completed"))
        harness.source.send(.server("backup.created"))
        await drainMainActor()
        barrier.release()
        await harness.coordinator?.waitForPendingRefreshes()

        #expect(harness.count("/api/v1/activity-feed") == 3)
        #expect(harness.activity.unreadCount == 1)
        #expect(harness.activity.entries.map(\.id) == ["a2", "a1"])
        #expect(harness.count("/api/v1/home") == 0)
        await harness.stop()
    }

    @Test("party presence hints refresh only bound loaded eligible discovery")
    func partyCoalescing() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.start()
        harness.source.send(.partyCreated(PartyCreatedEvent(partyId: "p1", state: "lobby")))
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/parties") == 0)

        await harness.partyDiscovery.refresh(client: harness.client)
        #expect(harness.count("/api/v1/parties") == 1)

        harness.partyEligible.value = false
        harness.source.send(.partyEnded(PartyEndedEvent(partyId: "p1", state: "ended")))
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/parties") == 1)

        harness.partyEligible.value = true
        let barrier = ResponseBarrier()
        let log = harness.log
        harness.setHandler { request in
            if request.url?.path == "/api/v1/parties" {
                let count = log.requests.filter { $0.url?.path == "/api/v1/parties" }.count
                if count == 2 {
                    return barrier.hold(.init(json: "[]"))
                }
                return .init(json: "[]")
            }
            return ViewerCoordinatorHarness.route(request)
        }
        harness.source.send(.partyCreated(PartyCreatedEvent(partyId: "p2", state: "lobby")))
        await barrier.waitForRequest()
        harness.source.send(.partyEnded(PartyEndedEvent(partyId: "p2")))
        harness.source.send(.partyEnded(PartyEndedEvent(partyId: "p1")))
        await drainMainActor()
        barrier.release()
        await harness.coordinator?.waitForPendingRefreshes()

        #expect(harness.count("/api/v1/parties") == 3)
        await harness.stop()
    }

    @Test("session.revoked refreshes loaded devices and activity only")
    func sessionRevokedDevices() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.loadAll()
        await harness.start()
        let devicesBaseline = harness.count("/api/v1/me/devices")
        let activityBaseline = harness.count("/api/v1/activity-feed")
        #expect(devicesBaseline == 1)
        #expect(activityBaseline == 1)

        harness.source.send(.server("session.revoked"))
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/me/devices") == 2)
        #expect(harness.count("/api/v1/activity-feed") == 2)
        await harness.stop()
    }

    @Test("an auth expiry during a stream-triggered refresh stops trailing requests")
    func staleAuthStopsRefresh() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        await harness.loadAll()
        await harness.start()
        #expect(harness.count("/api/v1/home") == 1)

        let barrier = ResponseBarrier()
        let log = harness.log
        harness.setHandler { request in
            if request.url?.path == "/api/v1/home" {
                let count = log.requests.filter { $0.url?.path == "/api/v1/home" }.count
                if count == 2 {
                    return barrier.hold(.init(status: 401, json: viewerUnauthorizedJSON))
                }
                return .init(json: ViewerCoordinatorHarness.feed("unexpected"))
            }
            return ViewerCoordinatorHarness.route(request)
        }
        harness.source.send(.server("library.scanned"))
        await barrier.waitForRequest()
        harness.source.send(.server("scan.completed"))
        await drainMainActor()
        barrier.release()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/home") == 2)
        #expect(harness.home.authExpired)

        harness.source.send(.server("library.scanned"))
        await drainMainActor()
        await harness.coordinator?.waitForPendingRefreshes()
        #expect(harness.count("/api/v1/home") == 2)
        await harness.stop()
    }

    @Test("stream 401 stops the coordinator and reports unauthorized once")
    func unauthorizedOnce() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        let coordinator = harness.makeCoordinator()
        let task = Task { await coordinator.run() }
        await harness.source.waitForStreams(1)
        harness.source.fail(MarinerError.unauthorized)
        await task.value
        #expect(harness.unauthorizedCalls == 1)
        #expect(coordinator.status == .unauthorized)
        #expect(harness.source.streamCount == 1)
        coordinator.stop()
        #expect(harness.unauthorizedCalls == 1)
        #expect(harness.log.requests.isEmpty)
    }

    @Test("concurrent run calls share one connection and stop prevents reconnection")
    func singleLifecycle() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        let coordinator = harness.makeCoordinator()
        let task = Task { await coordinator.run() }
        await harness.source.waitForStreams(1)
        harness.source.open()
        await waitUntil { coordinator.status == .connected }
        let duplicate = Task { await coordinator.run() }
        await drainMainActor()
        #expect(harness.source.streamCount == 1)

        harness.source.fail(MarinerError.transport("dropped"))
        await drainMainActor()
        await harness.source.waitForStreams(2)
        harness.source.open()
        await waitUntil { coordinator.status == .connected }
        coordinator.stop()
        task.cancel()
        await task.value
        await duplicate.value
        #expect(coordinator.status == .idle)
        let streamCount = harness.source.streamCount
        await drainMainActor()
        #expect(harness.source.streamCount == streamCount)
    }

    @Test("start is idempotent and a fast stop-start reopens after the prior loop unwinds")
    func startStopLifecycle() async {
        let harness = ViewerCoordinatorHarness()
        defer { harness.cleanup() }
        let coordinator = harness.makeCoordinator()
        coordinator.start()
        coordinator.start()
        await harness.source.waitForStreams(1)
        harness.source.open()
        await waitUntil { coordinator.status == .connected }
        #expect(harness.source.streamCount == 1)
        #expect(coordinator.isActive)

        coordinator.stop()
        coordinator.start()
        await harness.source.waitForStreams(2)
        harness.source.open()
        await waitUntil { coordinator.status == .connected }
        #expect(harness.source.streamCount == 2)
        #expect(harness.source.terminationCount >= 1)
        coordinator.stop()
        await drainMainActor()
        #expect(!coordinator.isActive)
    }
}

@Suite("Viewer refresh store hooks", .timeLimit(.minutes(1)))
@MainActor
struct ViewerRefreshStoreHookTests {
    @Test("DownloadsStore refreshIfActive runs one follow-up after an in-flight refresh")
    func downloadsTrailingRefresh() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let payload = ViewerCoordinatorHarness.download("d1")
        let stub = StubSession { request in
            log.append(request)
            let count = log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count
            if count == 2 { return barrier.hold(.init(json: payload)) }
            return .init(json: payload)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797")),
            token: "token",
            session: stub.session
        )
        let store = DownloadsStore(directory: root)
        await store.load(client: client)
        #expect(store.items.map(\.id) == ["d1"])

        let inFlight = Task { await store.refresh(client: client) }
        await barrier.waitForRequest()
        let eventTask = Task { await store.refreshIfActive(client: client) }
        await drainMainActor()
        barrier.release()
        await inFlight.value
        await eventTask.value

        let downloads = log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count
        #expect(downloads == 3)
        #expect(store.items.map(\.id) == ["d1"])
        #expect(store.errorMessage == nil)
    }

    @Test("Home, Activity, PartyDiscovery and Devices hooks skip unseen stores")
    func unseenStoreHooks() async {
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/parties" { return .init(json: "[]") }
            return ViewerCoordinatorHarness.route(request)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: URL(string: "http://mariner.test:7797")!,
            token: "token",
            session: stub.session
        )
        let home = HomeStore()
        await home.refreshIfLoaded(client: client)
        let activity = ActivityStore()
        await activity.refreshIfLoaded(client: client)
        let devices = DevicesStore()
        await devices.refreshIfLoaded(client: client)
        let parties = PartyDiscoveryStore(client: client)
        await parties.refreshIfLoaded(client: client)
        #expect(!activity.hasLoaded)
        #expect(!devices.hasLoaded)
        #expect(!parties.hasLoaded)

        await home.load(client: client)
        #expect(home.authExpired == false)
        if case .loaded = home.state {
            // expected
        } else {
            Issue.record("expected loaded Home feed")
        }
        await activity.load(client: client)
        #expect(activity.hasLoaded)
        await devices.load(client: client)
        #expect(devices.hasLoaded)
        await parties.refresh(client: client)
        #expect(parties.hasLoaded)
    }
}
