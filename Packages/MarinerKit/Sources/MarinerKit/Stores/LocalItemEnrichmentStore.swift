import Foundation
import Observation

/// Account-scoped, demand-driven exact-ID metadata enrichment for local
/// downloads and local-only Continue Watching entries. It fetches only the
/// item IDs visible cards and rows ask for, projects the response to compact
/// card metadata, bounds retained entries and concurrent requests, dedupes
/// in-flight work with shared cancellation, and fences every publication by
/// session namespace, generation and invalidation.
@MainActor
@Observable
public final class LocalItemEnrichmentStore {
    /// Maximum network requests in flight at once.
    static let maxConcurrentFetches = 3
    static let defaultMaxRetainedItems = 128
    static let defaultNegativeTTL: Duration = .seconds(30)

    /// Successful compact metadata keyed by the exact requested item ID.
    public private(set) var items: [String: LocalItemMetadata] = [:]
    /// Set when an enrichment request returns 401 for the bound session.
    public private(set) var authExpired = false
    /// Advances on explicit refresh so visible cards and rows can rerun their
    /// demand tasks without bulk loading every saved title.
    public private(set) var refreshRevision: UInt64 = 0
    /// Terminal for a session-owned store, like `DownloadsStore`.
    public private(set) var isInvalidated = false

