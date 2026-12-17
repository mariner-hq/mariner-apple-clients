import Foundation
import Observation

@MainActor
@Observable
public final class DownloadOptionsStore {
    public private(set) var options: DownloadOptions?
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false

    public init() {}

    public func load(itemId: String, client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            options = try await client.downloadOptions(itemId: itemId)
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
