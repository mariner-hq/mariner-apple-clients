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
        recordIfNeeded(
            position: position,
            duration: duration,
            save: {
                _ = try await client.updatePlaybackState(
                    itemId: itemId,
                    positionSeconds: position,
                    durationSeconds: duration
                )
            },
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
        recordFinal(
            position: position,
            duration: duration,
            save: {
                _ = try await client.updatePlaybackState(
                    itemId: itemId,
                    positionSeconds: position,
                    durationSeconds: duration
                )
            },
            onUnauthorized: onUnauthorized
        )
    }

    /// Saves a throttled progress tick using an injected save closure.
    @discardableResult
    public func recordIfNeeded(
        position: Double,
        duration: Double,
        save: @escaping @MainActor () async throws -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        guard !isSaving, duration > 0, position > 0 else { return nil }
        guard abs(position - lastSavedPosition) >= 5 else { return nil }
        return record(
            position: position,
            save: save,
            onUnauthorized: onUnauthorized
        )
    }

    /// Saves a final progress position using an injected save closure.
    @discardableResult
    public func recordFinal(
        position: Double,
        duration: Double,
        save: @escaping @MainActor () async throws -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        guard duration > 0 else { return nil }
        return record(
            position: position,
            save: save,
            onUnauthorized: onUnauthorized
        )
    }

    @discardableResult
    private func record(
        position: Double,
        save: @escaping @MainActor () async throws -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        lastSavedPosition = position
        isSaving = true
        return Task { [weak self] in
            defer { self?.isSaving = false }
            do {
                try await save()
            } catch MarinerError.unauthorized {
                onUnauthorized()
            } catch {
                MarinerLog.playback.info("Playback progress save failed transiently")
            }
        }
    }
}
