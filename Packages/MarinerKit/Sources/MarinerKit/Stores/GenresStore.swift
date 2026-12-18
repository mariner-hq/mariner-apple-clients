import Foundation
import Observation

@MainActor
@Observable
public final class GenresStore {
    public private(set) var genres: [Genre] = []
    public private(set) var hasLoaded = false
    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    public init() {}

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable { try await client.genres() }
        if loadState.finishRequest(id), let value = outcome?.applyPrimary(to: &loadState) {
            genres = value
            hasLoaded = true
        }
    }
}
