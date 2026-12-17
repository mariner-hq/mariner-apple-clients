import Foundation

/// Shared loading, mutation and error state for `@Observable` stores. Stores
/// keep one of these in an observable stored property and forward their
/// existing public properties to it, so observation and public API stay
/// unchanged while duplicated flag/catch boilerplate disappears.
struct StoreLoadState: Sendable, Equatable {
    var isLoading = false
    var isLoadingMore = false
    var isMutating = false
    var errorMessage: String?
    var loadMoreError: String?
    var authExpired = false

    mutating func beginLoad() {
        isLoading = true
        errorMessage = nil
        loadMoreError = nil
    }

    mutating func finishLoad() {
        isLoading = false
    }

    mutating func beginLoadMore() {
        isLoadingMore = true
        loadMoreError = nil
    }

    mutating func finishLoadMore() {
        isLoadingMore = false
    }

    mutating func beginMutation() {
        isMutating = true
        errorMessage = nil
    }

    mutating func finishMutation() {
        isMutating = false
    }
}

/// Outcome of a store async operation after mapping errors into the two
/// channels stores expose: session expiry and a plain-language message.
enum StoreOutcome<Value: Sendable>: Sendable {
    case success(Value)
    case unauthorized
    case failure(String)

    /// Plain-language message for the unauthorized case so stores that show a
    /// load error keep the exact text they displayed before.
    static var unauthorizedMessage: String {
        MarinerError.unauthorized.localizedDescription
    }

    var value: Value? {
        if case let .success(value) = self { return value }
        return nil
    }

    var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        return false
    }

    /// Applies the outcome to the primary load channel; returns the value on
    /// success and updates auth expiry or error text otherwise.
    @discardableResult
    func applyPrimary(to state: inout StoreLoadState) -> Value? {
        switch self {
        case let .success(value):
            state.authExpired = false
            return value
        case .unauthorized:
            state.authExpired = true
            state.errorMessage = Self.unauthorizedMessage
            return nil
        case let .failure(message):
            state.errorMessage = message
            return nil
        }
    }

    /// Applies the outcome to the paginated append channel; failures land in
    /// `loadMoreError` while 401s only flag session expiry.
    @discardableResult
    func applyLoadMore(to state: inout StoreLoadState) -> Value? {
        switch self {
        case let .success(value):
            state.authExpired = false
            return value
        case .unauthorized:
            state.authExpired = true
            return nil
        case let .failure(message):
            state.loadMoreError = message
            return nil
        }
    }

    /// Applies the outcome to a mutation channel; callers update model fields
    /// on success and choose which error property receives the message.
    @discardableResult
    func applyMutation(
        to state: inout StoreLoadState,
        errorKeyPath: WritableKeyPath<StoreLoadState, String?> = \.errorMessage
    ) -> Value? {
        switch self {
        case let .success(value):
            state.authExpired = false
            return value
        case .unauthorized:
            state.authExpired = true
            return nil
        case let .failure(message):
            state[keyPath: errorKeyPath] = message
            return nil
        }
    }
}

/// Runs one store async operation and maps thrown errors into `StoreOutcome`.
@MainActor
enum StoreOperation {
    static func run<Value: Sendable>(
        _ operation: () async throws -> Value
    ) async -> StoreOutcome<Value> {
        do {
            return .success(try await operation())
        } catch MarinerError.unauthorized {
            return .unauthorized
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}

/// Ordered deduplication for paginated stores whose cursor/offset pages can
/// overlap.
enum StorePagination {
    /// Appends elements from `incoming` whose `id` is not already present,
    /// preserving order across page boundaries.
    static func appendUnique<Element>(
        _ incoming: [Element],
        to existing: inout [Element],
        id: (Element) -> String
    ) {
        var seen = Set(existing.map(id))
        for element in incoming where !seen.contains(id(element)) {
            existing.append(element)
            seen.insert(id(element))
        }
    }
}
