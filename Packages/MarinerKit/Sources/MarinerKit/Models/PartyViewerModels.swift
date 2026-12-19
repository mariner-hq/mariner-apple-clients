import Foundation

/// Shared rules for the party lobby and live player: presence/ready gates,
/// seek holds, shared subtitle/burn-in state and chat activity. These mirror
/// the verified server contract and the WebUI party experience.
public enum PartyChatPolicy {
    /// Server chat ring depth (`PARTY_CHAT_RING_CAPACITY`).
    public static let maxHistory = 50
    /// Server longest chat body in Unicode scalar values (`PARTY_CHAT_MAX_LEN`).
    public static let maxTextLength = 500
    public static let reactionEmojis = ["❤️", "🔥", "😂", "👍", "😮", "😢", "😍", "🙏", "🎉", "😅"]
    public static let maxToasts = 4
    public static let toastDurationSeconds: TimeInterval = 5
    public static let maxVisibleReactions = 4
    public static let reactionVisibleSeconds: TimeInterval = 2.8
    /// Client pacing mirrors the server's per-member chat cooldowns.
    public static let textSendGap: TimeInterval = 0.35
    public static let reactionSendGap: TimeInterval = 1.05
    public static let maxSendRetries = 5

    /// Trims a chat body and applies the server's Unicode-scalar length cap.
    /// Empty text and bodies longer than the cap are rejected.
    public static func normalizedText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= maxTextLength else { return nil }
        return trimmed
    }

    /// Clamps a draft to the server cap without splitting a grapheme cluster.
    public static func clampedDraft(_ text: String) -> String {
        guard text.unicodeScalars.count > maxTextLength else { return text }
        var result = ""
        var scalarCount = 0
        for character in text {
            let next = scalarCount + character.unicodeScalars.count
            if next > maxTextLength { break }
            result.append(character)
            scalarCount = next
        }
        return result
    }

    public static func isValidReaction(_ emoji: String) -> Bool {
        reactionEmojis.contains(emoji)
    }
}

public struct PartyChatToast: Identifiable, Equatable, Sendable {
    public let id: Int
    public let userId: String
    public let displayName: String
    public let body: String

    public init(message: PartyChatMessage) {
        id = message.id
        userId = message.userId
        displayName = message.displayName
        body = message.body
    }
}

public struct PartyReactionBurst: Identifiable, Equatable, Sendable {
    public let id: Int
    public let emoji: String

    public init(message: PartyChatMessage) {
        id = message.id
        emoji = message.body
    }
}

public struct PartyChatActivityChange: Equatable, Sendable {
    public let toast: PartyChatToast?
    public let reaction: PartyReactionBurst?
    public let isNew: Bool

    public init(toast: PartyChatToast? = nil, reaction: PartyReactionBurst? = nil, isNew: Bool) {
        self.toast = toast
        self.reaction = reaction
        self.isNew = isNew
    }
}

/// Pure room-chat state: pre-existing history is absorbed silently (no unread,
/// no toasts, no fly-over), new text while the chat is closed raises unread and
/// a preview pill, reactions only fly over, and opening the chat marks text read.
public struct PartyChatActivity: Equatable, Sendable {
    public let roomId: String
    public private(set) var isOpen: Bool
    public private(set) var lastSeenMessageId: Int?
    public private(set) var lastObservedMessageId: Int?
    public private(set) var toasts: [PartyChatToast] = []
    public private(set) var visibleReactions: [PartyReactionBurst] = []

    private var toastDeadlines: [Int: TimeInterval] = [:]
    private var reactionDeadlines: [Int: TimeInterval] = [:]

    public init(roomId: String = "") {
        self.roomId = roomId
        isOpen = false
    }

    public mutating func absorbHistory(_ messages: [PartyChatMessage]) {
        guard let latest = messages.map(\.id).max() else { return }
        lastObservedMessageId = max(lastObservedMessageId ?? latest, latest)
        lastSeenMessageId = max(lastSeenMessageId ?? latest, latest)
    }

    /// Resync backfill replaces the ring without replaying fly-over or toasts;
    /// an open chat marks the backfill read, while a closed chat counts newer
    /// text as unread through the normal derived count.
    public mutating func absorbBackfill(_ messages: [PartyChatMessage], isOpen: Bool) {
        guard let latest = messages.map(\.id).max() else { return }
        lastObservedMessageId = max(lastObservedMessageId ?? latest, latest)
        if isOpen {
            lastSeenMessageId = max(lastSeenMessageId ?? latest, latest)
            clearToasts()
        }
    }

    public mutating func setOpen(_ open: Bool, messages: [PartyChatMessage]) {
        isOpen = open
        if let latest = messages.map(\.id).max() {
            lastObservedMessageId = max(lastObservedMessageId ?? latest, latest)
            if open {
                lastSeenMessageId = max(lastSeenMessageId ?? latest, latest)
            }
        }
        if open {
            clearToasts()
        } else if let latest = messages.map(\.id).max() {
            lastSeenMessageId = max(lastSeenMessageId ?? latest, latest)
        }
    }