    private var namespace: UUID?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private let maxRetainedItems: Int
    @ObservationIgnored private let negativeTTL: Duration
    @ObservationIgnored private let clock: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private var negative: [String: NegativeEntry] = [:]
    @ObservationIgnored private var staleIDs: Set<String> = []
    @ObservationIgnored private var accessOrder: [String] = []
    @ObservationIgnored private var jobs: [String: EnrichmentJob] = [:]
    @ObservationIgnored private var queue: [EnrichmentJob] = []
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]

    private struct NegativeEntry {
        let expiresAt: ContinuousClock.Instant
    }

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
        maxRetainedItems: Int = LocalItemEnrichmentStore.defaultMaxRetainedItems,
        negativeTTL: Duration = LocalItemEnrichmentStore.defaultNegativeTTL,
        clock: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.namespace = namespace
        self.maxRetainedItems = max(1, maxRetainedItems)
        self.negativeTTL = negativeTTL
        self.clock = clock
    }

    // MARK: - Reads

    /// Exact-ID lookup. Returns only a server-derived metadata projection for
    /// the same identity; never a fabricated record.
    public func item(for itemID: String) -> LocalItemMetadata? {
        guard !isInvalidated, !itemID.isEmpty,
              let item = items[itemID], item.id == itemID
        else { return nil }
        touch(itemID)
        return item
    }

    /// True while a recent denied/missing response suppresses a repeat fetch.
    public func isMetadataUnavailable(for itemID: String) -> Bool {
        guard !isInvalidated else { return false }
        pruneExpiredNegatives()
        return negative[itemID] != nil
    }

    // MARK: - Demand-driven enrichment

    /// Requests exact-ID metadata for one visible card or row. Cached fresh
    /// entries return immediately; in-flight requests are shared; bounded
    /// concurrency applies across every caller of this store.
    @discardableResult
    public func enrich(itemID: String, client: MarinerClient) async -> LocalItemMetadata? {
        guard !itemID.isEmpty, !isInvalidated, !Task.isCancelled else { return nil }
        bindIfNeeded(to: client)
        guard namespace == client.cacheNamespace else { return nil }
        pruneExpiredNegatives()
        if items[itemID] != nil {
            if !staleIDs.contains(itemID) {
                touch(itemID)
                return items[itemID]
            }
        } else if negative[itemID] != nil {
            return nil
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

    /// Seeds compact metadata already present in the current session (for
    /// example from a loaded Home feed or a detail response) to avoid a
    /// redundant exact-ID request.
    public func seed(_ item: MediaItem, client: MarinerClient) {
        seed(LocalItemMetadata(item: item), client: client)
    }

    public func seed(_ metadata: LocalItemMetadata, client: MarinerClient) {
        guard !metadata.id.isEmpty, !isInvalidated else { return }
        bindIfNeeded(to: client)
        guard namespace == client.cacheNamespace else { return }
        store(metadata)
    }

    /// Reuses matching media items already present in the current Home feed
    /// for the exact requested IDs without retaining the rest of the feed.
    public func seed(
        feed: HomeResponse,
        matching itemIDs: [String],
        client: MarinerClient
    ) {
        guard !isInvalidated, !itemIDs.isEmpty else { return }
        bindIfNeeded(to: client)
        guard namespace == client.cacheNamespace else { return }
        var seen = Set<String>()
        for itemID in itemIDs where !itemID.isEmpty && seen.insert(itemID).inserted {
            if let item = feed.mediaItem(id: itemID) {
                store(LocalItemMetadata(item: item))
            }
        }
    }

    /// Marks cached entries stale and clears negative suppression so visible
    /// cards and rows refresh through their existing demand tasks. This does
    /// not start bulk requests by itself.
    public func refresh(client: MarinerClient) {
        guard !isInvalidated else { return }
        bindIfNeeded(to: client)
        guard namespace == client.cacheNamespace else { return }
        refreshRevision &+= 1
        negative.removeAll()
        staleIDs.formUnion(items.keys)
    }

    /// Explicitly refreshes one exact ID, clearing any cached success or
    /// negative entry first. A denied refresh removes a previously cached
    /// success; a transient refresh keeps it visible.
    public func refresh(itemID: String, client: MarinerClient) async {
        guard !itemID.isEmpty, !isInvalidated else { return }
        bindIfNeeded(to: client)
        guard namespace == client.cacheNamespace else { return }
        negative.removeValue(forKey: itemID)
        staleIDs.insert(itemID)
        await enrich(itemID: itemID, client: client)
    }

    public func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        resetState()
        namespace = nil
    }

    // MARK: - Scheduler

    private func bindIfNeeded(to client: MarinerClient) {
        guard namespace != client.cacheNamespace else { return }
        resetState()
        namespace = client.cacheNamespace
    }

    private func resetState() {
        generation &+= 1
        refreshRevision &+= 1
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
        items.removeAll()
        negative.removeAll()
        staleIDs.removeAll()
        accessOrder.removeAll()
        authExpired = false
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
                authExpired = true
                staleIDs.remove(job.id)
            case .transient:
                staleIDs.remove(job.id)
            case .cancelled:
                resolution = nil
            }
        }
        let waiters = Array(job.waiters.values)
        job.waiters.removeAll()
        for waiter in waiters { waiter.resume(resolution) }
        pump()
    }

    private func pump() {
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
            task.cancel()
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

    // MARK: - Bounded cache helpers

    private func store(_ metadata: LocalItemMetadata) {
        items[metadata.id] = metadata
        negative.removeValue(forKey: metadata.id)
        staleIDs.remove(metadata.id)
        touch(metadata.id)
        while items.count > maxRetainedItems, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            if oldest != metadata.id {
                items.removeValue(forKey: oldest)
                staleIDs.remove(oldest)
            }
        }
    }

    private func touch(_ itemID: String) {
        accessOrder.removeAll { $0 == itemID }
        accessOrder.append(itemID)
    }

    private func markUnavailable(_ itemID: String) {
        items.removeValue(forKey: itemID)
        staleIDs.remove(itemID)
        accessOrder.removeAll { $0 == itemID }
        negative[itemID] = NegativeEntry(
            expiresAt: clock().advanced(by: negativeTTL)
        )
        boundNegativeCache()
    }

    private func pruneExpiredNegatives() {
        guard !negative.isEmpty else { return }
        let now = clock()
        negative = negative.filter { $0.value.expiresAt > now }
    }

    private func boundNegativeCache() {
        pruneExpiredNegatives()
        while negative.count > maxRetainedItems,
              let oldest = negative.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
            negative.removeValue(forKey: oldest)
        }
    }
}
