import Foundation
import Testing
@testable import MarinerKit

private func chatMessage(
    id: Int,
    kind: String = "text",
    userId: String = "u2",
    displayName: String = "Sam",
    body: String = "Hi",
    avatarKey: String? = nil
) -> PartyChatMessage {
    PartyChatMessage(
        id: id,
        kind: kind,
        userId: userId,
        displayName: displayName,
        body: body,
        avatarKey: avatarKey
    )
}

private func viewerSeat(
    _ userId: String,
    ready: Bool = false,
    connected: Bool = true,
    avatarKey: String? = nil
) -> PartySeat {
    PartySeat(
        userId: userId,
        displayName: userId,
        ready: ready,
        connected: connected,
        avatarKey: avatarKey
    )
}

private func viewerDetail(
    seats: [PartySeat] = [viewerSeat("u1")],
    state: String = "live",
    transport: PartyTransport? = nil,
    recentChat: [PartyChatMessage] = []
) -> PartyDetail {
    PartyDetail(
        id: "p1",
        itemId: "m1",
        itemTitle: "Arrival",
        posterUrl: "/poster.jpg",
        state: state,
        createdBy: PartyMember(userId: "u1", displayName: "Nour", avatarKey: nil),
        seats: seats,
        durationSeconds: 600,
        recentChat: recentChat,
        transport: transport
    )
}

private func subtitleTrack(
    id: String,
    itemId: String = "m1",
    format: String = "hdmv_pgs_subtitle",
    burnable: Bool = true,
    servable: Bool = false
) -> SubtitleTrack {
    SubtitleTrack(
        id: id,
        mediaItemId: itemId,
        format: format,
        source: "embedded",
        servable: servable,
        burnable: burnable,
        language: "eng",
        title: "English"
    )
}

@Suite("Party viewer models")
struct PartyViewerModelTests {
    @Test("chat text clamps to 500 unicode scalars without splitting emoji clusters")
    func chatTextPolicy() {
        let family = "👨‍👩‍👧‍👦"
        let repeated = String(repeating: family, count: 200)
        let clamped = PartyChatPolicy.clampedDraft(repeated)
        #expect(clamped.unicodeScalars.count <= PartyChatPolicy.maxTextLength)
        #expect(clamped.allSatisfy { $0 == Character(family) || String($0) == family })
        #expect(PartyChatPolicy.clampedDraft("short") == "short")
        #expect(PartyChatPolicy.normalizedText("  hi  ") == "hi")
        #expect(PartyChatPolicy.normalizedText("   ") == nil)
        let overlong = String(repeating: "a", count: PartyChatPolicy.maxTextLength + 1)
        #expect(PartyChatPolicy.normalizedText(overlong) == nil)
        #expect(PartyChatPolicy.clampedDraft(overlong).unicodeScalars.count == 500)
        #expect(PartyChatPolicy.isValidReaction("🔥"))
        #expect(!PartyChatPolicy.isValidReaction("🦀"))
    }

    @Test("history is silent and new text toggles unread and toasts")
    func chatActivityUnreadAndToasts() {
        var activity = PartyChatActivity(roomId: "p1")
        activity.absorbHistory([chatMessage(id: 0, body: "old")])
        #expect(activity.unreadCount(in: [chatMessage(id: 0, body: "old")]) == 0)
        #expect(activity.toasts.isEmpty)

        let first = activity.receive(chatMessage(id: 1, body: "new"), now: 10)
        #expect(first.isNew)
        #expect(first.toast?.id == 1)
        #expect(activity.toasts.map(\.id) == [1])
        let messages = [chatMessage(id: 0, body: "old"), chatMessage(id: 1, body: "new")]
        #expect(activity.unreadCount(in: messages) == 1)

        let duplicate = activity.receive(chatMessage(id: 1, body: "new"), now: 11)
        #expect(!duplicate.isNew)
        #expect(activity.toasts.count == 1)

        activity.setOpen(true, messages: messages)
        #expect(activity.unreadCount(in: messages) == 0)
        #expect(activity.toasts.isEmpty)

        let whileOpen = activity.receive(chatMessage(id: 2, body: "while open"), now: 12)
        #expect(whileOpen.toast == nil)
        #expect(activity.unreadCount(in: messages + [chatMessage(id: 2, body: "while open")]) == 0)

        activity.setOpen(false, messages: messages + [chatMessage(id: 2, body: "while open")])
        let whileClosed = activity.receive(chatMessage(id: 3, body: "closed"), now: 13)
        #expect(whileClosed.toast?.id == 3)
        let all = messages + [chatMessage(id: 2, body: "while open"), chatMessage(id: 3, body: "closed")]
        #expect(activity.unreadCount(in: all) == 1)
    }

