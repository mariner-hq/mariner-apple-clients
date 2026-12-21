import AVFoundation
import Foundation
import MarinerKit
import Observation

/// Owns a live watch-party playback session on macOS: attaches to the party's
/// shared HLS session through the shared playback engine, keeps the server
/// timeline authoritative from room SSE events, forwards transport controls
/// and sends paced chat, reactions and shared burn-in controls.
@MainActor
@Observable
final class MacPartyLivePlayerModel {
    enum Phase: Equatable {
        case loading
        case ready
        case ended
        case failed(String)
    }

    enum SubtitleDiscoveryPhase: Equatable {
        case idle
        case loading
        case loaded
        case failed
    }

    let partyId: String
    let client: MarinerClient

    private(set) var detail: PartyDetail?
    private(set) var actionError: String?
    private(set) var controlPending = false
    private(set) var chatSendFailed = false
    private(set) var chatActivity = PartyChatActivity()
    private(set) var pendingChatCount = 0
    private(set) var burnableSubtitleTracks: [SubtitleTrack] = []
    private(set) var subtitleDiscoveryPhase: SubtitleDiscoveryPhase = .idle
    private(set) var burnTracker = PartyBurnRequestTracker()
    private(set) var burnRequestFailed = false
    private(set) var seekHold: PartySeekHold?

    var isSendingChat: Bool { pendingChatCount > 0 }
    var connectedSeats: [PartySeat] { detail?.connectedSeats ?? [] }
    var watchingCount: Int { detail?.watchingCount ?? 0 }
    var isSynced: Bool { detail?.isSynced ?? false }
    var sharedBurnTrackId: String? { detail?.sharedSubtitleTrackId }
    var effectiveSharedBurnTrackId: String? {
        switch burnTracker.pending {
        case .clear:
            return nil
        case let .select(trackId):
            return trackId
        case nil:
            return sharedBurnTrackId
        }
    }
    var unreadChatCount: Int { chatActivity.unreadCount(in: detail?.recentChat ?? []) }
    var toasts: [PartyChatToast] { chatActivity.toasts }
    var visibleReactions: [PartyReactionBurst] { chatActivity.visibleReactions }
    var sharedTierNames: [String] { detail?.transport?.session?.tierNames ?? [] }

    @ObservationIgnored let engine: PlaybackEngine
    @ObservationIgnored private let playbackPlayer: any PlaybackPlayer
    @ObservationIgnored private let chatOutbox: PartyChatOutbox
    @ObservationIgnored private var roomStream: PartyRoomStream?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamID: UUID?
    @ObservationIgnored private var viewerId: String?
    @ObservationIgnored private var attachmentTask: Task<Void, Never>?
    @ObservationIgnored private var initialAttachTask: Task<Void, Error>?
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var subtitleTask: Task<Void, Never>?
    @ObservationIgnored private var burnTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var seekHoldTask: Task<Void, Never>?
    @ObservationIgnored private var chatTimerTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingControlCount = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var leftParty = false
    @ObservationIgnored private let systemIntegration: MacPlayerSystemIntegration?

    init(
        partyId: String,
        client: MarinerClient,
        player: (any PlaybackPlayer)? = nil,
        serviceOverride: (any PlaybackService)? = nil,
        systemIntegration: MacPlayerSystemIntegration? = MacPlayerSystemIntegration()
    ) {
        self.partyId = partyId
        self.client = client
        let roomId = partyId
        chatOutbox = PartyChatOutbox(send: { kind, body in
            try await client.sendPartyChat(id: roomId, kind: kind, body: body)
        })
        let resolvedPlayer = player ?? AVPlaybackPlayer(includesFailureDetails: false)
        let engine = PlaybackEngine(
            player: resolvedPlayer,
            service: serviceOverride ?? ClientPlaybackService(client: client),
            recordsProgress: false
        )
        playbackPlayer = resolvedPlayer
        self.systemIntegration = systemIntegration
        self.engine = engine
        engine.onPresentationChanged = { [weak self] in
            self?.updateNowPlaying()
        }
    }

