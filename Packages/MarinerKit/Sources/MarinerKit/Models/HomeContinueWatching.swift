import Foundation

/// One local download rendition with a saved resume record. `isPlayable`
/// reflects validated local bytes for the current copy generation; unvalidated
/// or unsupported copies stay out of Home playback.
public struct HomeLocalContinueWatchingEvent: Sendable, Equatable {
    public let itemID: String
    public let downloadID: String
    public let title: String
    public let resume: PlaybackState
    public let isPlayable: Bool

    public init(
        itemID: String,
        downloadID: String,
        title: String,
        resume: PlaybackState,
        isPlayable: Bool
    ) {
        self.itemID = itemID
        self.downloadID = downloadID
        self.title = title
        self.resume = resume
        self.isPlayable = isPlayable
    }
}

/// A server Continue Watching record. The current Home contract carries no
/// viewing timestamp or completion flag, so both remain optional and unknown
/// ordering falls back to a validated local resume for this device.
public struct HomeServerContinueWatchingEvent: Sendable, Equatable {
    public let item: MediaItem
    public let updatedAt: Int?
    public let completed: Bool

    public init(
        item: MediaItem,
        updatedAt: Int? = nil,
        completed: Bool = false
    ) {
        self.item = item
        self.updatedAt = updatedAt
        self.completed = completed
    }
}

/// One selected playable in-progress local resume. Its progress and exact
/// download route always describe the same rendition.
public struct HomeLocalContinueWatching: Sendable, Equatable, Identifiable {
    public let itemID: String
    public let downloadID: String
    public let title: String
    public let resume: PlaybackState

    public init(
        itemID: String,
        downloadID: String,
        title: String,
        resume: PlaybackState
    ) {
        self.itemID = itemID
        self.downloadID = downloadID
        self.title = title
        self.resume = resume
    }

    public var id: String { itemID }

    public var displayTitle: String {
        title.trimmedNonEmpty ?? AppLanguage.strings.common.untitled
    }

    public var progressFraction: Double? {
        Self.progressFraction(position: resume.positionSeconds, duration: resume.durationSeconds)
    }

    public var remainingSeconds: Double? {
        guard let fractionPosition = Self.validPosition(
            position: resume.positionSeconds,
            duration: resume.durationSeconds
        ) else { return nil }
        return resume.durationSeconds - fractionPosition.position
    }

    public var remainingMinutesRoundedUp: Int? {
        Self.minutesRoundedUp(remainingSeconds)
    }

    static func progressFraction(position: Double?, duration: Double?) -> Double? {
        guard let valid = validPosition(position: position, duration: duration) else { return nil }
        return min(max(valid.position / valid.duration, 0), 1)
    }

    static func validPosition(
        position: Double?,
        duration: Double?
    ) -> (position: Double, duration: Double)? {
        guard let position, position.isFinite, position > 0,
              let duration, duration.isFinite, duration > position
        else { return nil }
        return (position, duration)
    }

    static func minutesRoundedUp(_ remaining: Double?) -> Int? {
        guard let remaining, remaining.isFinite, remaining > 0 else { return nil }
        let minutes = (remaining / 60).rounded(.up)
        guard minutes.isFinite, minutes >= 1 else { return nil }
        return Int(exactly: minutes)
    }
}

/// Local continuations resolved by movie or episode identity. `inProgress`
/// contains at most one playable local resume per identity, newest viewing
/// first. `completed` records identities whose newest local viewing event is an
/// explicit completion, with that event's timestamp.
public struct HomeLocalContinueWatchingResolution: Sendable, Equatable {
    public static let empty = HomeLocalContinueWatchingResolution(
        inProgress: [],
        completed: [:],
        localCopyItemIDs: []
    )

    public let inProgress: [HomeLocalContinueWatching]
    public let completed: [String: Int]
    /// Identities with any saved local copy, even without a valid resume, so a
    /// server-selected card can force server playback instead of silently
    /// letting the online route prefer that saved copy.
    public let localCopyItemIDs: Set<String>

