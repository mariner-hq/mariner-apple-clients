import Foundation
import Observation

/// Loads one show with seasons and aggregated credits, and resolves the first
/// playable episode for the hero Play action without gating the show detail.
@MainActor
@Observable
public final class ShowDetailStore {
    public private(set) var state: LoadState<ShowDetail> = .idle
    public private(set) var firstPlayableEpisode: MediaItem?
    public private(set) var episodeLookupFailed = false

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
            guard !loadState.isLoading,
                  !episodeLookupSettled,
                  episodeLookupToken == nil else { return }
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
            episodeLookupFailed = false
            episodeLookupSettled = false
        } else if state.value == nil {
            state = .loading
        }

        let authRevision = loadState.authRevision
        let outcome = await StoreOperation.cancellable { try await client.show(id: showId) }
        guard loadState.finishRequest(requestId) else { return }
        guard let outcome else {
            if state.value == nil { state = .idle }
            return
        }
        if let detail = outcome.applyPrimary(to: &loadState, since: authRevision) {
            state = .loaded(detail)
            let token = UUID()
            episodeLookupToken = token
            episodeLookupSettled = false
            await loadFirstPlayableEpisode(for: detail, showId: showId, client: client, token: token)
        } else if state.value == nil {
            state = loadState.errorMessage.map(LoadState.failed) ?? .idle
        }
    }

    /// Resolves the first present episode in season order, paging through
    /// each season's offset/total results until one is found or the season is
    /// exhausted. A failed lookup leaves the loaded show and its seasons
    /// intact and retryable; stale lookups are fenced by token and show
    /// identity.
    private func loadFirstPlayableEpisode(
        for detail: ShowDetail,
        showId: String,
        client: MarinerClient,
        token: UUID
    ) async {
        guard episodeLookupToken == token, loadedId == showId else { return }
        episodeLookupFailed = false
        guard !Task.isCancelled else {
            releaseLookupToken(token)
            return
        }
        let authRevision = loadState.authRevision
        if detail.seasons.isEmpty {
            firstPlayableEpisode = nil
            releaseLookupToken(token)
            episodeLookupSettled = true
            loadState.recordSuccess(since: authRevision)
            return
        }

        for season in detail.seasons {
            var offset = 0
            seasonPages: while true {
                guard episodeLookupToken == token, loadedId == showId else { return }
                guard !Task.isCancelled else {
                    releaseLookupToken(token)
                    return
                }
                let outcome = await StoreOperation.cancellable {
                    try await client.seasonItems(
                        id: season.id,
                        offset: offset,
                        limit: Self.episodePageLimit
                    )
                }
                guard episodeLookupToken == token, loadedId == showId else { return }
                guard let outcome else {
                    releaseLookupToken(token)
                    return
                }
                switch outcome {
                case let .success(page):
                    if let episode = page.items.first(where: { $0.missingSince == nil }) {
                        releaseLookupToken(token)
                        episodeLookupSettled = true
                        loadState.recordSuccess(since: authRevision)
                        firstPlayableEpisode = episode
                        return
                    }
                    let nextOffset = offset + page.items.count
                    guard !page.items.isEmpty, nextOffset > offset, nextOffset < page.total else {
                        break seasonPages
                    }
                    offset = nextOffset
                case .unauthorized:
                    releaseLookupToken(token)
                    loadState.recordExpiry()
                    return
                case .failure:
                    releaseLookupToken(token)
                    episodeLookupFailed = true
                    return
                }
            }
        }
        releaseLookupToken(token)
        episodeLookupSettled = true
        loadState.recordSuccess(since: authRevision)
        firstPlayableEpisode = nil
    }

    private func releaseLookupToken(_ token: UUID) {
        if episodeLookupToken == token { episodeLookupToken = nil }
    }
}
