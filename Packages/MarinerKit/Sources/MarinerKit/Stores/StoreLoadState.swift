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
    private(set) var authRevision: UInt64 = 0

    mutating func recordExpiry() {
        authRevision &+= 1
        authExpired = true
    }

    /// A success may clear only an expiry already known at request start.
    /// A late success must neither erase a newer 401 nor revive a resolved one.
    mutating func recordSuccess(since revision: UInt64?) {
        if revision == nil || revision == authRevision { authExpired = false }
    }
    private var requestID: UUID?

    /// A replacement owns both channels. A page may only start while idle.
    mutating func startRequest(more: Bool = false) -> UUID? {
        guard !Task.isCancelled, !more || requestID == nil else { return nil }
        let id = UUID()
        requestID = id
        if more {
            beginLoadMore()
        } else {
            isLoadingMore = false
            beginLoad()
        }
        return id
    }

    func owns(_ id: UUID) -> Bool { requestID == id }

    /// Release and commit in one actor turn. A superseded request cannot
    /// clear the successor's loading flags, even on cancellation or failure.
    mutating func finishRequest(_ id: UUID) -> Bool {
        guard owns(id) else { return false }
        requestID = nil
        finishLoad()
        finishLoadMore()
        return true
    }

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

    /// A page cancellation is unexpected only while the caller still owns the
    /// task and no authorization change occurred since the request started.
    /// Intentional task cancellation during navigation or teardown, and auth
    /// changes, stay quiet and never consume the bounded retry budget.
    func cancellationIsUnexpected(since authRevision: UInt64) -> Bool {
        !Task.isCancelled && self.authRevision == authRevision && !authExpired
    }
}

/// Cancelable waiters coalesced behind one active store load. Cancelling a
/// waiter releases only that waiter; the initiating load keeps running, and a
/// still-current waiter can recover when the initiating task was cancelled.
@MainActor
final class StoreLoadWaiters {
    private var continuations: [UUID: CheckedContinuation<Void, Never>] = [:]

    var count: Int { continuations.count }

    func wait(
        whileActive isActive: @MainActor () -> Bool,
        onRegister: @MainActor () -> Void = {}
    ) async {
        guard !Task.isCancelled else { return }
        let waiter = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isActive(), !Task.isCancelled {
                    continuations[waiter] = continuation
                    onRegister()
                } else {
                    continuation.resume()
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.cancel(waiter)
            }
        }
    }

    private func cancel(_ waiter: UUID) {
        guard let continuation = continuations.removeValue(forKey: waiter) else { return }
        continuation.resume()
    }

    func notifyFinished() {
        guard !continuations.isEmpty else { return }
        let pending = continuations
        continuations.removeAll()
        for continuation in pending.values {
            continuation.resume()
        }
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
    func applyPrimary(to state: inout StoreLoadState, since revision: UInt64? = nil) -> Value? {
        switch self {
        case let .success(value):
            state.recordSuccess(since: revision)
            return value
        case .unauthorized:
            state.recordExpiry()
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
        since revision: UInt64? = nil,
        errorKeyPath: WritableKeyPath<StoreLoadState, String?> = \.errorMessage
    ) -> Value? {
        switch self {
        case let .success(value):
            state.recordSuccess(since: revision)
            return value
        case .unauthorized:
            state.recordExpiry()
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
    /// Nil means the caller should release ownership without publishing an
    /// error. Cancellation is identified by type, never by display text.
    static func cancellable<Value: Sendable>(
        _ operation: () async throws -> Value
    ) async -> StoreOutcome<Value>? {
        guard !Task.isCancelled else { return nil }
        do {
            let value = try await operation()
            return Task.isCancelled ? nil : .success(value)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { return nil }
            if case MarinerError.unauthorized = error { return .unauthorized }
            return .failure(error.localizedDescription)
        }
    }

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

/// Only the end marker changes identity after an append. A short page may
/// leave it visible even though the scroll position did not change.
public enum PageFooter: Equatable, Sendable {
    case hidden
    case automatic(UUID, isLoading: Bool)
    case failed(String)
    case stalled
}

struct StorePagination: Sendable {
    /// Server rows consumed, independent of the number of unique visible IDs.
    private(set) var offset = 0
    private(set) var hasMore = false
    private var boundary = UUID()
    private var consecutiveEmptyAppends = 0
    private var consecutiveUnexpectedCancellations = 0

    func footer(state: StoreLoadState, hasMore: Bool) -> PageFooter {
        guard hasMore, !state.authExpired, !state.isLoading, state.errorMessage == nil else { return .hidden }
        if let message = state.loadMoreError { return .failed(message) }
        if !state.isLoadingMore,
           consecutiveEmptyAppends >= 2 || consecutiveUnexpectedCancellations >= 2 {
            return .stalled
        }
        return .automatic(boundary, isLoading: state.isLoadingMore)
    }

    /// True when the footer currently exposes an explicit retry fallback.
    func requiresExplicitRetry(state: StoreLoadState, hasMore: Bool) -> Bool {
        guard hasMore, !state.authExpired, !state.isLoading, state.errorMessage == nil else { return false }
        if state.loadMoreError != nil { return true }
        return !state.isLoadingMore
            && (consecutiveEmptyAppends >= 2 || consecutiveUnexpectedCancellations >= 2)
    }

    mutating func beginExplicitRetry() {
        consecutiveEmptyAppends = 0
        consecutiveUnexpectedCancellations = 0
    }

    mutating func replace(count: Int, total: Int) {
        offset = 0
        advance(count: count, total: total, grew: true)
    }

    /// One fully overlapping or filtered batch can be legitimate. If the
    /// next one also contributes no rows, stop until an explicit retry.
    mutating func advance(count: Int, total: Int, grew: Bool, keysetBoundary: Int? = nil) {
        boundary = UUID()
        consecutiveEmptyAppends = grew ? 0 : consecutiveEmptyAppends + 1
        consecutiveUnexpectedCancellations = 0
        offset = keysetBoundary ?? (offset + count)
        hasMore = count > 0 && offset < total
    }

    /// An owned page request ended without a page. Re-arming changes the
    /// automatic footer identity so a visible footer rechecks visibility when
    /// the screen returns. Only consecutive unexpected transport
    /// cancellations count toward the bounded fallback button; intentional
    /// task cancellation on navigation, teardown or an auth change resets the
    /// streak without publishing an error.
    mutating func cancelPage(unexpected: Bool) {
        boundary = UUID()
        if unexpected {
            consecutiveUnexpectedCancellations = min(consecutiveUnexpectedCancellations + 1, 2)
        } else {
            consecutiveUnexpectedCancellations = 0
        }
    }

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