    public init(
        inProgress: [HomeLocalContinueWatching],
        completed: [String: Int],
        localCopyItemIDs: Set<String> = []
    ) {
        self.inProgress = inProgress
        self.completed = completed
        self.localCopyItemIDs = localCopyItemIDs
    }

    public var completedItemIDs: Set<String> {
        Set(completed.keys)
    }

    public var isEmpty: Bool {
        inProgress.isEmpty && completed.isEmpty
    }

    public func inProgress(for itemID: String) -> HomeLocalContinueWatching? {
        inProgress.first { $0.itemID == itemID }
    }

    public func completedAt(for itemID: String) -> Int? {
        completed[itemID]
    }
}

/// Exact playback destination selected for a Continue Watching entry. A
/// server-selected resume card always names the explicit server route so the
/// regular online player cannot silently prefer a saved local copy and resume
/// at a different position. A local-selected card names the exact validated
/// download rendition whose progress it displays.
public enum HomeContinueWatchingPlaybackTarget: Sendable, Equatable {
    case server(itemID: String)
    case local(itemID: String, downloadID: String)
}

/// One Home Continue Watching card, merging server metadata with a selected
/// playable local resume when available. Server metadata stays trusted server
/// data; a local-only card never fabricates a server item.
public struct HomeContinueWatchingEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let serverItem: MediaItem?
    /// Compact exact-ID metadata for a local-only card. Server-selected cards
    /// keep their trusted server item and ignore this field.
    public let libraryItem: LocalItemMetadata?
    public let localResume: HomeLocalContinueWatching?
    public let positionSeconds: Double?
    public let durationSeconds: Double?
    public let updatedAt: Int?
    public let hasLocalCopy: Bool

    public init(
        serverItem: MediaItem,
        localResume: HomeLocalContinueWatching? = nil,
        hasLocalCopy: Bool? = nil
    ) {
        self.serverItem = serverItem
        libraryItem = nil
        self.localResume = localResume
        self.hasLocalCopy = hasLocalCopy ?? (localResume != nil)
        id = serverItem.id
        positionSeconds = localResume?.resume.positionSeconds ?? serverItem.positionSeconds
        durationSeconds = localResume?.resume.durationSeconds ?? serverItem.durationSeconds
        updatedAt = localResume?.resume.updatedAt
    }

    public init(
        localResume: HomeLocalContinueWatching,
        libraryItem: LocalItemMetadata? = nil
    ) {
        serverItem = nil
        self.libraryItem = libraryItem.flatMap {
            $0.id == localResume.itemID ? $0 : nil
        }
        self.localResume = localResume
        hasLocalCopy = true
        id = localResume.itemID
        positionSeconds = localResume.resume.positionSeconds
        durationSeconds = localResume.resume.durationSeconds
        updatedAt = localResume.resume.updatedAt
    }

    public var detailItemID: String? {
        serverItem?.id ?? libraryItem?.id
    }

    public var canOpenDetails: Bool {
        detailItemID == id
    }

    public var displayTitle: String {
        if let serverItem { return serverItem.displayTitle }
        if let libraryItem, libraryItem.hasDisplayTitle {
            return libraryItem.displayTitle
        }
        if let localResume { return localResume.displayTitle }
        return AppLanguage.strings.common.untitled
    }

    public var artworkPath: String? {
        serverItem?.wideArtworkPath ?? libraryItem?.wideArtworkPath
    }

    public var hasEpisodeContext: Bool {
        (serverItem?.episodeNumber ?? libraryItem?.episodeNumber) != nil
    }

    public func contextLabel(locale: Locale) -> String? {
        serverItem?.contextLabel(locale: locale)
            ?? libraryItem?.contextLabel(locale: locale)
    }

    public func detailMetadata(showingRating: Bool, locale: Locale) -> [String] {
        if let serverItem {
            return serverItem.detailMetadata(showingRating: showingRating, locale: locale)
        }
        return libraryItem?.detailMetadata(showingRating: showingRating, locale: locale) ?? []
    }

    public var progressFraction: Double? {
        HomeLocalContinueWatching.progressFraction(
            position: positionSeconds,
            duration: durationSeconds
        )
    }

    public var remainingSeconds: Double? {
        guard let valid = HomeLocalContinueWatching.validPosition(
            position: positionSeconds,
            duration: durationSeconds
        ) else { return nil }
        return valid.duration - valid.position
    }

    public var remainingMinutesRoundedUp: Int? {
        HomeLocalContinueWatching.minutesRoundedUp(remainingSeconds)
    }

    /// True only when this card's progress and play route both refer to the
    /// selected local download rendition.
    public var usesLocalPlayback: Bool {
        localResume != nil
    }

    public var playDownloadID: String? {
        localResume?.downloadID
    }

    public var isLocalOnly: Bool {
        serverItem == nil && localResume != nil
    }

    /// Exact source selected for this card. Local-selected cards always carry
    /// the selected rendition id; server-selected cards always require the
    /// explicit online route, even before local validation resolves and across
    /// refresh or copy removal, so local preference can never replace the
    /// displayed server position. Missing server sources stay ineligible
    /// unless a validated local resume supplies the offline route.
    public var playbackTarget: HomeContinueWatchingPlaybackTarget? {
        if let localResume {
            return .local(itemID: id, downloadID: localResume.downloadID)
        }
        guard let serverItem,
              ItemActionEligibility(item: serverItem).canPlay
        else { return nil }
        return .server(itemID: serverItem.id)
    }

    /// A server-selected resume card must use an explicit online route so the
    /// regular online player cannot silently pick a saved copy and play a
    /// different position. Unknown local membership before resolution is not
    /// trusted; the explicit route is independent of published local state.
    public var requiresServerPlayback: Bool {
        serverItem != nil && localResume == nil
    }

    public var serverItemID: String? {
        serverItem?.id
    }
}