    @Test("an empty history accepts message id zero as new")
    func chatActivityStartsAtZero() {
        var activity = PartyChatActivity(roomId: "p1")
        activity.absorbHistory([])
        let change = activity.receive(chatMessage(id: 0, body: "first"), now: 1)
        #expect(change.isNew)
        #expect(change.toast?.id == 0)
        #expect(activity.unreadCount(in: [chatMessage(id: 0, body: "first")]) == 1)
    }

    @Test("toasts cap at four and expire independently at five seconds")
    func chatToastLimitsAndExpiry() {
        var activity = PartyChatActivity(roomId: "p1")
        for id in 1...6 {
            activity.receive(chatMessage(id: id, body: "m\(id)"), now: Double(id))
        }
        #expect(activity.toasts.map(\.id) == [3, 4, 5, 6])
        // Toast 3 arrived at t=3 and expires at t=8.
        let beforeExpiry = activity.prune(now: 7.9)
        let atExpiry = activity.prune(now: 8.0)
        #expect(!beforeExpiry)
        #expect(atExpiry)
        #expect(activity.toasts.map(\.id) == [4, 5, 6])
        let beforeAll = activity.prune(now: 0)
        #expect(!beforeAll)
        activity.dismissToast(id: 5)
        #expect(activity.toasts.map(\.id) == [4, 6])
    }

    @Test("reactions fly over only for new arrivals, cap at four and never toast or count unread")
    func chatReactionsFlyOver() {
        var activity = PartyChatActivity(roomId: "p1")
        activity.absorbHistory([chatMessage(id: 0, kind: "reaction", body: "❤️")])
        #expect(activity.visibleReactions.isEmpty)
        #expect(activity.toasts.isEmpty)

        let burst = activity.receive(chatMessage(id: 1, kind: "reaction", body: "🔥"), now: 100)
        #expect(burst.reaction?.emoji == "🔥")
        #expect(burst.toast == nil)
        #expect(activity.visibleReactions.map(\.emoji) == ["🔥"])
        #expect(activity.unreadCount(in: [chatMessage(id: 1, kind: "reaction", body: "🔥")]) == 0)

        for id in 2...6 {
            activity.receive(chatMessage(id: id, kind: "reaction", body: "😂"), now: 100 + Double(id))
        }
        #expect(activity.visibleReactions.count == PartyChatPolicy.maxVisibleReactions)
        #expect(activity.visibleReactions.map(\.id) == [3, 4, 5, 6])
        // Burst at t=102 expires at 104.8; later bursts expire in arrival order.
        let partialPrune = activity.prune(now: 105.9)
        #expect(partialPrune)
        #expect(activity.visibleReactions.map(\.id) == [4, 5, 6])
        let allPrune = activity.prune(now: 109)
        #expect(allPrune)
        #expect(activity.visibleReactions.isEmpty)
    }

    @Test("backfill is silent for fly-over and toasts while keeping closed-chat arrivals unread")
    func chatBackfill() {
        var activity = PartyChatActivity(roomId: "p1")
        activity.absorbHistory([chatMessage(id: 1, body: "one")])
        activity.absorbBackfill([
            chatMessage(id: 1, body: "one"),
            chatMessage(id: 2, kind: "reaction", body: "🔥"),
            chatMessage(id: 3, body: "missed"),
        ], isOpen: false)
        #expect(activity.toasts.isEmpty)
        #expect(activity.visibleReactions.isEmpty)
        #expect(activity.unreadCount(in: [chatMessage(id: 3, body: "missed")]) == 1)

        activity.setOpen(true, messages: [])
        activity.absorbBackfill([chatMessage(id: 3, body: "missed"), chatMessage(id: 4, body: "read")], isOpen: true)
        #expect(activity.unreadCount(in: [chatMessage(id: 4, body: "read")]) == 0)
    }

