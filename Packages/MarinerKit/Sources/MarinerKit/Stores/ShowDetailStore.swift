import Foundation
import Observation

/// Loads one show with seasons and aggregated credits.
@MainActor
@Observable
public final class ShowDetailStore {
    public private(set) var state: LoadState<ShowDetail> = .idle

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    private var loadedId: String?

    public init() {}

    public func load(showId: String, client: MarinerClient, force: Bool = false) async {
        if !force, loadedId == showId, case .loaded = state { return }
        guard let requestId = loadState.startRequest() else { return }
        if loadedId != showId {
            loadedId = showId
            state = .loading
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
        } else if state.value == nil {
            state = loadState.errorMessage.map(LoadState.failed) ?? .idle
        }
    }
}
