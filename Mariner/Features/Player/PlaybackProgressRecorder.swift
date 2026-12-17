import Foundation
import MarinerKit

/// Serializes resume-position saves for one player session: throttles periodic
/// ticks, persists final positions on end/close, and never stacks requests.
@MainActor
final class PlaybackProgressRecorder {
    private var lastSavedPosition: Double = -1
    private var isSaving = false

    func reset() {
        lastSavedPosition = -1
        isSaving = false
    }

    func recordIfNeeded(
        client: MarinerClient,
        itemId: String,
        position: Double,
        duration: Double,
        onUnauthorized: @escaping @MainActor () -> Void
    ) {
        guard !isSaving, duration > 0, position > 0 else { return }
        guard abs(position - lastSavedPosition) >= 5 else { return }
        record(
            client: client,
            itemId: itemId,
            position: position,
            duration: duration,
            onUnauthorized: onUnauthorized
        )
    }

    func recordFinal(
        client: MarinerClient,
        itemId: String,
        position: Double,
        duration: Double,
        onUnauthorized: @escaping @MainActor () -> Void
    ) {
        guard duration > 0 else { return }
        record(
            client: client,
            itemId: itemId,
            position: position,
            duration: duration,
            onUnauthorized: onUnauthorized
        )
    }

    private func record(
        client: MarinerClient,
        itemId: String,
        position: Double,
        duration: Double,
        onUnauthorized: @escaping @MainActor () -> Void
    ) {
        lastSavedPosition = position
        isSaving = true
        Task { [weak self] in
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
