import Foundation
import Observation

/// Account-scoped, demand-driven exact-ID metadata enrichment for local
/// downloads and local-only Continue Watching entries. It fetches only the
/// item IDs visible demand asks for, projects the response to compact card
/// metadata, bounds retained and stale entries and concurrent requests, dedupes
/// in-flight work with shared cancellation, backs off bounded transient
/// failures without global revision churn, expires negative retry suppression
/// with one-shot timers while keeping denied or mismatched IDs fail closed, and
/// fences every publication by session namespace, generation and invalidation.
/// A current-session 401 fails closed, clears all cached successes and notifies
/// the session owner through one callback.
@MainActor
@Observable
public final class LocalItemEnrichmentStore {
    struct Policy: Sendable, Equatable {
        var maxRetainedItems: Int
        var maxStaleItems: Int
        var negativeTTL: Duration
        var staleTTL: Duration
        var maxTransientAttempts: Int
        var transientRetryBaseDelay: Duration
        var transientRetryMaxDelay: Duration

        init(
            maxRetainedItems: Int = 128,
            maxStaleItems: Int = 32,
            negativeTTL: Duration = .seconds(30),
            staleTTL: Duration = .seconds(60),
            maxTransientAttempts: Int = 3,
            transientRetryBaseDelay: Duration = .seconds(1),
            transientRetryMaxDelay: Duration = .seconds(8)
        ) {
            self.maxRetainedItems = max(1, maxRetainedItems)
            self.maxStaleItems = max(1, maxStaleItems)
            self.negativeTTL = max(.zero, negativeTTL)
            self.staleTTL = max(.zero, staleTTL)
            self.maxTransientAttempts = max(1, maxTransientAttempts)
            self.transientRetryBaseDelay = max(.zero, transientRetryBaseDelay)
            self.transientRetryMaxDelay = max(
                self.transientRetryBaseDelay,
                transientRetryMaxDelay
            )
        }

        static let standard = Policy()
    }

    /// Maximum network requests in flight at once. Canceled transports remain
    /// counted until their transport task exits, so noncooperative handlers
    /// cannot widen the window.
    static let maxConcurrentFetches = 3

    /// Observable positive metadata, keyed by the exact requested ID.
    private(set) var items: [String: LocalItemMetadata] = [:]
    /// Observable denial suppression, kept fail closed across refresh, retry
    /// expiry, stale/seed summaries and positive cache eviction until an exact
    /// verified success. Bounded by the retention policy.
    private(set) var unavailableIDs: Set<String> = []
    /// Advances whenever visible demand should re-evaluate: explicit refresh,
    /// recovery, retry expiry or access/metadata invalidation.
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
    @ObservationIgnored private let fetchOverride: (@Sendable (String, MarinerClient) async -> FetchOutcome)?
    @ObservationIgnored private var fallbackSuppressedAll = false
    @ObservationIgnored private var staleIDs: Set<String> = []
    @ObservationIgnored private var accessOrder: [String] = []
    @ObservationIgnored private var negativeOrder: [String] = []
    @ObservationIgnored private var retryBlockedIDs: Set<String> = []
    @ObservationIgnored private var jobs: [String: EnrichmentJob] = [:]
    @ObservationIgnored private var queue: [EnrichmentJob] = []
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var negativeExpiryTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var staleExpiryTasks: [String: Task<Void, Never>] = [:]

