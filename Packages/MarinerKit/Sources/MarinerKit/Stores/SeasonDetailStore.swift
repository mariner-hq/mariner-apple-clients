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
    private var pagination = StorePagination()
    @ObservationIgnored private var episodeMembership = StoreMembership()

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

    public func load(seasonId: String, client: MarinerClient, force: Bool = false) async {
        if !force, loadedId == seasonId, case .loaded = state { return }
        let isNewSeason = loadedId != seasonId
        let preservesPreviousState = !isNewSeason && state.value != nil
        let previousErrorMessage = loadState.errorMessage
        let previousAuthExpired = loadState.authExpired
        let previousLoadMoreError = loadState.loadMoreError
        guard let requestId = loadState.startRequest() else { return }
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
            if preservesPreviousState {
                loadState.errorMessage = previousErrorMessage
                loadState.authExpired = previousAuthExpired
                loadState.loadMoreError = previousLoadMoreError
            } else if state.value == nil {
                state = .idle
                loadedId = nil
            }
            return
        }
        if let detail = detailOutcome.applyPrimary(to: &loadState, since: authRevision) {
            let pageOutcome = await StoreOperation.cancellable {
                try await client.seasonItems(id: seasonId, offset: 0, limit: pageSize)
            }
            guard loadState.finishRequest(requestId) else { return }
            guard let pageOutcome else {
                if preservesPreviousState {
                    loadState.errorMessage = previousErrorMessage
                    loadState.authExpired = previousAuthExpired
                    loadState.loadMoreError = previousLoadMoreError
                } else if state.value == nil {
                    state = .idle
                    loadedId = nil
                }
                return
            }
            state = .loaded(detail)
            applyPageOutcome(pageOutcome, since: authRevision)
        } else {
            guard loadState.finishRequest(requestId) else { return }
            if preservesPreviousState {
                loadState.loadMoreError = previousLoadMoreError
            } else if state.value == nil {
                state = loadState.errorMessage.map(LoadState.failed) ?? .idle
            }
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
            return
        }
        applyPageOutcome(outcome, since: authRevision)
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, let seasonId = loadedId, let id = loadState.startRequest(more: true) else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.seasonItems(
                id: seasonId,
                offset: pagination.offset,
                limit: pageSize
            )
        }
        if loadState.finishRequest(id), let page = outcome?.applyLoadMore(to: &loadState) {
            let previousCount = episodes.count
            episodeMembership.appendUnique(page.items, to: &episodes) { $0.id }
            pagination.advance(count: page.items.count, total: page.total, grew: episodes.count > previousCount)
            total = page.items.isEmpty ? episodes.count : page.total
            hasLoadedEpisodes = true
        }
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
