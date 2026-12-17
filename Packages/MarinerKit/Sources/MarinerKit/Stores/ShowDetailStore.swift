import Foundation
import Observation

/// Loads one show with seasons and aggregated credits.
@MainActor
@Observable
public final class ShowDetailStore {
    public private(set) var state: LoadState<ShowDetail> = .idle
    public private(set) var authExpired = false

    private var loadedId: String?

    public init() {}

    public func load(showId: String, client: MarinerClient, force: Bool = false) async {
        if !force, loadedId == showId, case .loaded = state { return }
        if loadedId == showId, case .loading = state { return }

        loadedId = showId
        state = .loading
        let outcome = await StoreOperation.run { try await client.show(id: showId) }
        switch outcome {
        case let .success(detail):
            state = .loaded(detail)
            authExpired = false
        case .unauthorized:
            authExpired = true
            state = .failed(StoreOutcome<ShowDetail>.unauthorizedMessage)
        case let .failure(message):
            state = .failed(message)
        }
    }
}
