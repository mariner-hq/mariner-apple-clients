import Foundation
import Observation

/// Owns the debounced live match count for a draft smart playlist. One
/// `POST /api/v1/browse` request with `limit: 1`; stale or superseded previews
/// cannot publish a count or error.
@MainActor
@Observable
public final class SmartPlaylistPreviewStore {
    public private(set) var total: Int?

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    public init() {}

    public func load(rules: JSONValue?, sorts: [String], client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.smartPlaylistPreview(rules: rules, sorts: sorts)
        }
        guard loadState.finishRequest(id) else { return }
        guard let outcome else { return }
        if let value = outcome.applyPrimary(to: &loadState, since: revision) {
            total = value
        } else {
            total = nil
        }
    }
}
