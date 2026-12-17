import Foundation

/// Polls marker analysis and trickplay generation without leaking task
/// lifecycle mutations into `PlayerModel`. Cancelling stops all polling.
@MainActor
public final class PlayerExtrasPoller {
    private let sleep: @MainActor (Duration) async throws -> Void
    private(set) var markerTask: Task<Void, Never>?
    private(set) var trickplayTask: Task<Void, Never>?

    public convenience init() {
        self.init(sleep: { try await Task.sleep(for: $0) })
    }

    init(sleep: @escaping @MainActor (Duration) async throws -> Void) {
        self.sleep = sleep
    }

    deinit {
        markerTask?.cancel()
        trickplayTask?.cancel()
    }

    public func startMarkerPolling(
        itemId: String,
        client: MarinerClient,
        onMarkers: @escaping @MainActor (MarkersResponse) -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) {
        markerTask?.cancel()
        markerTask = poll(onUnauthorized: onUnauthorized) {
            let response = try await client.markers(itemId: itemId)
            try Task.checkCancellation()
            onMarkers(response)
            return response.isAnalysisPending
        }
    }

    public func startTrickplayPolling(
        itemId: String,
        client: MarinerClient,
        onManifest: @escaping @MainActor (TrickplayManifest) -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) {
        trickplayTask?.cancel()
        trickplayTask = poll(onUnauthorized: onUnauthorized) {
            guard let manifest = try await client.trickplayManifest(itemId: itemId) else { return true }
            try Task.checkCancellation()
            onManifest(manifest)
            return false
        }
    }

    private func poll(
        onUnauthorized: @escaping @MainActor () -> Void,
        whilePending: @escaping @MainActor () async throws -> Bool
    ) -> Task<Void, Never> {
        Task { [sleep] in
            for _ in 0..<12 {
                do {
                    try await sleep(.seconds(5))
                    try Task.checkCancellation()
                    guard try await whilePending() else { return }
                } catch MarinerError.unauthorized {
                    guard !Task.isCancelled else { return }
                    onUnauthorized()
                    return
                } catch {
                    return
                }
            }
        }
    }

    public func cancel() {
        markerTask?.cancel()
        markerTask = nil
        trickplayTask?.cancel()
        trickplayTask = nil
    }
}
