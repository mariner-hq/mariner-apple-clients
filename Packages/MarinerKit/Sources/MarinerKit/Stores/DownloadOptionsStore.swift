import Foundation
import Observation

@MainActor
@Observable
public final class DownloadOptionsStore {
    public private(set) var options: DownloadOptions?
    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    public init() {}

    public func load(itemId: String, client: MarinerClient) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        let outcome = await StoreOperation.run { try await client.downloadOptions(itemId: itemId) }
        if let value = outcome.applyPrimary(to: &loadState) {
            options = value
        }
    }
}