    var phase: Phase {
        switch engine.phase {
        case .idle, .loading:
            return .loading
        case .ready:
            return .ready
        case .ended:
            return .ended
        case let .failed(message):
            return .failed(message)
        }
    }

    var position: Double {
        if let hold = seekHold,
           let held = hold.displayPosition(playerPosition: engine.position, now: currentTime()) {
            return held
        }
        return engine.position
    }

    var duration: Double {
        if engine.duration > 0 { return engine.duration }
        return detail?.durationSeconds ?? 0
    }

    var isPlaying: Bool { engine.isPlaying }
    var isBuffering: Bool { engine.isBuffering }
    var authExpired: Bool { engine.authExpired }
    var avPlayer: AVPlayer? { (playbackPlayer as? AVPlaybackPlayer)?.avPlayer }

    func load(viewerId: String?) async {
        self.viewerId = viewerId
        guard !Task.isCancelled, !leftParty, !engine.isTornDown else { return }
        stopStream()
        resetInteractionState()
        actionError = nil
        systemIntegration?.stop()
        let generation = generation
        await engine.prepareForLoad(itemId: "")
        guard isCurrent(generation) else { return }
        do {
            let fetched = try await client.party(id: partyId)
            guard isCurrent(generation) else { return }
            detail = fetched
            var activity = PartyChatActivity(roomId: partyId)
            activity.absorbHistory(fetched.recentChat)
            chatActivity = activity
            guard hasSeat(in: fetched) else {
                engine.fail(message: strings.party.actionFailed)
                return
            }
            guard let transport = fetched.transport,
                  let session = transport.session
            else {
                engine.fail(message: strings.party.endedNote)
                return
            }
            configureSystemIntegration()
            startSubtitleDiscovery(itemId: fetched.itemId)
            // Room snapshots stay authoritative while the playlist warms up.
            startStream()
            let attachTask = Task { [engine] in
                try await engine.attachParty(
                    session: session,
                    transport: transport,
                    duration: fetched.durationSeconds,
                    volume: nil
                )
            }
            initialAttachTask = attachTask
            do {
                try await withTaskCancellationHandler {
                    try await attachTask.value
                } onCancel: {
                    attachTask.cancel()
                }
            } catch {
                if generation == self.generation { initialAttachTask = nil }
                throw error
            }
            if generation == self.generation { initialAttachTask = nil }
            guard isCurrent(generation) else {
                stopCancelledLoad(generation: generation)
                return
            }
        } catch is CancellationError {
            stopCancelledLoad(generation: generation)
        } catch {
            guard isCurrent(generation) else { return }
            // Failed attach is terminal until Retry; later snapshots stay inert.
            stopStream()
            systemIntegration?.stop()
            engine.fail(error)
        }
    }

    private func stopCancelledLoad(generation: Int) {
        // A cancelled load owns no live room unless a replacement or teardown did.
        guard generation == self.generation else { return }
        stopStream()
        systemIntegration?.stop()
    }

    func retry(viewerId: String?) async {
        guard !Task.isCancelled, !leftParty, !engine.isTornDown, !engine.authExpired else { return }
        await load(viewerId: viewerId)
    }

    func phaseDidChange(_ phase: Phase) {
        if case .failed = phase {
            systemIntegration?.stop()
        }
    }

    func togglePlayback() async {
        await sendControl(detail?.transport?.playing == true ? .pause : .play)
    }

    func skip(by seconds: Double) async {
        await seek(to: position + seconds)
    }

    /// Scrubs the shared timeline. The scrubber pins at the target while the
    /// server applies an in-window seek or re-mints the stream, then resumes
    /// live tracking when the transport lands or the hold expires.
    func seek(to seconds: Double) async {
        let target = PartySeekHold.clampedTarget(seconds, duration: duration)
        let hold = PartySeekHold(targetSeconds: target, now: currentTime())
        seekHold = hold
        scheduleSeekHoldExpiry(hold)
        let sent = await sendControl(.seek(position: target))
        if !sent {
            clearSeekHold(hold)
        }
    }

