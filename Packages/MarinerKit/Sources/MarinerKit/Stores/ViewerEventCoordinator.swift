import Foundation

/// Serializes requests per subscriber with one trailing follow-up. An event
/// that arrives while a refresh is in flight schedules at most one additional
/// run after the current one finishes, so bursts never become request storms.
@MainActor
final class ViewerTrailingRefresh {
    private var pending = false
    private var running = false
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var operation: (@MainActor () async -> Void)?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isIdle: Bool { !running && !pending }

    func request(_ operation: @escaping @MainActor () async -> Void) {
        self.operation = operation
        pending = true
        guard !running else { return }
        start()
    }

    private func start() {
        running = true
        generation &+= 1
        let current = generation
        task = Task { @MainActor [weak self] in
            while let self, self.generation == current, self.pending {
                self.pending = false
                if Task.isCancelled { break }
                let operation = self.operation
                await operation?()
            }
            guard let self, self.generation == current else { return }
            self.running = false
            self.task = nil
            if self.pending, !Task.isCancelled {
                self.start()
            } else {
                self.resumeWaiters()
            }
        }
    }

    func cancel() {
        pending = false
        operation = nil
        running = false
        generation &+= 1
        task?.cancel()
        task = nil
        resumeWaiters()
    }

    func waitUntilIdle() async {
        guard running || pending else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func resumeWaiters() {
        guard !waiters.isEmpty else { return }
        let waiting = waiters
        waiters.removeAll()
        for continuation in waiting {
            continuation.resume()
        }
    }
}

/// Routes viewer-stream invalidation hints to the shared stores and owns the
/// one active connection lifecycle for a signed-in shell. The coordinator is
/// created per account shell; stopping it cancels the stream and all pending
/// refreshes so a rebound or signed-out session cannot receive stale writes.
@MainActor
public final class ViewerEventCoordinator {
    private let client: MarinerClient
    private let downloads: DownloadsStore
    private let home: HomeStore
    private let activity: ActivityStore
    private let partyDiscovery: PartyDiscoveryStore
    private let devices: DevicesStore
    private let itemEnrichment: LocalItemEnrichmentStore?
    private let source: any ViewerEventSource
    private let policy: ViewerReconnectPolicy
    private let sleep: ViewerEventStream.Sleeper
    private let jitter: @MainActor () -> Double
    private let onUnauthorized: @MainActor () -> Void
    private let isPartyEligible: @MainActor () -> Bool
    private let refreshesPartyOnLifecycleResume: Bool

    public private(set) var status: ViewerStreamStatus = .idle
    public var isUnavailable: Bool { status == .unavailable }

    private let downloadsRefresh = ViewerTrailingRefresh()
    private let homeRefresh = ViewerTrailingRefresh()
    private let activityRefresh = ViewerTrailingRefresh()
    private let partyRefresh = ViewerTrailingRefresh()
    private let devicesRefresh = ViewerTrailingRefresh()
    private var stream: ViewerEventStream?
    private var runTask: Task<Void, Never>?
    private var hasOpenedOnce = false
    private var hasOpenedInCurrentRun = false
    private var reportedUnauthorized = false
    private var stopped = true
    private var runID: UInt64 = 0

    public init(
        client: MarinerClient,
        downloads: DownloadsStore,
        home: HomeStore,
        activity: ActivityStore,
        partyDiscovery: PartyDiscoveryStore,
        devices: DevicesStore,
        itemEnrichment: LocalItemEnrichmentStore? = nil,
        source: (any ViewerEventSource)? = nil,
        policy: ViewerReconnectPolicy = .standard,
        sleep: @escaping ViewerEventStream.Sleeper = { delay in
            try await Task.sleep(for: .seconds(delay))
        },
        jitter: @escaping @MainActor () -> Double = { Double.random(in: 0..<0.25) },
        isPartyEligible: @escaping @MainActor () -> Bool = { true },
        refreshesPartyOnLifecycleResume: Bool = true,
        onUnauthorized: @escaping @MainActor () -> Void = {}
    ) {
        self.client = client
        self.downloads = downloads
        self.home = home
        self.activity = activity
        self.partyDiscovery = partyDiscovery
        self.devices = devices
        self.itemEnrichment = itemEnrichment
        self.source = source ?? ClientViewerEventSource(client: client)
        self.policy = policy
        self.sleep = sleep
        self.jitter = jitter
        self.isPartyEligible = isPartyEligible
        self.refreshesPartyOnLifecycleResume = refreshesPartyOnLifecycleResume
        self.onUnauthorized = onUnauthorized
    }

