import Foundation
import Observation

@MainActor
@Observable
public final class GenresStore {
    public private(set) var genres: [Genre] = []
    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    public init() {}

    public func load(client: MarinerClient) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        let outcome = await StoreOperation.run { try await client.genres() }
        if let value = outcome.applyPrimary(to: &loadState) {
            genres = value
        }
    }
}