public enum HomeContinueWatching {
    /// Selects at most one local state per identity from saved renditions.
    /// Explicit completion is only inferred from a `completed` resume record,
    /// never from absence, deletion or a cleared resume. Older incomplete
    /// renditions never resurrect an item whose newest local event completed;
    /// when the newest incomplete rendition is unplayable, the newest playable
    /// in-progress rendition is chosen.
    public static func resolveLocal(
        _ events: [HomeLocalContinueWatchingEvent],
        localCopyItemIDs: Set<String> = []
    ) -> HomeLocalContinueWatchingResolution {
        var groups: [String: [HomeLocalContinueWatchingEvent]] = [:]
        for event in events {
            groups[event.itemID, default: []].append(event)
        }
        var inProgress: [HomeLocalContinueWatching] = []
        var completed: [String: Int] = [:]
        var copyIDs = localCopyItemIDs
        for (itemID, group) in groups {
            copyIDs.insert(itemID)
            let sorted = group.sorted(by: localEventPrecedes)
            guard let newest = sorted.first else { continue }
            if newest.resume.completed {
                completed[itemID] = newest.resume.updatedAt
                continue
            }
            guard let chosen = sorted.first(where: {
                !$0.resume.completed && $0.isPlayable
                    && HomeLocalContinueWatching.validPosition(
                        position: $0.resume.positionSeconds,
                        duration: $0.resume.durationSeconds
                    ) != nil
            }) else { continue }
            inProgress.append(
                HomeLocalContinueWatching(
                    itemID: itemID,
                    downloadID: chosen.downloadID,
                    title: chosen.title,
                    resume: chosen.resume
                )
            )
        }
        inProgress.sort {
            if $0.resume.updatedAt != $1.resume.updatedAt {
                return $0.resume.updatedAt > $1.resume.updatedAt
            }
            return $0.itemID < $1.itemID
        }
        return HomeLocalContinueWatchingResolution(
            inProgress: inProgress,
            completed: completed,
            localCopyItemIDs: copyIDs
        )
    }

