import Foundation
import Observation

/// Account-scoped, demand-driven exact-ID metadata enrichment for local
/// downloads and local-only Continue Watching entries. It fetches only the
/// item IDs visible demand asks for, projects the response to compact card
/// metadata, bounds retained and stale entries and concurrent requests, dedupes
/// in-flight work with shared cancellation, expires negative suppression with
/// one-shot timers, and fences every publication by session namespace,
/// generation and invalidation. A current-session 401 fails closed, clears all
/// cached successes and notifies the session owner through one callback.
@MainActor
@Observable
public final class LocalItemEnrichmentStore {
    struct Policy: Sendable, Equatable {
        var maxRetainedItems: Int
        var maxStaleItems: Int
        var negativeTTL: Duration
        var staleTTL: Duration

        init(
            maxRetainedItems: Int = 128,
            maxStaleItems: Int = 32,
            negativeTTL: Duration = .seconds(30),
            staleTTL: Duration = .seconds(60)
        ) {
            self.maxRetainedItems = max(1, maxRetainedItems)
            self.maxStaleItems = max(1, maxStaleItems)
            self.negativeTTL = max(.zero, negativeTTL)
            self.staleTTL = max(.zero, staleTTL)
        }

        static let standard = Policy()
    }

    /// Maximum network requests in flight at once.
    static let maxConcurrentFetches = 3

    /// Observable positive metadata, keyed by the exact requested ID.
    private(set) var items: [String: LocalItemMetadata] = [:]
    /// Observable negative suppression, cleared by refresh or expiry.
    private(set) var unavailableIDs: Set<String> = []
    /// Advances whenever visible demand should re-evaluate: explicit refresh,
    /// recovery, negative/stale expiry or access/metadata invalidation.
    public private(set) var demandRevision: UInt64 = 0
    /// Terminal for a session-owned store, like `DownloadsStore`.
    public private(set) var isInvalidated = false
    /// Fail-closed state after a current-session 401 until SessionStore retires
    /// this store.
    private(set) var isSessionRejected = false

    public var isUsable: Bool {
        !isInvalidated && !isSessionRejected
    }

    var cachedItemCount: Int { items.count }
    var staleItemCount: Int { staleIDs.count }
    var queuedRequestCount: Int { queue.count }
    var activeRequestCount: Int { running.count }

    private var namespace: UUID?
    @ObservationIgnored var onUnauthorized: (@MainActor (UUID) -> Void)?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private let policy: Policy
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var staleIDs: Set<String> = []
    @ObservationIgnored private var accessOrder: [String] = []
    @ObservationIgnored private var negativeOrder: [String] = []
    @ObservationIgnored private var jobs: [String: EnrichmentJob] = [:]
    @ObservationIgnored private var queue: [EnrichmentJob] = []
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var negativeExpiryTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var staleExpiryTasks: [String: Task<Void, Never>] = [:]

    private enum FetchOutcome: Sendable {
        case success(LocalItemMetadata)
        case unavailable
        case invalidIdentity
        case unauthorized
        case transient
        case cancelled
    }

    @MainActor
    private final class EnrichmentWaiter {
        let id = UUID()
        var continuation: CheckedContinuation<LocalItemMetadata?, Never>?
        var finished = false

        func resume(_ value: LocalItemMetadata?) {
            guard !finished else { return }
            finished = true
            let pending = continuation
            continuation = nil
            pending?.resume(returning: value)
        }
    }

    @MainActor
    private final class EnrichmentJob {
        let id: String
        let client: MarinerClient
        var waiters: [UUID: EnrichmentWaiter] = [:]
        var task: Task<Void, Never>?
        var token: UUID?
        var isCancelled = false

        init(id: String, client: MarinerClient) {
            self.id = id
            self.client = client
        }
    }

    public convenience init() {
        self.init(namespace: nil)
    }

    public convenience init(namespace: UUID) {
        self.init(namespace: Optional(namespace))
    }

    init(
        namespace: UUID?,
        policy: Policy = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.namespace = namespace
        self.policy = policy
        self.sleep = sleep
    }

    isolated deinit {
        invalidate()
    }

    // MARK: - Reads

