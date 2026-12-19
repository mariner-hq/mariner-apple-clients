import Foundation
import Observation

/// Debounced people search source for the browse filter person picker. One
/// in-flight query owns results; shorter queries clear options without sending
/// a request.
@MainActor
@Observable
public final class PeopleSearchStore {
    public private(set) var people: [Person] = []
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false

    @ObservationIgnored private var requestID: UUID?

    public init() {}

    public func clear() {
        requestID = nil
        people = []
        isLoading = false
        errorMessage = nil
        authExpired = false
    }

    public func search(query: String, client: MarinerClient) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            clear()
            return
        }
        guard !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        isLoading = true
        errorMessage = nil
        authExpired = false
        people = []
        let outcome = await StoreOperation.cancellable {
            try await client.search(query: trimmed, limit: 8)
        }
        guard requestID == id else { return }
        isLoading = false
        switch outcome {
        case let .success(page)?:
            people = page.people
            errorMessage = nil
            authExpired = false
        case .unauthorized?:
            people = []
            authExpired = true
            errorMessage = MarinerError.unauthorized.localizedDescription
        case let .failure(message)?:
            people = []
            errorMessage = message
        case nil:
            break
        }
    }
}