    /// Merges server Continue Watching records with resolved local state by
    /// item identity. Duplicate server identities and local/server pairs yield
    /// one card. Known timestamps pick the newer viewing event; unknown or tied
    /// ordering prefers a validated local in-progress resume, otherwise falls
    /// back to the server. A demonstrably newer local completion suppresses
    /// stale server progress for this view only with no write.
    public static func resolve(
        server: [HomeServerContinueWatchingEvent],
        local: HomeLocalContinueWatchingResolution,
        libraryItems: [String: LocalItemMetadata] = [:]
    ) -> [HomeContinueWatchingEntry] {
        var entries: [HomeContinueWatchingEntry] = []
        var seen = Set<String>()
        for event in server {
            let item = event.item
            guard seen.insert(item.id).inserted else { continue }
            let state = localState(for: item.id, in: local)
            if let entry = mergedEntry(
                server: event,
                state: state,
                hasLocalCopy: local.localCopyItemIDs.contains(item.id)
                    || state != nil
            ) {
                entries.append(entry)
            }
        }
        for localItem in local.inProgress {
            guard seen.insert(localItem.itemID).inserted else { continue }
            let metadata = libraryItems[localItem.itemID].flatMap {
                $0.id == localItem.itemID ? $0 : nil
            }
            entries.append(
                HomeContinueWatchingEntry(localResume: localItem, libraryItem: metadata)
            )
        }
        return entries
    }

    private enum LocalState {
        case inProgress(HomeLocalContinueWatching)
        case completed(at: Int)

        var updatedAt: Int {
            switch self {
            case let .inProgress(item): item.resume.updatedAt
            case let .completed(at): at
            }
        }
    }

    private static func localEventPrecedes(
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

    private static func localState(
        for itemID: String,
        in local: HomeLocalContinueWatchingResolution
    ) -> LocalState? {
        let inProgress = local.inProgress(for: itemID)
        let completedAt = local.completedAt(for: itemID)
        switch (inProgress, completedAt) {
        case let (item?, completed?):
            return completed > item.resume.updatedAt
                ? .completed(at: completed)
                : .inProgress(item)
        case let (item?, nil):
            return .inProgress(item)
        case let (nil, completed?):
            return .completed(at: completed)
        case (nil, nil):
            return nil
        }
    }

    private static func mergedEntry(
        server event: HomeServerContinueWatchingEvent,
        state: LocalState?,
        hasLocalCopy: Bool
    ) -> HomeContinueWatchingEntry? {
        switch state {
        case nil:
            return event.completed
                ? nil
                : HomeContinueWatchingEntry(
                    serverItem: event.item,
                    hasLocalCopy: hasLocalCopy
                )
        case let .inProgress(localItem):
            let localTime = localItem.resume.updatedAt
            if let serverTime = event.updatedAt {
                if localTime > serverTime {
                    return HomeContinueWatchingEntry(
                        serverItem: event.item,
                        localResume: localItem,
                        hasLocalCopy: true
                    )
                }
                if serverTime > localTime {
                    return event.completed
                        ? nil
                        : HomeContinueWatchingEntry(
                            serverItem: event.item,
                            hasLocalCopy: true
                        )
                }
                return HomeContinueWatchingEntry(
                    serverItem: event.item,
                    localResume: localItem,
                    hasLocalCopy: true
                )
            }
            return HomeContinueWatchingEntry(
                serverItem: event.item,
                localResume: localItem,
                hasLocalCopy: true
            )
        case let .completed(at: localTime):
            if let serverTime = event.updatedAt, localTime > serverTime {
                return nil
            }
            return event.completed
                ? nil
                : HomeContinueWatchingEntry(
                    serverItem: event.item,
                    hasLocalCopy: true
                )
        }
    }
}
