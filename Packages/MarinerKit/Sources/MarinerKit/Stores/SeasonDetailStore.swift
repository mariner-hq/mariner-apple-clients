import Foundation
import Observation

/// Loads one season, its metadata and its paginated episode list.
@MainActor
@Observable
public final class SeasonDetailStore {
    public private(set) var state: LoadState<SeasonDetail> = .idle
    public private(set) var episodes: [MediaItem] = []
    public private(set) var total = 0
    private var loadState = StoreLoadState()
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    private let pageSize: Int
    private var loadedId: String?

    public init(pageSize: Int = 20) {
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        episodes.count < total
    }

    public func load(seasonId: String, client: MarinerClient, force: Bool = false) async {
        if !force, loadedId == seasonId, case .loaded = state { return }
        if loadedId == seasonId, case .loading = state { return }

        loadedId = seasonId
        state = .loading
        loadState.loadMoreError = nil
        let detailOutcome = await StoreOperation.run { try await client.season(id: seasonId) }
        guard let detail = detailOutcome.value else {
            applyLoadFailure(detailOutcome)
            return
        }
        let pageOutcome = await StoreOperation.run {
            try await client.seasonItems(id: seasonId, offset: 0, limit: pageSize)
        }
        guard let page = pageOutcome.value else {
            applyLoadFailure(pageOutcome)
            return
        }
        episodes = page.items
        total = page.total
        state = .loaded(detail)
        loadState.authExpired = false
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !loadState.isLoadingMore, let seasonId = loadedId else { return }
        loadState.beginLoadMore()
        defer { loadState.finishLoadMore() }

        let outcome = await StoreOperation.run {
            try await client.seasonItems(
                id: seasonId,
                offset: episodes.count,
                limit: pageSize
            )
        }
        if let page = outcome.applyLoadMore(to: &loadState) {
            StorePagination.appendUnique(page.items, to: &episodes) { $0.id }
            total = page.items.isEmpty ? episodes.count : page.total
        }
    }

    private func applyLoadFailure<Value>(_ outcome: StoreOutcome<Value>) {
        if outcome.isUnauthorized {
            loadState.authExpired = true
            state = .failed(StoreOutcome<Value>.unauthorizedMessage)
        } else if case let .failure(message) = outcome {
            state = .failed(message)
        }
    }
}
