import Foundation
import Observation

/// Loads one show with seasons and aggregated credits, and resolves the first
/// playable episode for the hero Play action without gating the show detail.
@MainActor
@Observable
public final class ShowDetailStore {
    public private(set) var state: LoadState<ShowDetail> = .idle
    public private(set) var firstPlayableEpisode: MediaItem?

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    private static let episodePageLimit = 100
    private var loadedId: String?
    private var episodeLookupToken: UUID?
    private var episodeLookupSettled = false

    public init() {}

    public func load(showId: String, client: MarinerClient, force: Bool = false) async {
        if !force, loadedId == showId, case let .loaded(detail) = state {
            guard !episodeLookupSettled else { return }
            let token = UUID()
            episodeLookupToken = token
            await loadFirstPlayableEpisode(for: detail, showId: showId, client: client, token: token)
            return
        }
        guard let requestId = loadState.startRequest() else { return }
        episodeLookupToken = nil
        if loadedId != showId {
            loadedId = showId
            state = .loading
            firstPlayableEpisode = nil
            episodeLookupSettled = false
        } else if state.value == nil {
            state = .loading
        }

        let outcome = await StoreOperation.cancellable { try await client.show(id: showId) }
        guard loadState.finishRequest(requestId) else { return }
        guard let outcome else {
            if state.value == nil { state = .idle }
            return
        }
        if let detail = outcome.applyPrimary(to: &loadState) {
            state = .loaded(detail)
            let token = UUID()
            episodeLookupToken = token
            episodeLookupSettled = false
            await loadFirstPlayableEpisode(for: detail, showId: showId, client: client, token: token)
        } else if state.value == nil {
            state = loadState.errorMessage.map(LoadState.failed) ?? .idle
        }
    }

    /// Resolves the first present episode in season order. A failed lookup
    /// leaves the loaded show and its seasons intact and retryable; stale
    /// lookups are fenced by token and show identity.
    private func loadFirstPlayableEpisode(
        for detail: ShowDetail,
        showId: String,
        client: MarinerClient,
        token: UUID
    ) async {
        guard episodeLookupToken == token, loadedId == showId, !Task.isCancelled else { return }
        let authRevision = loadState.authRevision
        if detail.seasons.isEmpty {
            episodeLookupToken = nil
            episodeLookupSettled = true
            loadState.recordSuccess(since: authRevision)
            return
        }

        for season in detail.seasons {
            guard episodeLookupToken == token, loadedId == showId, !Task.isCancelled else { return }
            let outcome = await StoreOperation.cancellable {
                try await client.seasonItems(
                    id: season.id,
                    offset: 0,
                    limit: Self.episodePageLimit
                )
            }
            guard episodeLookupToken == token, loadedId == showId else { return }
            guard let outcome else { return }
            switch outcome {
            case let .success(page):
                if let episode = page.items.first(where: { $0.missingSince == nil }) {
                    episodeLookupToken = nil
                    episodeLookupSettled = true
                    loadState.recordSuccess(since: authRevision)
                    firstPlayableEpisode = episode
                    return
                }
            case .unauthorized:
                episodeLookupToken = nil
                loadState.authExpired = true
                return
            case .failure:
                episodeLookupToken = nil
                return
            }
        }
        episodeLookupToken = nil
        episodeLookupSettled = true
        loadState.recordSuccess(since: authRevision)
        firstPlayableEpisode = nil
    }
}