    /// Whether a lifecycle task is active. A second `start()` while active is
    /// a no-op, so the app never holds two viewer connections.
    public var isActive: Bool { runTask != nil && !stopped }

    /// Starts the stream lifecycle. Calling `start()` while already active
    /// reuses the existing connection. If a previous run is still unwinding
    /// after `stop()`, the new run waits for it before opening, so two
    /// connections can never overlap during a fast foreground transition.
    public func start() {
        guard !isActive else { return }
        stopped = false
        hasOpenedInCurrentRun = false
        runID &+= 1
        let id = runID
        let previous = runTask
        status = .idle
        runTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.runID == id, !self.stopped else { return }
            await self.executeRun(runID: id)
            if self.runID == id {
                self.runTask = nil
            }
        }
    }

    /// Runs the stream until stopped, unauthorized or the reconnect budget is
    /// exhausted. Concurrent callers share the active lifecycle; cancelling
    /// the awaiting task stops that lifecycle.
    public func run() async {
        start()
        let id = runID
        await withTaskCancellationHandler {
            await runTask?.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.runID == id else { return }
                self.stop()
            }
        }
    }

    private func executeRun(runID id: UInt64) async {
        let stream = ViewerEventStream(
            source: source,
            policy: policy,
            sleep: sleep,
            jitter: jitter,
            onOpen: { [weak self] in self?.handleOpen(runID: id) },
            onEvent: { [weak self] event in self?.handleEvent(event, runID: id) },
            onStatusChange: { [weak self] status in
                guard let self, self.runID == id else { return }
                self.status = status
            },
            onUnauthorized: { [weak self] in self?.handleUnauthorized(runID: id) },
            onUnavailable: { [weak self] in self?.handleUnavailable(runID: id) }
        )
        self.stream = stream
        await stream.run()
        guard self.runID == id else { return }
        if self.stream === stream { self.stream = nil }
        if stopped || Task.isCancelled {
            cancelRefreshes()
            status = .idle
        } else if reportedUnauthorized {
            cancelRefreshes()
        }
    }

    /// Stops the active connection and cancels queued refreshes. The
    /// coordinator can be started again by a later active lifecycle.
    public func stop() {
        stopped = true
        stream?.stop()
        cancelRefreshes()
        if status != .unavailable && status != .unauthorized {
            status = .idle
        }
    }

    /// Test seam: waits until every queued trailing refresh has finished.
    func waitForPendingRefreshes() async {
        await downloadsRefresh.waitUntilIdle()
        await homeRefresh.waitUntilIdle()
        await activityRefresh.waitUntilIdle()
        await partyRefresh.waitUntilIdle()
        await devicesRefresh.waitUntilIdle()
    }

    private var canRefresh: Bool {
        !stopped && !reportedUnauthorized && !Task.isCancelled
    }

    private func handleOpen(runID: UInt64) {
        guard runID == self.runID, !stopped, !reportedUnauthorized else { return }
        let reconnected = hasOpenedOnce
        let reopenedInSameRun = hasOpenedInCurrentRun
        hasOpenedOnce = true
        hasOpenedInCurrentRun = true
        guard reconnected else { return }
        // A reopen after stop/start is a new foreground lifecycle. The shell
        // can own its party refresh while in-run stream reconnects keep
        // refreshing loaded discovery.
        refreshForReconnect(includeParty: reopenedInSameRun || refreshesPartyOnLifecycleResume)
    }

    private func handleEvent(_ event: ViewerEvent, runID: UInt64) {
        guard runID == self.runID, !stopped, !reportedUnauthorized else { return }
        switch event {
        case .downloadUpdated:
            requestDownloadsRefresh()
        case .partyCreated, .partyEnded:
            requestPartyRefresh()
        case let .enrichmentProgress(payload):
            if payload.runComplete {
                requestHomeRefresh()
            }
        case .streamError:
            break
        case let .server(name):
            if name == "scan.completed" || name == "library.scanned" {
                home.invalidateLocalItemMetadata()
                itemEnrichment?.invalidateCache(for: client)
                requestHomeRefresh()
            }
            if name == "item.metadata_updated" {
                home.invalidateLocalItemMetadata()
                itemEnrichment?.invalidateCache(for: client)
                requestHomeRefresh()
            }
            if ViewerEvent.activityRefreshNames.contains(name) {
                requestActivityRefresh()
            }
            if name == "session.revoked" {
                requestDevicesRefresh()
            }
        }
    }

    private func handleUnauthorized(runID: UInt64) {
        guard runID == self.runID, !reportedUnauthorized else { return }
        reportedUnauthorized = true
        status = .unauthorized
        cancelRefreshes()
        onUnauthorized()
    }

    private func handleUnavailable(runID: UInt64) {
        guard runID == self.runID else { return }
        status = .unavailable
    }

    private func refreshForReconnect(includeParty: Bool = true) {
        guard canRefresh, !Task.isCancelled else { return }
        itemEnrichment?.refresh(client: client)
        requestDownloadsRefresh()
        requestHomeRefresh()
        requestActivityRefresh()
        if includeParty { requestPartyRefresh() }
        requestDevicesRefresh()
    }

    private func requestDownloadsRefresh() {
        guard canRefresh, !downloads.isInvalidated, !downloads.authExpired else { return }
        downloadsRefresh.request { [weak self] in
            guard let self, self.canRefresh,
                  !self.downloads.isInvalidated, !self.downloads.authExpired
            else { return }
            await self.downloads.refreshIfActive(client: self.client)
        }
    }

    private func requestHomeRefresh() {
        guard canRefresh, !home.authExpired else { return }
        homeRefresh.request { [weak self] in
            guard let self, self.canRefresh, !self.home.authExpired else { return }
            await self.home.refreshIfLoaded(client: self.client)
        }
    }

    private func requestActivityRefresh() {
        guard canRefresh, activity.hasLoaded, !activity.authExpired else { return }
        activityRefresh.request { [weak self] in
            guard let self, self.canRefresh,
                  self.activity.hasLoaded, !self.activity.authExpired
            else { return }
            await self.activity.refreshIfLoaded(client: self.client)
        }
    }

    private func requestPartyRefresh() {
        guard canRefresh, partyDiscovery.hasLoaded, !partyDiscovery.authExpired,
              isPartyEligible()
        else { return }
        partyRefresh.request { [weak self] in
            guard let self, self.canRefresh,
                  self.partyDiscovery.hasLoaded, !self.partyDiscovery.authExpired,
                  self.isPartyEligible()
            else { return }
            await self.partyDiscovery.refreshIfLoaded(client: self.client)
        }
    }

    private func requestDevicesRefresh() {
        guard canRefresh, devices.hasLoaded, !devices.authExpired else { return }
        devicesRefresh.request { [weak self] in
            guard let self, self.canRefresh,
                  self.devices.hasLoaded, !self.devices.authExpired
            else { return }
            await self.devices.refreshIfLoaded(client: self.client)
        }
    }

    private func cancelRefreshes() {
        downloadsRefresh.cancel()
        homeRefresh.cancel()
        activityRefresh.cancel()
        partyRefresh.cancel()
        devicesRefresh.cancel()
    }
}
