import Foundation

/// Marks the final progress write produced by a teardown, completion or item
/// replacement so the account store can accept exactly one retiring local
/// checkpoint after revocation without reopening ordinary late writes.
enum PlaybackProgressScope {
    @TaskLocal static var isFinalWrite = false
}

/// Serializes resume-position saves for one player session: throttles periodic
/// ticks, persists final positions on end/close, and never stacks requests.
@MainActor
public final class PlaybackProgressRecorder {
    // The throttle belongs to the item; the serial writer spans item changes.
    private final class Item {
        var savedPosition: Double = -1
        var savedFinal = false
    }

    private struct Write {
        let item: Item
        let position: Double
        let final: Bool
        let save: @MainActor () async throws -> Void
        let onUnauthorized: @MainActor () -> Void
    }

    private var item = Item()
    private var pending: [Write] = []
    private var drain: Task<Void, Never>?

    public init() {}

    public func reset() {
        item = Item()
        pending.removeAll { !$0.final }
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
        guard duration > 0, position > 0 else { return nil }
        guard drain != nil || abs(position - item.savedPosition) >= 5 else { return nil }
        return record(
            position: position,
            final: false,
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
            final: true,
            save: save,
            onUnauthorized: onUnauthorized
        )
    }

    @discardableResult
    private func record(
        position: Double,
        final: Bool,
        save: @escaping @MainActor () async throws -> Void,
        onUnauthorized: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        // Only the latest unsent tick matters. A final write is a barrier,
        // including across reset when autoplay advances to another item.
        if let last = pending.last, !last.final {
            pending.removeLast()
        }
        pending.append(Write(
            item: item, position: position, final: final,
            save: save, onUnauthorized: onUnauthorized
        ))
        if let drain { return drain }
        let task = Task {
            while !pending.isEmpty {
                let write = pending.removeFirst()
                let item = write.item
                guard write.final || abs(write.position - item.savedPosition) >= 5 else { continue }
                // End and close often report the same position. Only skip
                // the second attempt after the first one actually succeeded.
                if write.final, item.savedFinal, write.position == item.savedPosition { continue }
                do {
                    try await PlaybackProgressScope.$isFinalWrite.withValue(write.final) {
                        try await write.save()
                    }
                    item.savedPosition = write.position
                    item.savedFinal = write.final
                } catch MarinerError.unauthorized {
                    if self.item === item { write.onUnauthorized() }
                } catch {
                    MarinerLog.playback.info("Playback progress save failed transiently")
                }
            }
            drain = nil
        }
        drain = task
        return task
    }
}
