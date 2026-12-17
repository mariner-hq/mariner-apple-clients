import Foundation

/// Polls marker analysis and trickplay generation without leaking task
/// lifecycle mutations into `PlayerModel`. Cancelling stops all polling.
@MainActor
public final class PlayerExtrasPoller {
    public init() {}
    private var markerTask: Task<Void, Never>?
    private var trickplayTask: Task<Void, Never>?

    public func startMarkerPolling(
        itemId: String,
        client: MarinerClient,
        onMarkers: @escaping @MainActor (MarkersResponse) -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) {
        markerTask?.cancel()
        markerTask = Task {
            for _ in 0..<12 {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                do {
                    let response = try await client.markers(itemId: itemId)
                    guard !Task.isCancelled else { return }
                    onMarkers(response)
                    if !response.isAnalysisPending { return }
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

    public func startTrickplayPolling(
        itemId: String,
        client: MarinerClient,
        onManifest: @escaping @MainActor (TrickplayManifest) -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) {
        trickplayTask?.cancel()
        trickplayTask = Task {
            for _ in 0..<12 {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                do {
                    if let manifest = try await client.trickplayManifest(itemId: itemId) {
                        guard !Task.isCancelled else { return }
                        onManifest(manifest)
                        return
                    }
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
