import Foundation
import Observation

/// Main-actor isolated wrapper for the refresh viewer check so structured
/// validation tasks can recheck account ownership without moving the closure
/// off the main actor.
@MainActor
private final class HomeContinueWatchingViewerGuard: @unchecked Sendable {
    private let check: @MainActor () -> Bool

    init(_ check: @escaping @MainActor () -> Bool) {
        self.check = check
    }

    func isCurrent() -> Bool {
        check()
    }
}

/// Account-scoped Home Continue Watching resolver. Validates saved download
/// renditions with the one DownloadsStore probe cache, publishes playable local
/// resume state newest viewing first, and fences stale validation results across
/// viewer, store and resume changes. Refreshes retain the previous resolution
/// while re-evaluating current store state, then publish incrementally as
/// bounded probes complete. It performs no network request and writes no server
/// state.
@MainActor @Observable
public final class HomeLocalContinueWatchingStore {
    public private(set) var resolution = HomeLocalContinueWatchingResolution.empty

    /// Maximum number of identities validated concurrently. Each worker checks
    /// one identity's renditions newest first, so at most this many probes are
    /// in flight at once.
    static let maxConcurrentValidations = 3

    @ObservationIgnored private var generation = 0

    public init() {}

    public func refresh(
        downloads: DownloadsStore?,
        isCurrentViewer: @escaping @MainActor () -> Bool
    ) async {
        generation &+= 1
        let token = generation
        guard isCurrentViewer(), let downloads,
              !downloads.isInvalidated, !downloads.authExpired else {
            resolution = .empty
            return
        }
        await downloads.restoreLocalCopies()
        guard token == generation, !Task.isCancelled else { return }
        guard isCurrentViewer(), !downloads.isInvalidated, !downloads.authExpired else {
            resolution = .empty
            return
        }
        let fence = Fence(downloads)
        // Publish the accepted store state before any slow probe so removed
        // copies disappear and resume progress ticks update without blanking
        // the rail or waiting for validation to finish.
        publishResolution(downloads)
        let plan = validationPlan(for: downloads)
        guard !plan.items.isEmpty else { return }
        let viewer = HomeContinueWatchingViewerGuard(isCurrentViewer)

        await withTaskGroup(of: Void.self) { group in
            let items = plan.items
            var nextIndex = 0
            let initial = min(Self.maxConcurrentValidations, items.count)
            while nextIndex < initial {
                let item = items[nextIndex]
                nextIndex += 1
                group.addTask {
                    await self.validate(
                        item: item,
                        downloads: downloads,
                        token: token,
                        fence: fence,
                        viewer: viewer
                    )
                }
            }

            while await group.next() != nil {
                guard token == generation else {
                    group.cancelAll()
                    break
                }
                guard viewer.isCurrent(),
                      !downloads.isInvalidated,
                      !downloads.authExpired
                else {
                    resolution = .empty
                    group.cancelAll()
                    break
                }
                guard !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                let unchanged = Fence(downloads) == fence
                publishResolution(downloads)
                guard unchanged else {
                    group.cancelAll()
                    break
                }
                guard nextIndex < items.count else { continue }
                let item = items[nextIndex]
                nextIndex += 1
                group.addTask {
                    await self.validate(
                        item: item,
                        downloads: downloads,
                        token: token,
                        fence: fence,
                        viewer: viewer
                    )
                }
            }
            group.cancelAll()
        }

        guard token == generation, !Task.isCancelled else { return }
        guard isCurrentViewer(), !downloads.isInvalidated, !downloads.authExpired else {
            resolution = .empty
            return
        }
        publishResolution(downloads)
    }

    public func reset() {
        generation &+= 1
        resolution = .empty
    }

    private func validate(
        item: ValidationItem,
        downloads: DownloadsStore,
        token: Int,
        fence: Fence,
        viewer: HomeContinueWatchingViewerGuard
    ) async {
        for candidate in item.candidates {
            guard token == generation, !Task.isCancelled else { return }
            guard viewer.isCurrent(),
                  !downloads.isInvalidated,
                  !downloads.authExpired
            else {
                resolution = .empty
                return
            }
            guard Fence(downloads) == fence else { return }
            if downloads.playableLocalCopy(
                for: item.itemID,
                downloadID: candidate
            ) != nil {
                publishResolution(downloads)
                return
            }
            await downloads.validatePlaybackIfNeeded(
                for: item.itemID,
                downloadID: candidate,
                retryingTransientFailure: true
            )
            guard token == generation, !Task.isCancelled else { return }
            guard viewer.isCurrent(),
                  !downloads.isInvalidated,
                  !downloads.authExpired
            else {
                resolution = .empty
                return
            }
            guard Fence(downloads) == fence else { return }
            publishResolution(downloads)
            if downloads.playableLocalCopy(
                for: item.itemID,
                downloadID: candidate
            ) != nil {
                return
            }
        }
    }

