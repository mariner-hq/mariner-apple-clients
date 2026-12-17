import Foundation
import MarinerKit
import Observation

/// Loads and holds the server-ordered home feed for the signed-in viewer.
/// One request (`GET /api/v1/home`) feeds Home and the Libraries tab.
@MainActor
@Observable
final class HomeStore {
    enum State {
        case idle
        case loading
        case loaded(HomeResponse)
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Set when a request returns 401 so the shell can return to sign-in.
    private(set) var authExpired = false

    func load(client: MarinerClient, force: Bool = false) async {
        if !force, case .loaded = state { return }
        if case .loading = state { return }

        let previous: HomeResponse? = {
            if case let .loaded(feed) = state { return feed }
            return nil
        }()
        if previous == nil {
            state = .loading
        }

        do {
            let feed = try await client.home()
            authExpired = false
            state = .loaded(feed)
        } catch MarinerError.unauthorized {
            authExpired = true
            if previous == nil {
                state = .failed(MarinerError.unauthorized.localizedDescription)
            }
        } catch {
            if let previous {
                state = .loaded(previous)
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func refresh(client: MarinerClient) async {
        await load(client: client, force: true)
    }
}
