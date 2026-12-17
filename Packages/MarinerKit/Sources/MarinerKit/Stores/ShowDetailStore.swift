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
        do {
            let detail = try await client.show(id: showId)
            state = .loaded(detail)
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            state = .failed((MarinerError.unauthorized as Error).localizedDescription)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
