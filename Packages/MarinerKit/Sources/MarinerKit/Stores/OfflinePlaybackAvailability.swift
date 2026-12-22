import Foundation
import Observation

/// One account-owned local copy in the order published by `DownloadsStore`.
/// `generation` changes whenever the repository restores, commits or replaces
/// the copy, giving availability checks a stable scoped identity without
/// retaining paths or file dates in a validation cache.
public struct OfflineLocalCopy: Sendable, Equatable, Hashable {
    public let downloadID: String
    public let mediaItemID: String
    public let url: URL
    public let generation: UUID

    init(_ copy: OfflineCopy) {
        self.init(
            downloadID: copy.item.id,
            mediaItemID: copy.item.mediaItemId,
            url: copy.url,
            generation: copy.generation
        )
    }

    public init(
        downloadID: String,
        mediaItemID: String,
        url: URL,
        generation: UUID
    ) {
        self.downloadID = downloadID
        self.mediaItemID = mediaItemID
        self.url = url
        self.generation = generation
    }
}

/// Published in-memory local-copy snapshot. `generation` advances only when
/// copy membership or store invalidation changes, so view task triggers can
/// compare one integer instead of rebuilding path strings in the body.
public struct OfflineLocalCopiesSnapshot: Sendable, Equatable {
    public static let empty = OfflineLocalCopiesSnapshot(
        generation: 0,
        isInvalidated: false,
        copies: []
    )

    public let generation: UInt64
    public let isInvalidated: Bool
    public let copies: [OfflineLocalCopy]

    public init(
        generation: UInt64,
        isInvalidated: Bool,
        copies: [OfflineLocalCopy]
    ) {
        self.generation = generation
        self.isInvalidated = isInvalidated
        self.copies = copies
    }
}

/// Existing shell navigation policy: full navigation always lists Downloads;
/// simple and kid navigation expose it only when local copies exist. Home
/// error routing additionally requires validated playable copies.
public enum OfflineDownloadsNavigationPolicy {
    public static func allowsDownloads(
        for navigationSet: MarinerNavSet,
        hasLocalCopies: Bool
    ) -> Bool {
        switch navigationSet {
        case .full:
            return true
        case .simple, .kid:
            return hasLocalCopies
        }
    }
}

/// Shared account-scoped validation for Home offline fallback routing. One
/// instance belongs to a view lifetime; its validator is not global, delegates
/// file inspection to `OfflineMediaProbe.shared`, and keeps only bounded
/// playable/invalid results keyed by copy id and generation.
@MainActor @Observable
public final class OfflinePlaybackAvailability {
    public private(set) var hasValidatedPlayableCopies = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let restore: @MainActor (DownloadsStore) async -> Void
    @ObservationIgnored private let validator: OfflinePlaybackFileValidator

    public convenience init() {
        self.init(
            restore: { await $0.restoreLocalCopies() },
            probe: { try await OfflineMediaProbe.shared.isPlayable($0) }
        )
    }

    init(
        restore: @escaping @MainActor (DownloadsStore) async -> Void,
        probe: @escaping OfflinePlaybackFileValidator.Probe
    ) {
        self.restore = restore
        validator = OfflinePlaybackFileValidator(probe: probe)
    }

    public func refresh(
        downloads: DownloadsStore?,
        isCurrentViewer: @MainActor () -> Bool
    ) async {
        generation += 1
        let token = generation
        hasValidatedPlayableCopies = false
        guard isCurrentViewer(), let downloads,
              !downloads.isInvalidated, !downloads.authExpired else { return }
        await restore(downloads)
        guard isCurrent(token, downloads, isCurrentViewer) else { return }
        let snapshot = downloads.localCopiesSnapshot
        guard !snapshot.isInvalidated else {
            await validator.clear()
            return
        }
        let playable = await validator.hasPlayableCopy(in: snapshot)
        guard isCurrent(token, downloads, isCurrentViewer),
              downloads.localCopiesSnapshot == snapshot else { return }
        hasValidatedPlayableCopies = playable
    }

    public func reset() {
        generation += 1
        hasValidatedPlayableCopies = false
    }

    private func isCurrent(
        _ token: Int,
        _ downloads: DownloadsStore,
        _ check: @MainActor () -> Bool
    ) -> Bool {
        token == generation && !Task.isCancelled && check()
            && !downloads.isInvalidated && !downloads.authExpired
    }
}

/// Aggregates probes from the shared off-main `OfflineMediaProbe`. Results
/// are cached only for the current copy id plus repository generation; paths
/// and modification dates are never retained, and cancellation or transient
/// probe errors are not cached. Stale generations are pruned on every snapshot
/// check.
actor OfflinePlaybackFileValidator {
    typealias Probe = @Sendable (URL) async throws -> Bool

    private struct Key: Hashable, Sendable {
        let downloadID: String
        let generation: UUID
    }

    private enum Validation: Sendable {
        case playable
        case invalid
        case transient
        case cancelled
    }

    private var cache: [Key: Bool] = [:]
    private let probe: Probe

    init(probe: @escaping Probe) {
        self.probe = probe
    }

    func clear() {
        cache.removeAll()
    }

    func hasPlayableCopy(in snapshot: OfflineLocalCopiesSnapshot) async -> Bool {
        let currentKeys = Set(snapshot.copies.map {
            Key(downloadID: $0.downloadID, generation: $0.generation)
        })
        cache = cache.filter { currentKeys.contains($0.key) }
        for copy in snapshot.copies {
            guard !Task.isCancelled else { return false }
            let key = Key(downloadID: copy.downloadID, generation: copy.generation)
            if let cached = cache[key] {
                if cached { return true }
                continue
            }
            switch await validate(copy.url) {
            case .playable:
                guard !Task.isCancelled else { return false }
                cache[key] = true
                return true
            case .invalid:
                guard !Task.isCancelled else { return false }
                cache[key] = false
            case .transient:
                continue
            case .cancelled:
                return false
            }
        }
        return false
    }

    private func validate(_ url: URL) async -> Validation {
        guard !Task.isCancelled else { return .cancelled }
        do {
            let playable = try await probe(url)
            guard !Task.isCancelled else { return .cancelled }
            return playable ? .playable : .invalid
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Task.isCancelled { return .cancelled }
            return .transient
        }
    }
}