    @Test("party seek hold clamps to the end runway and resumes after landing or expiry")
    func seekHold() {
        #expect(PartySeekHold.clampedTarget(-5, duration: 600) == 0)
        #expect(PartySeekHold.clampedTarget(900, duration: 600) == 599)
        #expect(PartySeekHold.clampedTarget(42, duration: 0) == 42)
        #expect(PartySeekHold.clampedTarget(.nan, duration: 600) == 0)
        let hold = PartySeekHold(targetSeconds: 200, now: 100, holdSeconds: 10)
        #expect(hold.displayPosition(playerPosition: 20, now: 105) == 200)
        #expect(hold.displayPosition(playerPosition: 199.5, now: 105) == nil)
        #expect(hold.displayPosition(playerPosition: 20, now: 110) == nil)
        #expect(!hold.hasLanded(authoritativeSeconds: 198))
        #expect(hold.hasLanded(authoritativeSeconds: 199.2))
    }

    @Test("shared burn tracker waits for the matching server session and deduplicates")
    func burnTracker() {
        var tracker = PartyBurnRequestTracker()
        #expect(tracker.shouldSendSelect("t1", currentSharedTrackId: nil))
        #expect(!tracker.shouldSendClear(currentSharedTrackId: nil))
        #expect(tracker.shouldSendClear(currentSharedTrackId: "t1"))
        tracker.begin(select: "t1")
        #expect(tracker.pending == .select("t1"))
        #expect(tracker.shouldSendSelect("t1", currentSharedTrackId: nil) == false)
        let observedOther = tracker.observe(sharedTrackId: "t2")
        #expect(!observedOther)
        let observedMatch = tracker.observe(sharedTrackId: "t1")
        #expect(observedMatch)
        #expect(!tracker.isPending)

        tracker.begin(select: nil)
        #expect(tracker.isClearing)
        #expect(tracker.shouldSendClear(currentSharedTrackId: "t1") == false)
        let observedStillBurned = tracker.observe(sharedTrackId: "t1")
        #expect(!observedStillBurned)
        let observedClear = tracker.observe(sharedTrackId: nil)
        #expect(observedClear)

        tracker.begin(select: "t2")
        tracker.expire(.clear)
        #expect(tracker.pending == .select("t2"))
        tracker.expire(.select("t2"))
        #expect(tracker.pending == nil)
        tracker.begin(select: "t3")
        tracker.fail()
        #expect(tracker.pending == nil)
    }

    @Test("only verified burnable image tracks for the party item are selectable")
    func sharedSubtitleFiltering() {
        let tracks = [
            subtitleTrack(id: "text", format: "srt", burnable: false, servable: true),
            subtitleTrack(id: "sidecar-unknown", burnable: false),
            subtitleTrack(id: "wrong-item", itemId: "m2"),
            subtitleTrack(id: "pgs"),
            subtitleTrack(id: "dvd", format: "dvd_subtitle"),
        ]
        let burnable = PartySharedSubtitles.burnableTracks(from: tracks, itemID: "m1")
        #expect(burnable.map(\.id) == ["pgs", "dvd"])
        #expect(PartySharedSubtitles.contains(trackID: "pgs", in: tracks, itemID: "m1"))
        #expect(!PartySharedSubtitles.contains(trackID: "text", in: tracks, itemID: "m1"))
        #expect(!PartySharedSubtitles.contains(trackID: "wrong-item", in: tracks, itemID: "m1"))
    }

    @Test("ready gate ignores departed seats and watching counts connected seats")
    func presenceRules() {
        let seats = [
            viewerSeat("u1", ready: true, connected: false),
            viewerSeat("u2", ready: true, connected: true),
            viewerSeat("u3", ready: false, connected: false),
        ]
        let gate = PartyPresence.readyGate(seats: seats, viewerId: "u1")
        #expect(gate.presentCount == 2)
        #expect(gate.readyCount == 2)
        #expect(gate.everyoneReady)

        let departedReady = PartyPresence.readyGate(
            seats: [viewerSeat("u1", ready: false, connected: true), viewerSeat("u2", ready: true, connected: false)],
            viewerId: "u1"
        )
        #expect(departedReady.presentCount == 1)
        #expect(departedReady.readyCount == 0)
        #expect(!departedReady.everyoneReady)

        #expect(PartyPresence.watchingCount(seats: seats) == 1)
        let transport = PartyTransport(
            playing: true,
            positionSeconds: 12,
            pausedBy: nil,
            session: PartySessionInfo(
                sessionId: "s1",
                sessionStartSeconds: 0,
                tierNames: ["1080p"],
                subtitleTrackId: "pgs"
            )
        )
        let detail = viewerDetail(seats: seats, transport: transport)
        #expect(detail.connectedSeats.map(\.userId) == ["u2"])
        #expect(detail.watchingCount == 1)
        #expect(detail.sharedSubtitleTrackId == "pgs")
        #expect(detail.isSynced)
        let lobby = viewerDetail(state: "lobby", transport: transport)
        #expect(!lobby.isSynced)
    }