    private struct Fence: Equatable, Sendable {
        let snapshotGeneration: UInt64
        let resumeRevision: UInt64

        @MainActor init(_ downloads: DownloadsStore) {
            snapshotGeneration = downloads.localCopiesSnapshot.generation
            resumeRevision = downloads.localResumeRevision
        }
    }

    private struct ValidationItem: Sendable {
        let itemID: String
        let updatedAt: Int
        let candidates: [String]
    }

    private struct ValidationPlan {
        let items: [ValidationItem]
    }

    /// Produces, per identity, the in-progress rendition download ids newest
    /// viewing first. Identities are ordered newest viewing first so a slow
    /// probe for an older title cannot delay newer cards. Identities whose
    /// newest local event completed or whose newest event is not a valid
    /// in-progress resume need no probe.
    private func validationPlan(for downloads: DownloadsStore) -> ValidationPlan {
        let events = downloads.localPlaybackCopies.compactMap { copy -> HomeLocalContinueWatchingEvent? in
            guard let resume = copy.resume else { return nil }
            return HomeLocalContinueWatchingEvent(
                itemID: copy.itemID,
                downloadID: copy.downloadID,
                title: copy.title,
                resume: resume,
                isPlayable: false
            )
        }
        var grouped: [String: [HomeLocalContinueWatchingEvent]] = [:]
        for event in events {
            grouped[event.itemID, default: []].append(event)
        }
        var items: [ValidationItem] = []
        for (itemID, group) in grouped {
            let sorted = group.sorted(by: Self.eventPrecedes)
            guard let newest = sorted.first, !newest.resume.completed else { continue }
            let ids = sorted.compactMap { event -> String? in
                guard !event.resume.completed,
                      HomeLocalContinueWatching.validPosition(
                          position: event.resume.positionSeconds,
                          duration: event.resume.durationSeconds
                      ) != nil
                else { return nil }
                return event.downloadID
            }
            guard !ids.isEmpty else { continue }
            items.append(
                ValidationItem(
                    itemID: itemID,
                    updatedAt: newest.resume.updatedAt,
                    candidates: ids
                )
            )
        }
        items.sort {
            if $0.updatedAt != $1.updatedAt {
                return $0.updatedAt > $1.updatedAt
            }
            return $0.itemID < $1.itemID
        }
        return ValidationPlan(items: items)
    }

    private static func eventPrecedes(
        _ lhs: HomeLocalContinueWatchingEvent,
        _ rhs: HomeLocalContinueWatchingEvent
    ) -> Bool {
        if lhs.resume.updatedAt != rhs.resume.updatedAt {
            return lhs.resume.updatedAt > rhs.resume.updatedAt
        }
        if lhs.resume.completed != rhs.resume.completed {
            return lhs.resume.completed
        }
        return lhs.downloadID < rhs.downloadID
    }

    /// Rebuilds the published resolution from the current store state only.
    /// Validation verdicts are read through the generation-fenced store lookup
    /// so a stale or removed copy can never stay publishable.
    private func publishResolution(_ downloads: DownloadsStore) {
        let events = makeEvents(downloads: downloads)
        let copyItemIDs = Set(downloads.localPlaybackCopies.map(\.itemID))
        let next = HomeContinueWatching.resolveLocal(
            events,
            localCopyItemIDs: copyItemIDs
        )
        if next != resolution {
            resolution = next
        }
    }

    private func makeEvents(
        downloads: DownloadsStore
    ) -> [HomeLocalContinueWatchingEvent] {
        downloads.localPlaybackCopies.compactMap { copy in
            guard let resume = copy.resume else { return nil }
            return HomeLocalContinueWatchingEvent(
                itemID: copy.itemID,
                downloadID: copy.downloadID,
                title: copy.title,
                resume: resume,
                isPlayable: downloads.playableLocalCopy(
                    for: copy.itemID,
                    downloadID: copy.downloadID
                ) != nil
            )
        }
    }
}
