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
    /// Set when a request returns 401 so the shell can return to sign-in.
    public private(set) var authExpired = false

    public init() {}

    public func load(client: MarinerClient, force: Bool = false) async {
        if !force, case .loaded = state { return }
        if case .loading = state { return }

        let previous: HomeResponse? = {
            if case let .loaded(feed) = state { return feed }
            return nil
        }()
        if previous == nil {
            state = .loading
        }

        let outcome = await StoreOperation.run { try await client.home() }
        switch outcome {
        case let .success(feed):
            authExpired = false
            state = .loaded(feed)
        case .unauthorized:
            authExpired = true
            if previous == nil {
                state = .failed(StoreOutcome<HomeResponse>.unauthorizedMessage)
            }
        case let .failure(message):
            if let previous {
                state = .loaded(previous)
            } else {
                state = .failed(message)
            }
        }
    }

    public func refresh(client: MarinerClient) async {
        await load(client: client, force: true)
    }
}