    @Test("room chat history stays bounded to the server ring depth")
    func chatHistoryBound() {
        var detail = viewerDetail()
        for id in 0..<60 {
            detail = detail.appendingChat(chatMessage(id: id, body: "m\(id)"))
        }
        #expect(detail.recentChat.count == PartyChatPolicy.maxHistory)
        #expect(detail.recentChat.first?.id == 10)
        #expect(detail.recentChat.last?.id == 59)
    }

    @Test("set_subtitle control encodes a null track for clearing")
    func controlActionEncoding() throws {
        let select = try JSONEncoder().encode(PartyControlAction.setSubtitle(trackId: "track-1"))
        let selectObject = try #require(JSONSerialization.jsonObject(with: select) as? [String: Any])
        #expect(selectObject["action"] as? String == "set_subtitle")
        #expect(selectObject["track_id"] as? String == "track-1")

        let clear = try JSONEncoder().encode(PartyControlAction.setSubtitle(trackId: nil))
        let clearObject = try #require(JSONSerialization.jsonObject(with: clear) as? [String: Any])
        #expect(clearObject["action"] as? String == "set_subtitle")
        #expect(clearObject.keys.contains("track_id"))
        #expect(clearObject["track_id"] is NSNull)
    }
}

@MainActor
private final class OutboxRecorder: @unchecked Sendable {
    var now: TimeInterval = 100
    var sent: [(PartyChatKind, String)] = []
    var sleeps: [TimeInterval] = []
    var attempts = 0
    var failuresBeforeSuccess = 0
    var failure: Error = MarinerError.rateLimited(retryAfterSeconds: 1)
    var suspended = false

    func perform(_ kind: PartyChatKind, _ body: String) async throws {
        attempts += 1
        if suspended {
            try await Task.sleep(for: .seconds(60))
        }
        if failuresBeforeSuccess > 0 {
            failuresBeforeSuccess -= 1
            throw failure
        }
        sent.append((kind, body))
    }

    func sleep(_ delay: TimeInterval) async throws {
        sleeps.append(delay)
        now += delay
    }
}

@Suite("Party chat outbox", .serialized)
@MainActor
struct PartyChatOutboxTests {
    @Test("text and reactions are paced to the server floors in order")
    func pacingOrder() async throws {
        let recorder = OutboxRecorder()
        let outbox = PartyChatOutbox(
            send: { kind, body in try await recorder.perform(kind, body) },
            sleep: { delay in try await recorder.sleep(delay) },
            now: { recorder.now }
        )
        let first = Task { try await outbox.sendText("  hello  ") }
        await Task.yield()
        let second = Task { try await outbox.sendText("again") }
        await Task.yield()
        let third = Task { try await outbox.sendReaction("🔥") }
        try await first.value
        try await second.value
        try await third.value
        #expect(recorder.sent.map(\.0) == [.text, .text, .reaction])
        #expect(recorder.sent.map(\.1) == ["hello", "again", "🔥"])
        #expect(recorder.sleeps.count == 2)
        #expect(abs(recorder.sleeps[0] - PartyChatPolicy.textSendGap) < 0.001)
        #expect(abs(recorder.sleeps[1] - PartyChatPolicy.reactionSendGap) < 0.001)
        #expect(outbox.pendingCount == 0)
        #expect(!outbox.isSending)
    }

    @Test("a throttled send retries after the gap and succeeds")
    func retriesThrottledSend() async throws {
        let recorder = OutboxRecorder()
        recorder.failuresBeforeSuccess = 1
        let outbox = PartyChatOutbox(
            send: { kind, body in try await recorder.perform(kind, body) },
            sleep: { delay in try await recorder.sleep(delay) },
            now: { recorder.now }
        )
        try await outbox.sendText("hello")
        #expect(recorder.attempts == 2)
        #expect(recorder.sent.map(\.1) == ["hello"])
        #expect(recorder.sleeps.count == 1)
        #expect(abs(recorder.sleeps[0] - PartyChatPolicy.textSendGap) < 0.001)
    }