    /// Exact-ID display lookup used by local cards, Downloads rows and
    /// preparation surfaces. A verified cached success wins; active negative
    /// suppression fails closed even when a feed fallback exists; otherwise the
    /// current-session feed fallback may render while demand verifies it.
    public func metadata(
        for itemID: String,
        fallback: LocalItemMetadata? = nil
    ) -> LocalItemMetadata? {
        guard isUsable, !itemID.isEmpty else { return nil }
        if unavailableIDs.contains(itemID) { return nil }
        if let item = items[itemID], item.id == itemID {
            touch(itemID)
            return item
        }
        guard let fallback, fallback.id == itemID else { return nil }
        return fallback
    }

    // MARK: - Demand-driven enrichment

    /// Requests exact-ID metadata for one visible card, row or preparation
    /// surface. Cached fresh entries return immediately; in-flight requests are
    /// shared; bounded concurrency applies across every caller of this store.
    @discardableResult
    public func demand(itemID: String, client: MarinerClient) async -> LocalItemMetadata? {
        guard !itemID.isEmpty, isUsable, !Task.isCancelled else { return nil }
        bindIfNeeded(to: client)
        guard namespace == client.cacheNamespace, isUsable else { return nil }
        if unavailableIDs.contains(itemID) { return nil }
        if let cached = items[itemID], cached.id == itemID,
           !staleIDs.contains(itemID) {
            touch(itemID)
            return cached
        }

        let job: EnrichmentJob
        if let existing = jobs[itemID] {
            job = existing
        } else {
            let created = EnrichmentJob(id: itemID, client: client)
            jobs[itemID] = created
            job = created
            if running.count < Self.maxConcurrentFetches {
                start(created)
            } else {
                queue.append(created)
            }
        }
        let waiter = EnrichmentWaiter()
        job.waiters[waiter.id] = waiter
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.continuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self, weak job] in
                guard let self, let job else { return }
                self.cancel(waiter: waiter, in: job)
            }
        }
    }

    /// Seeds compact metadata from an exact item response already loaded in the
    /// current session (item detail or download options) to avoid a redundant
    /// exact-ID request.
    public func seed(_ item: MediaItem, client: MarinerClient) {
        seed(LocalItemMetadata(item: item), client: client)
    }

    public func seed(_ metadata: LocalItemMetadata, client: MarinerClient) {
        guard !metadata.id.isEmpty, isUsable else { return }
        bindIfNeeded(to: client)
        guard namespace == client.cacheNamespace, isUsable else { return }
        store(metadata)
    }

    /// Rearms visible demand after explicit refresh, foreground, reconnect or
    /// Home/Downloads recovery: active negative entries clear, cached positives
    /// become bounded stale entries and visible demand tasks re-evaluate. No
    /// network request starts here; hidden demand stays idle.
    public func refresh(client: MarinerClient) {
        guard isUsable else { return }
        bindIfNeeded(to: client)
        guard namespace == client.cacheNamespace, isUsable else { return }
        clearNegatives()
        markAllItemsStale()
        demandRevision &+= 1
    }

    /// Clears all cached successes, negative entries and in-flight work after
    /// an access or localized-metadata change (profile restriction, PIN
    /// unlock, language change, metadata invalidation). Visible demand rearms.
    public func invalidateCache(for client: MarinerClient) {
        guard isUsable else { return }
        bindIfNeeded(to: client)
        guard namespace == client.cacheNamespace, isUsable else { return }
        resetCacheState()
    }

    public func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        resetCacheState()
        namespace = nil
    }

    // MARK: - Scheduler

    private func bindIfNeeded(to client: MarinerClient) {
        guard namespace != client.cacheNamespace else { return }
        resetCacheState()
        namespace = client.cacheNamespace
    }

    private func resetCacheState() {
        generation &+= 1
        demandRevision &+= 1
        cancelJobsAndTimers()
        items.removeAll()
        unavailableIDs.removeAll()
        staleIDs.removeAll()
        accessOrder.removeAll()
        negativeOrder.removeAll()
    }

    private func rejectSession() {
        guard !isSessionRejected else { return }
        isSessionRejected = true
        generation &+= 1
        demandRevision &+= 1
        cancelJobsAndTimers()
        items.removeAll()
        unavailableIDs.removeAll()
        staleIDs.removeAll()
        accessOrder.removeAll()
        negativeOrder.removeAll()
        if let namespace {
            onUnauthorized?(namespace)
        }
    }

    private func cancelJobsAndTimers() {
        let activeJobs = Array(jobs.values)
        jobs.removeAll()
        queue.removeAll()
        for job in activeJobs {
            job.isCancelled = true
            let waiters = Array(job.waiters.values)
            job.waiters.removeAll()
            job.task?.cancel()
            for waiter in waiters { waiter.resume(nil) }
        }
        for task in running.values { task.cancel() }
        cancelAllTimers()
    }

    private func cancelAllTimers() {
        for task in negativeExpiryTasks.values { task.cancel() }
        for task in staleExpiryTasks.values { task.cancel() }
        negativeExpiryTasks.removeAll()
        staleExpiryTasks.removeAll()
    }

    private func start(_ job: EnrichmentJob) {
        let token = UUID()
        let client = job.client
        let itemID = job.id
        let generation = self.generation
        let namespace = self.namespace
        job.token = token
        let task = Task { @MainActor [weak self] in
            let outcome = await Self.fetch(itemID: itemID, client: client)
            self?.finish(
                job: job,
                token: token,
                outcome: outcome,
                generation: generation,
                namespace: namespace
            )
        }
        job.task = task
        running[token] = task
    }

    private func finish(
        job: EnrichmentJob,
        token: UUID,
        outcome: FetchOutcome,
        generation: UInt64,
        namespace: UUID?
    ) {
        running.removeValue(forKey: token)
        job.task = nil
        job.token = nil
        if jobs[job.id] === job {
            jobs[job.id] = nil
        }
        let current = !job.isCancelled
            && !isInvalidated
            && !isSessionRejected
            && self.generation == generation
            && self.namespace == namespace
        var resolution = current ? items[job.id] : nil
        if current {
            switch outcome {
            case let .success(metadata):
                if metadata.id == job.id {
                    store(metadata)
                    resolution = metadata
                } else {
                    markUnavailable(job.id)
                    resolution = nil
                }
            case .unavailable, .invalidIdentity:
                markUnavailable(job.id)
                resolution = nil
            case .unauthorized:
                resolution = nil
            case .transient:
                break
            case .cancelled:
                resolution = nil
            }
        }
        if current, case .unauthorized = outcome {
            let waiters = Array(job.waiters.values)
            job.waiters.removeAll()
            for waiter in waiters { waiter.resume(nil) }
            rejectSession()
            pump()
            return
        }
        let waiters = Array(job.waiters.values)
        job.waiters.removeAll()
        for waiter in waiters { waiter.resume(resolution) }
        pump()
    }

    private func pump() {
        guard isUsable else { return }
        while running.count < Self.maxConcurrentFetches, !queue.isEmpty {
            let next = queue.removeFirst()
            guard !next.isCancelled, jobs[next.id] === next else { continue }
            start(next)
        }
    }

    private func cancel(waiter: EnrichmentWaiter, in job: EnrichmentJob) {
        waiter.resume(nil)
        guard job.waiters.removeValue(forKey: waiter.id) != nil,
              job.waiters.isEmpty,
              jobs[job.id] === job
        else { return }
        job.isCancelled = true
        jobs[job.id] = nil
        if let task = job.task {
            if let token = job.token {
                running.removeValue(forKey: token)
                job.token = nil
            }
            job.task = nil
            task.cancel()
            pump()
        } else {
            queue.removeAll { $0 === job }
        }
    }

    private nonisolated static func fetch(
        itemID: String,
        client: MarinerClient
    ) async -> FetchOutcome {
        guard !Task.isCancelled else { return .cancelled }
        do {
            let item = try await client.item(id: itemID)
            guard !Task.isCancelled else { return .cancelled }
            guard item.id == itemID else { return .invalidIdentity }
            return .success(LocalItemMetadata(item: item))
        } catch is CancellationError {
            return .cancelled
        } catch let error as URLError where error.code == .cancelled {
            return .cancelled
        } catch let error as MarinerError {
            switch error {
            case .unauthorized:
                return .unauthorized
            case let .server(status, _, _)
                where status == 400 || status == 403 || status == 404 || status == 422:
                return .unavailable
            default:
                return .transient
            }
        } catch {
            return .transient
        }
    }

    // MARK: - Bounded positive, stale and negative state

    private func store(_ metadata: LocalItemMetadata) {
        items[metadata.id] = metadata
        clearNegative(metadata.id)
        clearStale(metadata.id)
        touch(metadata.id)
        while items.count > policy.maxRetainedItems, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            if oldest != metadata.id {
                removeItem(oldest)
            }
        }
    }

    private func removeItem(_ itemID: String) {
        items.removeValue(forKey: itemID)
        staleIDs.remove(itemID)
        accessOrder.removeAll { $0 == itemID }
        cancelStaleTimer(itemID)
    }

    private func touch(_ itemID: String) {
        accessOrder.removeAll { $0 == itemID }
        accessOrder.append(itemID)
    }

    private func markAllItemsStale() {
        let ordered = accessOrder.filter { items[$0] != nil }
        let keepIDs = Set(ordered.suffix(min(ordered.count, policy.maxStaleItems)))
        for itemID in Array(items.keys) where !keepIDs.contains(itemID) {
            removeItem(itemID)
        }
        for itemID in items.keys.sorted() {
            markStale(itemID)
        }
    }

    private func markStale(_ itemID: String) {
        guard items[itemID] != nil else { return }
        staleIDs.insert(itemID)
        cancelStaleTimer(itemID)
        let generation = self.generation
        let namespace = self.namespace
        let sleep = self.sleep
        let duration = policy.staleTTL
        staleExpiryTasks[itemID] = Task { @MainActor [weak self] in
            do {
                try await sleep(duration)
            } catch {
                return
            }
            guard let self else { return }
            self.expireStale(itemID, generation: generation, namespace: namespace)
        }
    }

    private func clearStale(_ itemID: String) {
        staleIDs.remove(itemID)
        cancelStaleTimer(itemID)
    }

    private func cancelStaleTimer(_ itemID: String) {
        staleExpiryTasks.removeValue(forKey: itemID)?.cancel()
    }

    private func expireStale(_ itemID: String, generation: UInt64, namespace: UUID?) {
        guard isUsable, self.generation == generation,
              self.namespace == namespace,
              staleIDs.remove(itemID) != nil
        else { return }
        staleExpiryTasks.removeValue(forKey: itemID)
        items.removeValue(forKey: itemID)
        accessOrder.removeAll { $0 == itemID }
        demandRevision &+= 1
    }

    private func markUnavailable(_ itemID: String) {
        removeItem(itemID)
        if !unavailableIDs.contains(itemID) {
            negativeOrder.removeAll { $0 == itemID }
            negativeOrder.append(itemID)
        }
        unavailableIDs.insert(itemID)
        boundNegativeState()
        scheduleNegativeExpiry(itemID)
    }

    private func clearNegatives() {
        for task in negativeExpiryTasks.values { task.cancel() }
        negativeExpiryTasks.removeAll()
        unavailableIDs.removeAll()
        negativeOrder.removeAll()
    }

    private func clearNegative(_ itemID: String) {
        guard unavailableIDs.remove(itemID) != nil else { return }
        negativeOrder.removeAll { $0 == itemID }
        negativeExpiryTasks.removeValue(forKey: itemID)?.cancel()
    }

    private func boundNegativeState() {
        while unavailableIDs.count > policy.maxRetainedItems, let oldest = negativeOrder.first {
            negativeOrder.removeFirst()
            unavailableIDs.remove(oldest)
            negativeExpiryTasks.removeValue(forKey: oldest)?.cancel()
        }
    }

    private func scheduleNegativeExpiry(_ itemID: String) {
        negativeExpiryTasks.removeValue(forKey: itemID)?.cancel()
        let generation = self.generation
        let namespace = self.namespace
        let sleep = self.sleep
        let duration = policy.negativeTTL
        negativeExpiryTasks[itemID] = Task { @MainActor [weak self] in
            do {
                try await sleep(duration)
            } catch {
                return
            }
            guard let self else { return }
            self.expireNegative(itemID, generation: generation, namespace: namespace)
        }
    }

    private func expireNegative(_ itemID: String, generation: UInt64, namespace: UUID?) {
        guard isUsable, self.generation == generation,
              self.namespace == namespace,
              unavailableIDs.remove(itemID) != nil
        else { return }
        negativeOrder.removeAll { $0 == itemID }
        negativeExpiryTasks.removeValue(forKey: itemID)
        demandRevision &+= 1
    }
}
