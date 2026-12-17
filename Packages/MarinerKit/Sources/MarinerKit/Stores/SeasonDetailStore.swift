import Foundation
import Observation

/// Loads one season, its metadata and its paginated episode list.
@MainActor
@Observable
public final class SeasonDetailStore {
    public private(set) var state: LoadState<SeasonDetail> = .idle
    public private(set) var episodes: [MediaItem] = []
    public private(set) var total = 0
    public private(set) var isLoadingMore = false
    public private(set) var loadMoreError: String?
    public private(set) var authExpired = false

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
        loadMoreError = nil
        do {
            let detail = try await client.season(id: seasonId)
            let page = try await client.seasonItems(id: seasonId, offset: 0, limit: pageSize)
            episodes = page.items
            total = page.total
            state = .loaded(detail)
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            state = .failed((MarinerError.unauthorized as Error).localizedDescription)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !isLoadingMore, let seasonId = loadedId else { return }
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }

        do {
            let page = try await client.seasonItems(
                id: seasonId,
                offset: episodes.count,
                limit: pageSize
            )
            var seen = Set(episodes.map(\.id))
            for episode in page.items where !seen.contains(episode.id) {
                episodes.append(episode)
                seen.insert(episode.id)
            }
            total = page.items.isEmpty ? episodes.count : page.total
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            loadMoreError = error.localizedDescription
        }
    }
}