    public func unreadCount(in messages: [PartyChatMessage]) -> Int {
        guard !isOpen else { return 0 }
        return messages.reduce(into: 0) { count, message in
            guard message.kind == "text" else { return }
            if let lastSeenMessageId {
                if message.id > lastSeenMessageId { count += 1 }
            } else {
                count += 1
            }
        }
    }

    @discardableResult
    public mutating func receive(
        _ message: PartyChatMessage,
        now: TimeInterval
    ) -> PartyChatActivityChange {
        if let lastObservedMessageId, message.id <= lastObservedMessageId {
            return PartyChatActivityChange(isNew: false)
        }
        lastObservedMessageId = message.id
        if isOpen {
            lastSeenMessageId = max(lastSeenMessageId ?? message.id, message.id)
        }
        if message.kind == "reaction" {
            let burst = PartyReactionBurst(message: message)
            visibleReactions.append(burst)
            if visibleReactions.count > PartyChatPolicy.maxVisibleReactions {
                let overflow = visibleReactions.prefix(visibleReactions.count - PartyChatPolicy.maxVisibleReactions)
                for old in overflow { reactionDeadlines.removeValue(forKey: old.id) }
                visibleReactions.removeFirst(visibleReactions.count - PartyChatPolicy.maxVisibleReactions)
            }
            reactionDeadlines[burst.id] = now + PartyChatPolicy.reactionVisibleSeconds
            return PartyChatActivityChange(reaction: burst, isNew: true)
        }
        guard message.kind == "text", !isOpen else {
            return PartyChatActivityChange(isNew: true)
        }
        let toast = PartyChatToast(message: message)
        toasts.append(toast)
        if toasts.count > PartyChatPolicy.maxToasts {
            let overflowCount = toasts.count - PartyChatPolicy.maxToasts
            let removed = toasts.prefix(overflowCount)
            for old in removed { toastDeadlines.removeValue(forKey: old.id) }
            toasts.removeFirst(overflowCount)
        }
        toastDeadlines[toast.id] = now + PartyChatPolicy.toastDurationSeconds
        return PartyChatActivityChange(toast: toast, isNew: true)
    }

    @discardableResult
    public mutating func prune(now: TimeInterval) -> Bool {
        let expiredToasts = toasts.filter { (toastDeadlines[$0.id] ?? 0) <= now }
        let expiredReactions = visibleReactions.filter { (reactionDeadlines[$0.id] ?? 0) <= now }
        guard !expiredToasts.isEmpty || !expiredReactions.isEmpty else { return false }
        if !expiredToasts.isEmpty {
            let ids = Set(expiredToasts.map(\.id))
            toasts.removeAll { ids.contains($0.id) }
            for id in ids { toastDeadlines.removeValue(forKey: id) }
        }
        if !expiredReactions.isEmpty {
            let ids = Set(expiredReactions.map(\.id))
            visibleReactions.removeAll { ids.contains($0.id) }
            for id in ids { reactionDeadlines.removeValue(forKey: id) }
        }
        return true
    }

    public mutating func dismissToast(id: Int) {
        toasts.removeAll { $0.id == id }
        toastDeadlines.removeValue(forKey: id)
    }

    private mutating func clearToasts() {
        toasts.removeAll()
        toastDeadlines.removeAll()
    }
}

/// Retry classification for the paced chat outbox.
public enum PartyChatRetryPolicy {
    public static func isThrottled(_ error: Error) -> Bool {
        guard let mariner = error as? MarinerError else { return false }
        switch mariner {
        case .rateLimited:
            return true
        case let .server(status, code, _):
            return status == 429 || code == "too_many_requests"
        default:
            return false
        }
    }
}

/// Optimistic seek hold for party scrubbing: a far seek re-mints server-side,
/// so the scrubber stays pinned at the target until the stream lands or the
/// bounded hold expires, then resumes live tracking.
public struct PartySeekHold: Equatable, Sendable {
    public static let defaultHoldSeconds: TimeInterval = 10
    public static let landBandSeconds: Double = 1
    public static let endRunwaySeconds: Double = 1

    public let targetSeconds: Double
    public let deadline: TimeInterval

    public init(
        targetSeconds: Double,
        now: TimeInterval,
        holdSeconds: TimeInterval = PartySeekHold.defaultHoldSeconds
    ) {
        self.targetSeconds = targetSeconds
        self.deadline = now + holdSeconds
    }

    /// Clamps a party seek to the content range and leaves the server's
    /// one-second end runway so a re-mint still has segments to encode.
    public static func clampedTarget(_ seconds: Double, duration: Double) -> Double {
        let nonnegative = seconds.isFinite ? max(0, seconds) : 0
        guard duration.isFinite, duration > 0 else { return nonnegative }
        return min(nonnegative, max(0, duration - endRunwaySeconds))
    }

