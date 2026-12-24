import Foundation
import Observation

/// Loads one season, its metadata and its paginated episode list.
@MainActor
@Observable
public final class SeasonDetailStore {
    public private(set) var state: LoadState<SeasonDetail> = .idle
    public private(set) var episodes: [MediaItem] = []
    public private(set) var total = 0
    public private(set) var episodesError: String?
    public private(set) var hasLoadedEpisodes = false
    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var pageFooter: PageFooter { pagination.footer(state: loadState, hasMore: hasMore) }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int
    private var loadedId: String?
    private var targetSeasonId: String?
    private var seasonGeneration: UInt64 = 0
    private var cancellationRevision: UInt64 = 0
    private var pagination = StorePagination()
    @ObservationIgnored private var episodeMembership = StoreMembership()
    @ObservationIgnored private var loadWaiters = StoreLoadWaiters()
    @ObservationIgnored var onLoadWaiterRegistered: (() -> Void)?
    var waitingLoadCount: Int { loadWaiters.count }

    public init(pageSize: Int = 20) {
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        pagination.hasMore
    }

    /// Episode count only when a page has loaded successfully, so an error
    /// state never renders a misleading zero.
    public var episodeCount: Int? {
        hasLoadedEpisodes ? total : nil
    }

    /// First episode of the loaded page whose source is still present.
    public var firstPlayableEpisode: MediaItem? {
        episodes.first { $0.missingSince == nil }
    }

    /// Loads a season only when its metadata and episode page have not both
    /// succeeded for this season id. Empty successful page results are reused;
    /// overlapping entries share the active metadata or episode load and its
    /// failure, expiry or cancellation outcome. A metadata success with a
    /// failed or cancelled episode page recovers by retrying only episodes.
    /// Explicit `load(..., force: true)` and `retryEpisodes` remain explicit
    /// reloads.
    public func loadIfNeeded(seasonId: String, client: MarinerClient) async {
        guard !Task.isCancelled, !authExpired else { return }
        if loadedId == seasonId, case .loaded = state, hasLoadedEpisodes { return }
        let generation = seasonGeneration
        let cancellationAtStart = cancellationRevision
        var waited = false
        while isLoading, targetSeasonId == seasonId {
            waited = true
            await waitForActiveLoad()
            guard !Task.isCancelled, !authExpired, generation == seasonGeneration else { return }
            if loadedId == seasonId, case .loaded = state, hasLoadedEpisodes { return }
        }
        guard !Task.isCancelled, !authExpired, generation == seasonGeneration else { return }
        if loadedId == seasonId, case .loaded = state {
            if hasLoadedEpisodes { return }
            if waited, cancellationRevision == cancellationAtStart { return }
            await retryEpisodes(client: client)
            return
        }
        if waited, case .failed = state { return }
        await load(seasonId: seasonId, client: client)
    }

    public func load(seasonId: String, client: MarinerClient, force: Bool = false) async {
        if !force, loadedId == seasonId, case .loaded = state { return }
        let isNewSeason = loadedId != seasonId
        let preservesPreviousState = !isNewSeason && state.value != nil
        let previousErrorMessage = loadState.errorMessage
        let previousAuthExpired = loadState.authExpired
        let previousLoadMoreError = loadState.loadMoreError
        guard let requestId = loadState.startRequest() else { return }
        if targetSeasonId != seasonId {
            targetSeasonId = seasonId
            seasonGeneration &+= 1
        }
        if isNewSeason {
            loadedId = seasonId
            episodeMembership.reset()
            episodes = []
            total = 0
            episodesError = nil
            hasLoadedEpisodes = false
            pagination = StorePagination()
            state = .loading
        } else if state.value == nil {
            state = .loading
        }

        let authRevision = loadState.authRevision
        let detailOutcome = await StoreOperation.cancellable { try await client.season(id: seasonId) }
        guard loadState.owns(requestId) else { return }
        guard let detailOutcome else {
            guard loadState.finishRequest(requestId) else { return }
            cancellationRevision &+= 1
            if preservesPreviousState {
                loadState.errorMessage = previousErrorMessage
                loadState.authExpired = previousAuthExpired
                loadState.loadMoreError = previousLoadMoreError
            } else if state.value == nil {
                state = .idle
                loadedId = nil
            }
            notifyLoadFinished()
            return
        }
        if let detail = detailOutcome.applyPrimary(to: &loadState, since: authRevision) {
            let pageOutcome = await StoreOperation.cancellable {
                try await client.seasonItems(id: seasonId, offset: 0, limit: pageSize)
            }
            guard loadState.finishRequest(requestId) else { return }
            guard let pageOutcome else {
                cancellationRevision &+= 1
                if preservesPreviousState {
                    loadState.errorMessage = previousErrorMessage
                    loadState.authExpired = previousAuthExpired
                    loadState.loadMoreError = previousLoadMoreError
                } else if state.value == nil {
                    state = .idle
                    loadedId = nil
                }
                notifyLoadFinished()
                return
            }
            state = .loaded(detail)
            applyPageOutcome(pageOutcome, since: authRevision)
            notifyLoadFinished()
        } else {
            guard loadState.finishRequest(requestId) else { return }
            if preservesPreviousState {
                loadState.loadMoreError = previousLoadMoreError
            } else if state.value == nil {
                state = loadState.errorMessage.map(LoadState.failed) ?? .idle
            }
            notifyLoadFinished()
        }
    }