    enum FetchOutcome: Sendable {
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
        var attempts = 0
        var task: Task<Void, Never>?
        var token: UUID?
        var retryTask: Task<Void, Never>?
        var retryToken: UUID?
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
        },
        fetch: (@Sendable (String, MarinerClient) async -> FetchOutcome)? = nil
    ) {
        self.namespace = namespace
        self.policy = policy
        self.sleep = sleep
        self.fetchOverride = fetch
    }

    isolated deinit {
        invalidate()
    }

    // MARK: - Reads

    /// Exact-ID display lookup used by local cards, Downloads rows and
    /// preparation surfaces. A verified cached success wins; active denial
    /// suppression or a store-wide fallback invalidation fails closed even when
    /// a feed fallback or summary seed exists; otherwise the current-session
    /// feed fallback may render while demand verifies it.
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
        guard !fallbackSuppressedAll, let fallback, fallback.id == itemID else {
            return nil
        }
        return fallback
    }

    // MARK: - Demand-driven enrichment

    /// Requests exact-ID metadata for one visible card, row or preparation
    /// surface. Cached fresh entries return immediately; in-flight requests are
    /// shared; bounded concurrency applies across every caller of this store.
    /// Transient failures retry with bounded backoff while this visible demand
    /// remains active; cancellation stops the retry and resumes promptly.
    @discardableResult
    public func demand(itemID: String, client: MarinerClient) async -> LocalItemMetadata? {
        guard !itemID.isEmpty, isUsable, !Task.isCancelled,
              bindIfNeeded(to: client)
        else { return nil }
        guard isUsable else { return nil }
        if retryBlockedIDs.contains(itemID) { return nil }
        if let cached = items[itemID], cached.id == itemID,
           !staleIDs.contains(itemID) {
            touch(itemID)
            return cached
        }

        let job: EnrichmentJob
        if let existing = jobs[itemID] {
            job = existing
        } else {
            let lookupClient = fetchOverride == nil
                ? client.withRetryPolicy(.none)
                : client
            let created = EnrichmentJob(id: itemID, client: lookupClient)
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

    /// Seeds compact metadata from an item response already loaded in the
    /// current session (item detail or download options) to avoid a redundant
    /// exact-ID request. Seeded summaries are never authoritative: they cannot
    /// clear denial suppression or a store-wide fallback invalidation, and are
    /// ignored while either is active.
    public func seed(_ item: MediaItem, client: MarinerClient) {
        seed(LocalItemMetadata(item: item), client: client)
    }

    public func seed(_ metadata: LocalItemMetadata, client: MarinerClient) {
        guard !metadata.id.isEmpty, isUsable, bindIfNeeded(to: client),
              isUsable
        else { return }
        guard !unavailableIDs.contains(metadata.id),
              !fallbackSuppressedAll
        else { return }
        store(metadata)
    }

    /// Rearms visible demand after explicit refresh, foreground, reconnect or
    /// Home/Downloads recovery: cached positives become bounded stale entries,
    /// denial suppression stays fail closed, retry waits clear so visible
    /// demand may verify again, and one revision bump re-evaluates tasks. No
    /// network request starts here; hidden demand stays idle.
    public func refresh(client: MarinerClient) {
        guard isUsable, bindIfNeeded(to: client), isUsable else { return }
        clearRetryBlocks()
        markAllItemsStale()
        demandRevision &+= 1
    }

    /// Clears cached successes, stale state, retry waits and in-flight work
    /// after an access or localized-metadata change (profile restriction, PIN
    /// unlock, language change, metadata invalidation). Denial suppression
    /// stays fail closed while visible demand re-verifies. Visible demand
    /// rearms through the incremented revision.
    public func invalidateCache(for client: MarinerClient) {
        guard isUsable, bindIfNeeded(to: client), isUsable else { return }
        resetCacheState(clearSuppression: false)
    }

    public func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        resetCacheState(clearSuppression: true)
        namespace = nil
    }

    // MARK: - Scheduler

    private func bindIfNeeded(to client: MarinerClient) -> Bool {
        if let namespace {
            return namespace == client.cacheNamespace
        }
        namespace = client.cacheNamespace
        return true
    }

    private func resetCacheState(clearSuppression: Bool) {
        generation &+= 1
        demandRevision &+= 1
        cancelJobsAndTimers()
        items.removeAll()
        staleIDs.removeAll()
        accessOrder.removeAll()
        retryBlockedIDs.removeAll()
        if clearSuppression {
            unavailableIDs.removeAll()
            negativeOrder.removeAll()
            fallbackSuppressedAll = false
        }
    }

    private func rejectSession() {
        guard !isSessionRejected else { return }
        isSessionRejected = true
        resetCacheState(clearSuppression: true)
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
            job.retryTask?.cancel()
            job.retryTask = nil
            job.retryToken = nil
            let waiters = Array(job.waiters.values)
            job.waiters.removeAll()
            for waiter in waiters { waiter.resume(nil) }
            job.task?.cancel()
            // A noncooperative fetch may keep running after cancellation.
            // Leave its `running` token until `finish` observes the fetch exit
            // so the actual concurrency window stays bounded.
            job.task = nil
        }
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
        let fetchOverride = self.fetchOverride
        job.attempts += 1
        job.token = token
        job.retryToken = nil
        let task = Task { @MainActor [weak self] in
            let outcome: FetchOutcome
            if let fetchOverride {
                outcome = await fetchOverride(itemID, client)
            } else {
                outcome = await Self.fetch(itemID: itemID, client: client)
            }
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
        let jobWasCurrent = jobs[job.id] === job
        let current = !job.isCancelled
            && jobWasCurrent
            && !isInvalidated
            && !isSessionRejected
            && self.generation == generation
            && self.namespace == namespace
        guard current else {
            if jobWasCurrent { jobs[job.id] = nil }
            resolve(job, with: nil)
            pump()
            return
        }

        switch outcome {
        case let .success(metadata):
            jobs[job.id] = nil
            if metadata.id == job.id {
                clearSuppression(job.id)
                store(metadata)
                resolve(job, with: metadata)
            } else {
                markUnavailable(job.id)
                resolve(job, with: nil)
            }
            pump()
        case .unavailable, .invalidIdentity:
            jobs[job.id] = nil
            markUnavailable(job.id)
            resolve(job, with: nil)
            pump()
        case .unauthorized:
            jobs[job.id] = nil
            resolve(job, with: nil)
            rejectSession()
            pump()
        case .transient:
            if job.waiters.isEmpty {
                jobs[job.id] = nil
                pump()
                return
            }
            if job.attempts < policy.maxTransientAttempts {
                scheduleRetry(
                    job,
                    generation: generation,
                    namespace: namespace,
                    attempt: job.attempts
                )
                pump()
            } else {
                jobs[job.id] = nil
                resolve(job, with: nil)
                pump()
            }
        case .cancelled:
            jobs[job.id] = nil
            resolve(job, with: nil)
            pump()
        }
    }

    private func resolve(_ job: EnrichmentJob, with value: LocalItemMetadata?) {
        let waiters = Array(job.waiters.values)
        job.waiters.removeAll()
        for waiter in waiters { waiter.resume(value) }
    }

    private func transientRetryDelay(afterAttempt attempt: Int) -> Duration {
        let exponent = min(max(attempt - 1, 0), 8)
        let multiplier = Int64(1 << exponent)
        let components = policy.transientRetryBaseDelay.components
        let seconds = components.seconds * multiplier
        let attoseconds = components.attoseconds * multiplier
        let scaled = Duration(
            secondsComponent: seconds,
            attosecondsComponent: attoseconds
        )
        return min(scaled, policy.transientRetryMaxDelay)
    }

    private func scheduleRetry(
        _ job: EnrichmentJob,
        generation: UInt64,
        namespace: UUID?,
        attempt: Int
    ) {
        job.retryTask?.cancel()
        let retryToken = UUID()
        job.retryToken = retryToken
        let delay = transientRetryDelay(afterAttempt: attempt)
        let sleep = self.sleep
        job.retryTask = Task { @MainActor [weak self, weak job] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard let self, let job else { return }
            self.retryReady(
                job,
                retryToken: retryToken,
                generation: generation,
                namespace: namespace
            )
        }
    }

    private func retryReady(
        _ job: EnrichmentJob,
        retryToken: UUID,
        generation: UInt64,
        namespace: UUID?
    ) {
        guard jobs[job.id] === job,
              !job.isCancelled,
              job.retryToken == retryToken,
              !job.waiters.isEmpty,
              isUsable,
              self.generation == generation,
              self.namespace == namespace
        else { return }
        job.retryTask = nil
        job.retryToken = nil
        if running.count < Self.maxConcurrentFetches {
            start(job)
        } else {
            queue.append(job)
        }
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
        job.retryTask?.cancel()
        job.retryTask = nil
        job.retryToken = nil
        if let task = job.task {
            task.cancel()
            job.task = nil
            // Keep the fetch token in `running` until `finish` runs. A
            // noncooperative fetch operation can outlive cancellation, so its
            // slot is not reused until that operation actually exits.
        } else {
            queue.removeAll { $0 === job }
            pump()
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

    // MARK: - Bounded positive, stale and suppression state

    private func store(_ metadata: LocalItemMetadata) {
        items[metadata.id] = metadata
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
        retryBlockedIDs.insert(itemID)
        if unavailableIDs.count > policy.maxRetainedItems {
            // Bounded generation invalidation: do not grow an unbounded deny
            // list or silently forget an old denial. Invalidate the bounded
            // cache and require verified exact success for all fallbacks and
            // seeds for the rest of this store's life.
            resetCacheState(clearSuppression: true)
            fallbackSuppressedAll = true
            return
        }
        scheduleNegativeExpiry(itemID)
    }

    private func clearSuppression(_ itemID: String) {
        guard unavailableIDs.remove(itemID) != nil else { return }
        negativeOrder.removeAll { $0 == itemID }
        retryBlockedIDs.remove(itemID)
        negativeExpiryTasks.removeValue(forKey: itemID)?.cancel()
    }

    private func clearRetryBlocks() {
        for task in negativeExpiryTasks.values { task.cancel() }
        negativeExpiryTasks.removeAll()
        retryBlockedIDs.removeAll()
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
              retryBlockedIDs.remove(itemID) != nil
        else { return }
        negativeExpiryTasks.removeValue(forKey: itemID)
        demandRevision &+= 1
    }
}