    public func isExpired(now: TimeInterval) -> Bool {
        now >= deadline
    }

    public func hasLanded(authoritativeSeconds: Double, band: Double = PartySeekHold.landBandSeconds) -> Bool {
        authoritativeSeconds.isFinite && abs(authoritativeSeconds - targetSeconds) <= band
    }

    /// Returns the held target while the local player has not landed within
    /// the band and the hold has not expired; nil means resume live tracking.
    public func displayPosition(
        playerPosition: Double,
        now: TimeInterval,
        band: Double = PartySeekHold.landBandSeconds
    ) -> Double? {
        guard !isExpired(now: now) else { return nil }
        if playerPosition.isFinite, abs(playerPosition - targetSeconds) <= band {
            return nil
        }
        return targetSeconds
    }
}

/// Pure tracking of one in-flight shared subtitle burn-in change. The server
/// confirms selection only through the re-minted session's `subtitle_track_id`;
/// the pending request clears when that snapshot lands or expires.
public struct PartyBurnRequestTracker: Equatable, Sendable {
    public enum Pending: Equatable, Sendable {
        case select(String)
        case clear
    }

    public private(set) var pending: Pending?

    public init(pending: Pending? = nil) {
        self.pending = pending
    }

    public var isPending: Bool { pending != nil }

    public var pendingTrackId: String? {
        if case let .select(trackId) = pending { return trackId }
        return nil
    }

    public var isClearing: Bool { pending == .clear }

    public mutating func begin(select trackId: String?) {
        if let track = trackId?.trimmedNonEmpty {
            pending = .select(track)
        } else {
            pending = .clear
        }
    }

    public mutating func fail() {
        pending = nil
    }

    public mutating func expire(_ expected: Pending) {
        guard pending == expected else { return }
        pending = nil
    }

    /// True when the server snapshot satisfies the pending change.
    @discardableResult
    public mutating func observe(sharedTrackId: String?) -> Bool {
        guard let pending else { return false }
        switch pending {
        case let .select(trackId):
            guard sharedTrackId == trackId else { return false }
        case .clear:
            guard sharedTrackId == nil else { return false }
        }
        self.pending = nil
        return true
    }

    /// Deduplicates a selection against the shared track and any in-flight
    /// request, matching the WebUI's pending-over-room precedence.
    public func shouldSendSelect(_ trackId: String, currentSharedTrackId: String?) -> Bool {
        guard let candidate = trackId.trimmedNonEmpty else { return false }
        switch pending {
        case .clear:
            return true
        case let .select(trackId):
            return trackId != candidate
        case nil:
            return currentSharedTrackId != candidate
        }
    }

    public func shouldSendClear(currentSharedTrackId: String?) -> Bool {
        switch pending {
        case .clear:
            return false
        case .select:
            return true
        case nil:
            return currentSharedTrackId != nil
        }
    }
}

public enum PartySharedSubtitles {
    /// Only tracks the server marked burnable image tracks for this item may be
    /// sent as the room's shared subtitle control.
    public static func burnableTracks(from tracks: [SubtitleTrack], itemID: String) -> [SubtitleTrack] {
        tracks.filter { SubtitleSelection.isVerifiedBurnableImageTrack($0, itemID: itemID) }
    }

    public static func contains(trackID: String, in tracks: [SubtitleTrack], itemID: String) -> Bool {
        guard let id = trackID.trimmedNonEmpty else { return false }
        return tracks.contains {
            $0.id == id && SubtitleSelection.isVerifiedBurnableImageTrack($0, itemID: itemID)
        }
    }
}

public struct PartyReadyGate: Equatable, Sendable {
    public let presentCount: Int
    public let readyCount: Int

    public var everyoneReady: Bool {
        presentCount >= 2 && readyCount == presentCount
    }
}

public enum PartyPresence {
    /// A seat is present when its stream is connected or it is the caller's own
    /// seat (the server learns of the caller's connection after the stream opens).
    public static func isPresent(_ seat: PartySeat, viewerId: String) -> Bool {
        seat.connected || seat.userId == viewerId
    }

    public static func readyGate(seats: [PartySeat], viewerId: String) -> PartyReadyGate {
        let present = seats.filter { isPresent($0, viewerId: viewerId) }
        return PartyReadyGate(
            presentCount: present.count,
            readyCount: present.filter(\.ready).count
        )
    }

    public static func watchingCount(seats: [PartySeat]) -> Int {
        seats.filter(\.connected).count
    }
}

public extension PartyDetail {
    var connectedSeats: [PartySeat] {
        seats.filter(\.connected)
    }

    var watchingCount: Int {
        connectedSeats.count
    }

    var sharedSubtitleTrackId: String? {
        transport?.session?.subtitleTrackId
    }

    var isSynced: Bool {
        isLive && transport?.playing == true
    }
}
