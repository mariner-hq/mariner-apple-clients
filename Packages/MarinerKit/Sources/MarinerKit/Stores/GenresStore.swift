import Foundation
import Observation

@MainActor
@Observable
public final class GenresStore {
    public private(set) var genres: [Genre] = []
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false

    public init() {}

    public func load(client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            genres = try await client.genres()
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
