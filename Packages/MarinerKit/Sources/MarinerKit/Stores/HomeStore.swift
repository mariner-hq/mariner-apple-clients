import Foundation
import Observation

/// Loads and holds the server-ordered home feed for the signed-in viewer.
/// One request (`GET /api/v1/home`) feeds Home and the Libraries tab.
public extension Notification.Name {
    /// Posted after mutations that can change Home rows (favorites, resume position).
    static let homeFeedDidChange = Notification.Name("mariner.homeFeedDidChange")
}

@MainActor
@Observable
public final class HomeStore {
    public enum State: Sendable {
        case idle
        case loading
        case loaded(HomeResponse)
        case failed(String)
    }

    public private(set) var state: State = .idle
    public private(set) var feedRevision: UInt64 = 0
    private var metadataRevision: UInt64 = 0
    /// Failure from a refresh that kept the cached feed visible. Cleared when
    /// a new request starts, succeeds, or is cancelled; initial-load failures
    /// stay in `state` instead.
    public private(set) var refreshError: String?
    /// Set when a request returns 401 so the shell can return to sign-in.
    public var authExpired: Bool { loadState.authExpired }
    private var loadState = StoreLoadState()

    public init() {}

    public func load(client: MarinerClient, metadataRevision revision: UInt64) async {
        guard !Task.isCancelled else { return }
        let changed = revision != metadataRevision
        metadataRevision = revision
        await load(client: client, force: changed)
    }

    public func load(client: MarinerClient, force: Bool = false) async {
        if !force, case .loaded = state { return }
        if !force, loadState.isLoading { return }
        guard let id = loadState.startRequest() else { return }
        var keepsLoadedFeed = false
        switch state {
        case .idle, .failed: state = .loading
        case .loading: break
        case .loaded: keepsLoadedFeed = true
        }
        refreshError = nil
        let outcome = await StoreOperation.cancellable { try await client.home() }
        guard loadState.finishRequest(id) else { return }
        if let feed = outcome?.applyPrimary(to: &loadState) {
            state = .loaded(feed)
            feedRevision &+= 1
            refreshError = nil
        } else if keepsLoadedFeed, case .loaded = state {
            if let outcome {
                switch outcome {
                case .success:
                    break
                case .unauthorized:
                    refreshError = StoreOutcome<HomeResponse>.unauthorizedMessage
                case let .failure(message):
                    refreshError = message
                }
            }
        } else if case .loading = state {
            state = loadState.errorMessage.map(State.failed) ?? .idle
        }
    }

    public func refresh(client: MarinerClient) async {
        await load(client: client, force: true)
    }

    /// Refreshes only a feed that has already loaded. Realtime hints must not
    /// create the first Home request or replace the initial loading state.
    public func refreshIfLoaded(client: MarinerClient) async {
        guard case .loaded = state, !authExpired, !Task.isCancelled else { return }
        await refresh(client: client)
    }
}