    /// Retries the first episode page for the loaded season without reloading
    /// the season metadata.
    public func retryEpisodes(client: MarinerClient) async {
        guard !loadState.isLoading, case .loaded = state, let seasonId = loadedId else { return }
        let previousLoadMoreError = loadState.loadMoreError
        guard let requestId = loadState.startRequest() else { return }
        let authRevision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.seasonItems(id: seasonId, offset: 0, limit: pageSize)
        }
        guard loadState.finishRequest(requestId) else { return }
        guard let outcome else {
            loadState.loadMoreError = previousLoadMoreError
            cancellationRevision &+= 1
            notifyLoadFinished()
            return
        }
        applyPageOutcome(outcome, since: authRevision)
        notifyLoadFinished()
    }

    public func loadMore(client: MarinerClient) async {
        guard !Task.isCancelled, hasMore, let seasonId = loadedId else { return }
        if pagination.requiresExplicitRetry(state: loadState, hasMore: hasMore) {
            pagination.beginExplicitRetry()
        }
        guard let id = loadState.startRequest(more: true) else { return }
        let authRevision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.seasonItems(
                id: seasonId,
                offset: pagination.offset,
                limit: pageSize
            )
        }
        if loadState.finishRequest(id) {
            if let outcome {
                guard let page = outcome.applyLoadMore(to: &loadState) else { return }
                let previousCount = episodes.count
                episodeMembership.appendUnique(page.items, to: &episodes) { $0.id }
                pagination.advance(count: page.items.count, total: page.total, grew: episodes.count > previousCount)
                total = page.items.isEmpty ? episodes.count : page.total
                hasLoadedEpisodes = true
            } else {
                pagination.cancelPage(
                    unexpected: loadState.cancellationIsUnexpected(since: authRevision)
                )
            }
        }
    }

    private func waitForActiveLoad() async {
        guard isLoading, !Task.isCancelled else { return }
        await loadWaiters.wait(
            whileActive: { [weak self] in self?.isLoading ?? false },
            onRegister: { [weak self] in self?.onLoadWaiterRegistered?() }
        )
    }

    private func notifyLoadFinished() {
        loadWaiters.notifyFinished()
    }

    private func applyPageOutcome(
        _ outcome: StoreOutcome<PaginatedMediaItems>?,
        since authRevision: UInt64
    ) {
        guard let outcome else { return }
        switch outcome {
        case let .success(page):
            loadState.recordSuccess(since: authRevision)
            episodeMembership.replace(with: page.items) { $0.id }
            episodes = page.items
            total = page.total
            hasLoadedEpisodes = true
            pagination.replace(count: episodes.count, total: total)
            episodesError = nil
        case .unauthorized:
            loadState.recordExpiry()
            episodesError = StoreOutcome<PaginatedMediaItems>.unauthorizedMessage
        case let .failure(message):
            episodesError = message
        }
    }
}