    @Test("retries are bounded and a permanent throttle surfaces the error")
    func boundedRetries() async {
        let recorder = OutboxRecorder()
        recorder.failuresBeforeSuccess = 100
        let outbox = PartyChatOutbox(
            configuration: PartyChatOutbox.Configuration(maxRetries: 3),
            send: { kind, body in try await recorder.perform(kind, body) },
            sleep: { delay in try await recorder.sleep(delay) },
            now: { recorder.now }
        )
        await #expect(throws: MarinerError.rateLimited(retryAfterSeconds: 1)) {
            try await outbox.sendText("hello")
        }
        #expect(recorder.attempts == 4)
        #expect(recorder.sleeps.count == 3)
        #expect(outbox.pendingCount == 0)
    }

    @Test("a non-throttled failure surfaces immediately and later sends still drain")
    func terminalFailureDoesNotStallQueue() async throws {
        let recorder = OutboxRecorder()
        recorder.failure = MarinerError.server(status: 403, code: "forbidden", message: "denied")
        recorder.failuresBeforeSuccess = 1
        let outbox = PartyChatOutbox(
            send: { kind, body in try await recorder.perform(kind, body) },
            sleep: { delay in try await recorder.sleep(delay) },
            now: { recorder.now }
        )
        await #expect(throws: MarinerError.server(status: 403, code: "forbidden", message: "denied")) {
            try await outbox.sendText("first")
        }
        try await outbox.sendText("second")
        #expect(recorder.sent.map(\.1) == ["second"])
        #expect(recorder.attempts == 2)
    }

    @Test("empty, overlong and invalid reaction bodies fail without a request")
    func validation() async {
        let recorder = OutboxRecorder()
        let outbox = PartyChatOutbox(
            send: { kind, body in try await recorder.perform(kind, body) },
            sleep: { delay in try await recorder.sleep(delay) },
            now: { recorder.now }
        )
        await #expect(throws: PartyChatOutboxError.invalidBody) {
            try await outbox.sendText("   ")
        }
        await #expect(throws: PartyChatOutboxError.invalidBody) {
            try await outbox.sendText(String(repeating: "a", count: 501))
        }
        await #expect(throws: PartyChatOutboxError.invalidBody) {
            try await outbox.sendReaction("🦀")
        }
        #expect(recorder.attempts == 0)
    }

    @Test("a server 429 server error also triggers the paced retry")
    func server429Retry() async throws {
        let recorder = OutboxRecorder()
        recorder.failure = MarinerError.server(status: 429, code: "too_many_requests", message: "slow")
        recorder.failuresBeforeSuccess = 1
        let outbox = PartyChatOutbox(
            send: { kind, body in try await recorder.perform(kind, body) },
            sleep: { delay in try await recorder.sleep(delay) },
            now: { recorder.now }
        )
        try await outbox.sendReaction("🔥")
        #expect(recorder.attempts == 2)
        #expect(recorder.sleeps.count == 1)
        #expect(abs(recorder.sleeps[0] - PartyChatPolicy.reactionSendGap) < 0.001)
    }

    @Test("cancelling the outbox rejects queued and in-flight callers once")
    func cancelAll() async {
        let recorder = OutboxRecorder()
        let sleeper = OutboxRecorder()
        let outbox = PartyChatOutbox(
            send: { kind, body in try await recorder.perform(kind, body) },
            sleep: { delay in try await sleeper.sleep(delay) },
            now: { sleeper.now }
        )
        recorder.suspended = true
        let first = Task { try await outbox.sendText("first") }
        let second = Task { try await outbox.sendText("second") }
        while recorder.attempts == 0 {
            await Task.yield()
        }
        outbox.cancelAll()
        await #expect(throws: PartyChatOutboxError.cancelled) {
            try await first.value
        }
        await #expect(throws: PartyChatOutboxError.cancelled) {
            try await second.value
        }
        #expect(outbox.pendingCount == 0)
        recorder.suspended = false
        try? await outbox.sendText("third")
        #expect(recorder.sent.map(\.1) == ["third"])
    }
}