    // MARK: - Chat and reactions

    @discardableResult
    func sendChat(_ text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !leftParty, !engine.isTornDown, !Task.isCancelled else {
            return false
        }
        chatSendFailed = false
        pendingChatCount += 1
        defer { pendingChatCount -= 1 }
        do {
            try await chatOutbox.sendText(text)
            return true
        } catch is CancellationError {
            return false
        } catch PartyChatOutboxError.cancelled {
            return false
        } catch MarinerError.unauthorized {
            guard !Task.isCancelled, !leftParty, !engine.isTornDown else { return false }
            engine.markAuthExpired()
            return false
        } catch {
            guard !Task.isCancelled, !leftParty, !engine.isTornDown else { return false }
            chatSendFailed = true
            return false
        }
    }

    func sendReaction(_ emoji: String) async {
        guard !leftParty, !engine.isTornDown, !Task.isCancelled else { return }
        chatSendFailed = false
        pendingChatCount += 1
        defer { pendingChatCount -= 1 }
        do {
            try await chatOutbox.sendReaction(emoji)
        } catch is CancellationError {
        } catch PartyChatOutboxError.cancelled {
        } catch MarinerError.unauthorized {
            guard !Task.isCancelled, !leftParty, !engine.isTornDown else { return }
            engine.markAuthExpired()
        } catch {
            guard !Task.isCancelled, !leftParty, !engine.isTornDown else { return }
            chatSendFailed = true
        }
    }

    func setChatOpen(_ open: Bool) {
        var next = chatActivity
        next.setOpen(open, messages: detail?.recentChat ?? [])
        chatActivity = next
    }

    func dismissToast(id: Int) {
        var next = chatActivity
        next.dismissToast(id: id)
        chatActivity = next
    }

    // MARK: - Shared subtitles

    func retrySharedSubtitleTracks() {
        loadSharedSubtitleTracks()
    }

    func loadSharedSubtitleTracks() {
        guard !leftParty, !engine.isTornDown,
              let itemId = detail?.itemId, !itemId.isEmpty else { return }
        startSubtitleDiscovery(itemId: itemId)
    }

    func selectSharedBurnTrack(_ trackID: String) async {
        guard let itemId = detail?.itemId,
              PartySharedSubtitles.contains(
                  trackID: trackID,
                  in: burnableSubtitleTracks,
                  itemID: itemId
              ),
              burnTracker.shouldSendSelect(trackID, currentSharedTrackId: sharedBurnTrackId)
        else { return }
        await requestSharedBurn(trackId: trackID)
    }

    func clearSharedBurn() async {
        guard burnTracker.shouldSendClear(currentSharedTrackId: sharedBurnTrackId) else { return }
        await requestSharedBurn(trackId: nil)
    }

    private func startSubtitleDiscovery(itemId: String) {
        guard !leftParty, !engine.isTornDown else { return }
        subtitleTask?.cancel()
        subtitleDiscoveryPhase = .loading
        let generation = generation
        subtitleTask = Task { [weak self] in
            guard let self else { return }
            do {
                let tracks = try await self.client.subtitles(itemId: itemId)
                guard !Task.isCancelled,
                      self.generation == generation,
                      self.detail?.itemId == itemId,
                      !self.leftParty
                else { return }
                self.burnableSubtitleTracks = PartySharedSubtitles.burnableTracks(
                    from: tracks,
                    itemID: itemId
                )
                self.subtitleDiscoveryPhase = .loaded
            } catch is CancellationError {
            } catch MarinerError.unauthorized {
                guard !Task.isCancelled,
                      self.generation == generation,
                      !self.leftParty,
                      !self.engine.isTornDown
                else { return }
                self.subtitleDiscoveryPhase = .failed
                self.engine.markAuthExpired()
            } catch {
                guard !Task.isCancelled,
                      self.generation == generation,
                      self.detail?.itemId == itemId,
                      !self.leftParty
                else { return }
                self.subtitleDiscoveryPhase = .failed
            }
        }
    }

