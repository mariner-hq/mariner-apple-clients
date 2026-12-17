import Foundation

/// Serializes resume-position saves for one player session: throttles periodic
/// ticks, persists final positions on end/close, and never stacks requests.
@MainActor
public final class PlaybackProgressRecorder {
    private var lastSavedPosition: Double = -1
    private var isSaving = false

    public init() {}

    public func reset() {
        lastSavedPosition = -1
        isSaving = false
    }

    @discardableResult
    public func recordIfNeeded(
        client: MarinerClient,
        itemId: String,
        position: Double,
        duration: Double,
        onUnauthorized: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        guard !isSaving, duration > 0, position > 0 else { return nil }
        guard abs(position - lastSavedPosition) >= 5 else { return nil }
        return record(
            client: client,
            itemId: itemId,
            position: position,
            duration: duration,
            onUnauthorized: onUnauthorized
        )
    }

    @discardableResult
    public func recordFinal(
        client: MarinerClient,
        itemId: String,
        position: Double,
        duration: Double,
        onUnauthorized: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        guard duration > 0 else { return nil }
        return record(
            client: client,
            itemId: itemId,
            position: position,
            duration: duration,
            onUnauthorized: onUnauthorized
        )
    }

    @discardableResult
    private func record(
        client: MarinerClient,
        itemId: String,
        position: Double,
        duration: Double,
        onUnauthorized: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        lastSavedPosition = position
        isSaving = true
        return Task { [weak self] in
            defer { self?.isSaving = false }
            do {
                _ = try await client.updatePlaybackState(
                    itemId: itemId,
                    positionSeconds: position,
                    durationSeconds: duration
                )
            } catch MarinerError.unauthorized {
                onUnauthorized()
            } catch {
                MarinerLog.playback.info("Playback progress save failed transiently")
            }
        }
    }
}
