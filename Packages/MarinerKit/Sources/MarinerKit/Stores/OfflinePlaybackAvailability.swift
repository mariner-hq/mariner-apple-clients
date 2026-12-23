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
/// instance belongs to a view lifetime. The default path reuses the session
/// `DownloadsStore` probe cache so failed-Home and Continue Watching validation
/// share one generation-fenced verdict per copy; tests can inject the bounded
/// file validator directly. It keeps only bounded playable/invalid results
/// keyed by copy id and generation and never writes server state.
@MainActor @Observable
public final class OfflinePlaybackAvailability {
    private enum Validation {
        case sharedDownloadsStore
        case fileValidator(OfflinePlaybackFileValidator)
    }

    public private(set) var hasValidatedPlayableCopies = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let restore: @MainActor (DownloadsStore) async -> Void
    @ObservationIgnored private let validation: Validation

    public convenience init() {
        self.init(
            restore: { await $0.restoreLocalCopies() },
            validation: .sharedDownloadsStore
        )
    }

    convenience init(
        restore: @escaping @MainActor (DownloadsStore) async -> Void,
        probe: @escaping OfflinePlaybackFileValidator.Probe
    ) {
        self.init(
            restore: restore,
            validation: .fileValidator(OfflinePlaybackFileValidator(probe: probe))
        )
    }

    private init(
        restore: @escaping @MainActor (DownloadsStore) async -> Void,
        validation: Validation
    ) {
        self.restore = restore
        self.validation = validation
    }

    public func refresh(
        downloads: DownloadsStore?,
        isCurrentViewer: @escaping @MainActor () -> Bool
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
            if case let .fileValidator(validator) = validation {
                await validator.clear()
            }
            return
        }
        let playable: Bool
        switch validation {
        case .sharedDownloadsStore:
            playable = await hasPlayableCopy(in: snapshot, downloads: downloads)
        case let .fileValidator(validator):
            playable = await validator.hasPlayableCopy(in: snapshot)
        }
        guard isCurrent(token, downloads, isCurrentViewer),
              downloads.localCopiesSnapshot == snapshot else { return }
        hasValidatedPlayableCopies = playable
    }

    /// Reuses the session DownloadsStore's coalesced generation-fenced probe
    /// cache, retrying transient failures on later refreshes and skipping
    /// permanent unsupported copies. Stops at the first playable copy so the
    /// fallback route decision is bounded.
    private func hasPlayableCopy(
        in snapshot: OfflineLocalCopiesSnapshot,
        downloads: DownloadsStore
    ) async -> Bool {
        for copy in snapshot.copies {
            guard !Task.isCancelled else { return false }
            guard downloads.localCopiesSnapshot == snapshot,
                  !downloads.isInvalidated,
                  !downloads.authExpired
            else { return false }
            if downloads.playableLocalCopy(
                for: copy.mediaItemID,
                downloadID: copy.downloadID
            ) != nil {
                return true
            }
            await downloads.validatePlaybackIfNeeded(
                for: copy.mediaItemID,
                downloadID: copy.downloadID,
                retryingTransientFailure: true
            )
            guard !Task.isCancelled else { return false }
            guard downloads.localCopiesSnapshot == snapshot,
                  !downloads.isInvalidated,
                  !downloads.authExpired
            else { return false }
            if downloads.playableLocalCopy(
                for: copy.mediaItemID,
                downloadID: copy.downloadID
            ) != nil {
                return true
            }
        }
        return false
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