    private func requestSharedBurn(trackId: String?) async {
        let target = trackId?.trimmedNonEmpty
        var next = burnTracker
        next.begin(select: target)
        guard let pending = next.pending else { return }
        burnTracker = next
        burnRequestFailed = false
        scheduleBurnTimeout(for: pending)
        let sent = await sendControl(.setSubtitle(trackId: target))
        guard !sent else { return }
        var current = burnTracker
        if current.pending == pending {
            current.fail()
            burnTracker = current
            burnTimeoutTask?.cancel()
            burnTimeoutTask = nil
            if !leftParty && !engine.isTornDown {
                burnRequestFailed = true
            }
        }
    }

    private func scheduleBurnTimeout(for pending: PartyBurnRequestTracker.Pending) {
        burnTimeoutTask?.cancel()
        burnTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.burnTracker.pending == pending else { return }
            var next = self.burnTracker
            next.expire(pending)
            self.burnTracker = next
            self.burnTimeoutTask = nil
        }
    }

    private func observeSharedBurn(_ sharedTrackId: String?) {
        var next = burnTracker
        guard next.observe(sharedTrackId: sharedTrackId) else { return }
        burnTracker = next
        burnTimeoutTask?.cancel()
        burnTimeoutTask = nil
        burnRequestFailed = false
    }

    // MARK: - Teardown

    /// Locally tears down synchronously, then starts at most one best-effort
    /// leave request on the originating client. UI dismissal must call this
    /// before closing and must not wait for the returned network task.
    @discardableResult
    func beginLeaveAndTearDown() -> Task<Void, Never>? {
        guard !leftParty, !engine.isTornDown else { return nil }
        leftParty = true
        tearDown()
        let client = self.client
        let partyId = self.partyId
        return Task {
            do {
                try await client.leaveParty(id: partyId)
            } catch is CancellationError {
            } catch {
                // Leaving is best effort after teardown; the SSE close already
                // releases the seat when the server endpoint is unreachable.
            }
        }
    }

    func leaveAndTearDown() async {
        guard let leave = beginLeaveAndTearDown() else { return }
        await leave.value
    }

    func tearDown() {
        stopStream()
        _ = engine.tearDown()
        systemIntegration?.stop()
    }

    private func isCurrent(_ generation: Int) -> Bool {
        self.generation == generation && !Task.isCancelled && !engine.isTornDown && !leftParty
    }

    private func currentTime() -> TimeInterval {
        Date().timeIntervalSinceReferenceDate
    }

    private func resetInteractionState() {
        chatActivity = PartyChatActivity(roomId: partyId)
        burnableSubtitleTracks = []
        subtitleDiscoveryPhase = .idle
        burnTracker = PartyBurnRequestTracker()
        burnRequestFailed = false
        seekHold = nil
        chatSendFailed = false
    }

    private func stopStream() {
        generation += 1
        streamID = nil
        attachmentTask?.cancel()
        attachmentTask = nil
        initialAttachTask?.cancel()
        initialAttachTask = nil
        seekTask?.cancel()
        seekTask = nil
        streamTask?.cancel()
        streamTask = nil
        roomStream?.stop()
        roomStream = nil
        subtitleTask?.cancel()
        subtitleTask = nil
        burnTimeoutTask?.cancel()
        burnTimeoutTask = nil
        seekHoldTask?.cancel()
        seekHoldTask = nil
        seekHold = nil
        for task in chatTimerTasks.values { task.cancel() }
        chatTimerTasks.removeAll()
        chatOutbox.cancelAll()
    }

    // MARK: - Room events and transport sync

    private func startStream() {
        let id = UUID()
        streamID = id
        let stream = PartyRoomStream(
            partyId: partyId,
            source: ClientPartyEventSource(client: client),
            viewerId: viewerId,
            onEvent: { [weak self] event in
                self?.apply(event, streamID: id)
            },
            onResync: { [weak self] fresh in
                self?.applyResync(fresh, streamID: id)
            },
            onUnauthorized: { [weak self] in
                self?.handleUnauthorized(streamID: id)
            },
            onAccessLost: { [weak self] in
                self?.handleAccessLost(streamID: id)
            },
            onRoomRemoved: { [weak self] in
                self?.handleRoomRemoved(streamID: id)
            }
        )
        roomStream = stream
        streamTask = Task {
            await stream.run()
        }
    }

    private func handleUnauthorized(streamID: UUID) {
        guard self.streamID == streamID else { return }
        engine.markAuthExpired()
        tearDown()
    }

    private func hasSeat(in detail: PartyDetail) -> Bool {
        guard let viewerId, !viewerId.isEmpty else { return true }
        return detail.seat(for: viewerId) != nil
    }

    private func handleAccessLost(streamID: UUID) {
        guard self.streamID == streamID else { return }
        stopStream()
        engine.endRoom()
        engine.fail(message: strings.party.notAMember)
        systemIntegration?.stop()
    }

    private func handleRoomRemoved(streamID: UUID) {
        guard self.streamID == streamID else { return }
        stopStream()
        engine.endRoom()
        systemIntegration?.stop()
    }

    private func applyResync(_ fresh: PartyDetail, streamID: UUID) {
        guard self.streamID == streamID, !engine.isTornDown else { return }
        detail = fresh
        var activity = chatActivity
        activity.absorbBackfill(fresh.recentChat, isOpen: activity.isOpen)
        chatActivity = activity
        guard hasSeat(in: fresh) else {
            handleAccessLost(streamID: streamID)
            return
        }
        if let session = fresh.transport?.session {
            observeSharedBurn(session.subtitleTrackId)
        }
        reconcileSeekHold(with: fresh.transport)
        if let transport = fresh.transport {
            sync(transport)
        }
    }

    private func apply(_ event: PartyRoomEvent, streamID: UUID) {
        guard self.streamID == streamID, !engine.isTornDown else { return }
        switch event {
        case let .updated(state, seats, transport):
            guard let detail else { return }
            let updated = detail.merging(
                state: state,
                seats: seats,
                transport: transport,
                keepTransport: transport != nil
            )
            self.detail = updated
            guard hasSeat(in: updated) else {
                handleAccessLost(streamID: streamID)
                return
            }
            if let session = updated.transport?.session {
                observeSharedBurn(session.subtitleTrackId)
            }
            reconcileSeekHold(with: updated.transport)
            if let transport {
                sync(transport)
            }
        case let .transport(transport):
            guard let detail else { return }
            let updated = detail.merging(transport: transport)
            self.detail = updated
            guard hasSeat(in: updated) else {
                handleAccessLost(streamID: streamID)
                return
            }
            if let session = updated.transport?.session {
                observeSharedBurn(session.subtitleTrackId)
            }
            reconcileSeekHold(with: transport)
            sync(transport)
        case let .live(transport):
            guard let detail else { return }
            let updated = detail.merging(state: "live", transport: transport)
            self.detail = updated
            guard hasSeat(in: updated) else {
                handleAccessLost(streamID: streamID)
                return
            }
            if let session = updated.transport?.session {
                observeSharedBurn(session.subtitleTrackId)
            }
            reconcileSeekHold(with: transport)
            sync(transport)
        case let .chat(message):
            guard let detail else { return }
            self.detail = detail.appendingChat(message)
            let change = receiveChat(message)
            handleChatActivity(change)
        case let .ended(reason):
            stopStream()
            engine.endRoom()
            if reason == "stream_failed" {
                engine.fail(message: strings.party.streamFailed)
            }
            systemIntegration?.stop()
        }
    }

    private func receiveChat(_ message: PartyChatMessage) -> PartyChatActivityChange {
        var next = chatActivity
        let change = next.receive(message, now: currentTime())
        chatActivity = next
        return change
    }

    private func handleChatActivity(_ change: PartyChatActivityChange) {
        guard change.isNew else { return }
        if change.toast != nil {
            scheduleChatPrune(after: PartyChatPolicy.toastDurationSeconds)
        }
        if change.reaction != nil {
            scheduleChatPrune(after: PartyChatPolicy.reactionVisibleSeconds)
        }
    }

    private func scheduleChatPrune(after delay: TimeInterval) {
        let id = UUID()
        let task = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            var next = self.chatActivity
            if next.prune(now: self.currentTime()) {
                self.chatActivity = next
            }
            self.chatTimerTasks.removeValue(forKey: id)
        }
        chatTimerTasks[id] = task
    }

    private func sync(_ transport: PartyTransport) {
        seekTask?.cancel()
        let directive = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: engine.currentSessionId,
            timebase: engine.timebase,
            playerSeconds: engine.hasPlayerItem ? engine.playerSeconds : nil,
            isReady: engine.phase == .ready,
            hasItem: engine.hasPlayerItem,
            isPlaying: engine.isPlaying
        )
        switch directive {
        case .ignore:
            return
        case let .attach(session, transport):
            let duration = engine.duration
            attachmentTask?.cancel()
            attachmentTask = Task { [weak self] in
                guard let self, !Task.isCancelled,
                      self.detail?.transport?.session?.sessionId == session.sessionId else { return }
                do {
                    try await self.engine.attachParty(
                        session: session,
                        transport: transport,
                        duration: duration,
                        volume: nil
                    )
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    guard !self.engine.isTornDown else { return }
                    self.stopStream()
                    self.systemIntegration?.stop()
                    self.engine.fail(error)
                }
            }
        case let .update(update):
            engine.setAuthoritativePosition(
                update.positionSeconds,
                playing: update.playing
            )
            if let target = update.seekPlayerSeconds {
                seekTask = Task { [weak self] in
                    await self?.engine.seekPlayer(toPlayerSeconds: target)
                }
            }
            if let play = update.localPlaybackChange {
                engine.setLocalPlayback(play)
            }
        }
    }

    private func scheduleSeekHoldExpiry(_ hold: PartySeekHold) {
        seekHoldTask?.cancel()
        seekHoldTask = Task { [weak self] in
            guard let self else { return }
            let delay = max(0, hold.deadline - self.currentTime())
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled, self.seekHold == hold else { return }
            self.seekHold = nil
            self.seekHoldTask = nil
        }
    }

    private func clearSeekHold(_ hold: PartySeekHold) {
        guard seekHold == hold else { return }
        seekHold = nil
        seekHoldTask?.cancel()
        seekHoldTask = nil
    }

    private func reconcileSeekHold(with transport: PartyTransport?) {
        guard let hold = seekHold else { return }
        let expired = hold.isExpired(now: currentTime())
        let landed = transport.map { hold.hasLanded(authoritativeSeconds: $0.positionSeconds) } ?? false
        if expired || landed {
            clearSeekHold(hold)
        }
    }

    @discardableResult
    private func sendControl(_ action: PartyControlAction) async -> Bool {
        let generation = generation
        guard isCurrent(generation), engine.phase != .ended else { return false }
        pendingControlCount += 1
        controlPending = true
        defer {
            pendingControlCount -= 1
            controlPending = pendingControlCount > 0
        }
        do {
            try await client.controlParty(id: partyId, action: action)
            guard isCurrent(generation) else { return false }
            actionError = nil
            return true
        } catch MarinerError.unauthorized {
            guard isCurrent(generation) else { return false }
            engine.markAuthExpired()
            return false
        } catch {
            guard isCurrent(generation) else { return false }
            actionError = error.localizedDescription
            return false
        }
    }

    private func configureSystemIntegration() {
        systemIntegration?.start(
            onPlay: { [weak self] in _ = await self?.sendControl(.play) },
            onPause: { [weak self] in _ = await self?.sendControl(.pause) },
            onToggle: { [weak self] in await self?.togglePlayback() },
            onSeek: { [weak self] target in await self?.seek(to: target) }
        )
    }

    private func updateNowPlaying() {
        systemIntegration?.updateNowPlaying(
            title: detail?.itemTitle,
            subtitle: strings.party.live,
            position: position,
            duration: duration,
            isPlaying: isPlaying,
            playbackRate: engine.playbackRate
        )
    }
}
