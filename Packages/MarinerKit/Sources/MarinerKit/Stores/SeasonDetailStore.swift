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
    private var pagination = StorePagination()

    public init(pageSize: Int = 20) {
        self.pageSize = pageSize
    }

    public var hasMore: Bool {
        pagination.hasMore
    }

    public func load(seasonId: String, client: MarinerClient, force: Bool = false) async {
        if !force, loadedId == seasonId, case .loaded = state { return }
        guard let id = loadState.startRequest() else { return }
        if loadedId != seasonId {
            episodes = []
            total = 0
            pagination = StorePagination()
            state = .loading
        } else if state.value == nil {
            state = .loading
        }
        loadedId = seasonId
        let outcome = await StoreOperation.cancellable {
            let detail = try await client.season(id: seasonId)
            guard loadState.owns(id), !Task.isCancelled else { throw CancellationError() }
            let page = try await client.seasonItems(id: seasonId, offset: 0, limit: pageSize)
            return (detail, page)
        }
        guard loadState.finishRequest(id) else { return }
        guard let (detail, page) = outcome?.applyPrimary(to: &loadState) else {
            if state.value == nil {
                state = loadState.errorMessage.map(LoadState.failed) ?? .idle
            }
            return
        }
        episodes = page.items
        total = page.total
        pagination.replace(count: episodes.count, total: total)
        state = .loaded(detail)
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
            StorePagination.appendUnique(page.items, to: &episodes) { $0.id }
            pagination.advance(count: page.items.count, total: page.total)
            total = page.items.isEmpty ? episodes.count : page.total
        }
    }
}
