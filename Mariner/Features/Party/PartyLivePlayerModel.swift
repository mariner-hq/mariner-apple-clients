import AVFoundation
import Foundation
import MarinerKit
import Observation

/// Owns a live watch-party playback session: attaches to the party's shared
/// HLS session through the shared playback engine, keeps the server timeline
/// authoritative from room SSE events, forwards transport controls and sends
/// paced chat, reactions and shared burn-in controls.
@MainActor
@Observable
final class PartyLivePlayerModel {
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

    /// Immutable chapter view for one render: sorted markers, active index and
    /// the item generation that produced them.
    struct ChapterState: Equatable {
        let itemID: String
        let generation: Int
        let chapters: [MediaMarker]
        let activeIndex: Int
    }

    let partyId: String
    let client: MarinerClient

    private(set) var detail: PartyDetail?
    private(set) var actionError: String?
    private(set) var controlPending = false
    var chatSendFailed = false
    var chatActivity = PartyChatActivity()
    var pendingChatCount = 0
    var burnableSubtitleTracks: [SubtitleTrack] = []
    var subtitleDiscoveryPhase: SubtitleDiscoveryPhase = .idle
    var burnTracker = PartyBurnRequestTracker()
    var burnRequestFailed = false
    private(set) var seekHold: PartySeekHold?
    var markers: MarkersResponse?
    var trickplay: TrickplayManifest?
    var volumePercent: Double = 70
    private(set) var isMuted = false
    private(set) var hasStartedPlayback = false
    var settings = PlaybackPreferences()
    var primaryAudioLanguage: String?
    @ObservationIgnored let subtitleSession = PlayerSubtitleSession()

    var isSendingChat: Bool { pendingChatCount > 0 }
    var connectedSeats: [PartySeat] { detail?.connectedSeats ?? [] }
    var watchingCount: Int { detail?.watchingCount ?? 0 }
    var isSynced: Bool {
        detail?.isLive == true
            && PartyTransportSyncPlanner.isSynced(
                transport: detail?.transport,
                localState: engine.partyLocalPlaybackState
            )
    }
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

    // Sidecar subtitle state mirrors the solo session controls.
    var subtitleTracks: [SubtitleTrack] { subtitleSession.tracks }
    var textSubtitleTracks: [SubtitleTrack] {
        subtitleSession.tracks.filter { $0.subtitleKind == .text }
    }
    var imageSubtitleTracks: [SubtitleTrack] {
        subtitleSession.tracks.filter { $0.subtitleKind == .image }
    }
    var unsupportedSubtitleTracks: [SubtitleTrack] {
        subtitleSession.tracks.filter { $0.subtitleKind == .unsupported }
    }
    var selectedSubtitleId: String? { subtitleSession.selectedSubtitleId }
    var activeSubtitleText: String? { subtitleSession.activeSubtitleText }
    var subtitleCueLoadState: SubtitleCueLoadState { subtitleSession.cueLoadState }
    var subtitleSyncOffset: Double { subtitleSession.syncOffset }
    var subtitleStyle: SubtitleStyle { subtitleSession.style }
    var showsForcedWhileOff: Bool { subtitleSession.showsForcedTrackWhileOff }
    var hasCaptionsMenu: Bool {
        !textSubtitleTracks.isEmpty || !burnableSubtitleTracks.isEmpty
    }
    var effectiveVolumePercent: Double { isMuted ? 0 : volumePercent }

    var chapters: [MediaMarker] { markers?.chapters ?? [] }
    var chapterState: ChapterState {
        ChapterState(
            itemID: detail?.itemId ?? "",
            generation: generation,
            chapters: chapters,
            activeIndex: markers?.activeChapterIndex(at: position) ?? -1
        )
    }
    var activeSkipMarker: MediaMarker? {
        markers?.activeSkipMarker(at: position)
    }

    @ObservationIgnored let engine: PlaybackEngine
    @ObservationIgnored private let playbackPlayer: AVPlaybackPlayer
    @ObservationIgnored let chatOutbox: PartyChatOutbox
    @ObservationIgnored private var roomStream: PartyRoomStream?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamID: UUID?
    @ObservationIgnored private var viewerId: String?
    @ObservationIgnored private var attachmentTask: Task<Void, Never>?
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored var subtitleTask: Task<Void, Never>?
    @ObservationIgnored var extrasTask: Task<Void, Never>?
    @ObservationIgnored var burnTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var seekHoldTask: Task<Void, Never>?
    @ObservationIgnored var chatTimerTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingControlCount = 0
    @ObservationIgnored var generation = 0
    @ObservationIgnored var leftParty = false
    @ObservationIgnored var extrasPoller = PlayerExtrasPoller()
    @ObservationIgnored var hasSeenRoomSharedBurn = false
    @ObservationIgnored var previousRoomSharedBurnTrackId: String?
    @ObservationIgnored var volumeTouched = false
    @ObservationIgnored private let systemIntegration: PlayerSystemIntegration?

    init(
        partyId: String,
        client: MarinerClient,
        enginePlayer: (any PlaybackPlayer)? = nil,
        serviceOverride: (any PlaybackService)? = nil,
        systemIntegration: PlayerSystemIntegration? = PlayerSystemIntegration()
    ) {
        self.partyId = partyId
        self.client = client
        let roomId = partyId
        chatOutbox = PartyChatOutbox(send: { kind, body in
            try await client.sendPartyChat(id: roomId, kind: kind, body: body)
        })
        let player = AVPlaybackPlayer(includesFailureDetails: false)
        let engine = PlaybackEngine(
            player: enginePlayer ?? player,
            service: serviceOverride ?? ClientPlaybackService(client: client),
            recordsProgress: false
        )
        playbackPlayer = player
        self.systemIntegration = systemIntegration
        self.engine = engine
        subtitleSession.onUnauthorized = { [weak self] in
            self?.engine.markAuthExpired()
        }
        engine.onPresentationChanged = { [weak self] in
            guard let self else { return }
            if !self.isBuffering, self.isPlaying || self.position > 0 {
                self.hasStartedPlayback = true
            }
            self.subtitleSession.updatePosition(self.position)
            self.updateNowPlaying()
        }
        applyVolume()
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
    var avPlayer: AVPlayer { playbackPlayer.avPlayer }

    func load(viewerId: String?) async {
        self.viewerId = viewerId
        guard !Task.isCancelled, !leftParty else { return }
        stopStream()
        resetInteractionState()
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
            configureSystemIntegration()
            guard let transport = fetched.transport,
                  let session = transport.session
            else {
                engine.fail(message: strings.party.endedNote)
                return
            }
            startExtras(itemId: fetched.itemId)
            startSubtitleDiscovery(itemId: fetched.itemId)
            // Room snapshots must stay authoritative while the initial
            // playlist is still warming up.
            startStream()
            try await attach(session: session, transport: transport, duration: fetched.durationSeconds)
        } catch is CancellationError {
            // The view went away mid-load; teardown owns cleanup.
        } catch {
            guard isCurrent(generation) else { return }
            engine.fail(error)
        }
    }

    // MARK: - Transport

    func togglePlayback() async {
        let intent = PartyTransportControlPlanner.toggleIntent(
            transport: detail?.transport,
            localState: engine.partyLocalPlaybackState
        )
        await performControlIntent(intent)
    }

    func play() async {
        let intent = PartyTransportControlPlanner.playIntent(
            transport: detail?.transport,
            localState: engine.partyLocalPlaybackState
        )
        await performControlIntent(intent)
    }

    private func performControlIntent(_ intent: PartyTransportControlIntent) async {
        await PartyTransportControlExecutor.apply(
            intent,
            engine: engine,
            authoritativeSeconds: engine.position,
            send: { [weak self] action in
                guard let self else { return false }
                return await self.sendControl(action)
            }
        )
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

    // MARK: - Local volume and mute

    /// Sets local playback volume in percent units. Volume stays on the device
    /// and never becomes a shared room transport control.
    func setVolumePercent(_ percent: Double) {
        let clamped = min(100, max(0, percent.isFinite ? percent : 0))
        volumeTouched = true
        volumePercent = clamped
        isMuted = false
        applyVolume()
    }

    func adjustVolume(by delta: Double) {
        setVolumePercent(volumePercent + delta)
    }

    func toggleMute() {
        volumeTouched = true
        isMuted.toggle()
        applyVolume()
    }

    func applyVolume() {
        playbackPlayer.setVolume(Float((isMuted ? 0 : volumePercent) / 100))
    }

    // MARK: - Teardown

    /// Stops local playback immediately and returns at most one asynchronous
    /// best-effort leave request for the originating room.
    @discardableResult
    func beginLeaveAndTearDown() -> Task<Void, Never>? {
        tearDown()
        return beginLeaveAfterTearDown()
    }

    /// Starts the single asynchronous best-effort leave request after local
    /// teardown has already stopped playback and released remote ownership.
    @discardableResult
    func beginLeaveAfterTearDown() -> Task<Void, Never>? {
        guard !leftParty else { return nil }
        leftParty = true
        let client = self.client
        let partyId = self.partyId
        return Task {
            try? await client.leaveParty(id: partyId)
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

    // MARK: - Session attachment

    private func attach(
        session: PartySessionInfo,
        transport: PartyTransport,
        duration: Double
    ) async throws {
        try await engine.attachParty(
            session: session,
            transport: transport,
            duration: duration,
            volume: nil
        )
    }

    func isCurrent(_ generation: Int) -> Bool {
        self.generation == generation && !Task.isCancelled && !engine.isTornDown
    }

    func currentTime() -> TimeInterval {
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
        subtitleSession.reset(itemID: nil)
        markers = nil
        trickplay = nil
        settings = PlaybackPreferences()
        primaryAudioLanguage = nil
        volumePercent = Double(settings.defaultVolume)
        isMuted = false
        volumeTouched = false
        hasStartedPlayback = false
        applyVolume()
        hasSeenRoomSharedBurn = false
        previousRoomSharedBurnTrackId = nil
    }

    func stopStream() {
        generation += 1
        streamID = nil
        attachmentTask?.cancel()
        attachmentTask = nil
        seekTask?.cancel()
        seekTask = nil
        streamTask?.cancel()
        streamTask = nil
        roomStream?.stop()
        roomStream = nil
        subtitleTask?.cancel()
        subtitleTask = nil
        extrasTask?.cancel()
        extrasTask = nil
        extrasPoller.cancel()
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

    func sync(_ transport: PartyTransport) {
        seekTask?.cancel()
        let directive = PartyTransportSyncPlanner.directive(
            transport: transport,
            attachedSessionId: engine.currentSessionId,
            timebase: engine.timebase,
            playerSeconds: engine.hasPlayerItem ? engine.playerSeconds : nil,
            isReady: engine.phase == .ready,
            hasItem: engine.hasPlayerItem,
            isPlaying: engine.isPlaying,
            localState: engine.partyLocalPlaybackState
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
                    try await self.attach(
                        session: session,
                        transport: transport,
                        duration: duration
                    )
                } catch {
                    guard !Task.isCancelled else { return }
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
    func sendControl(_ action: PartyControlAction) async -> Bool {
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
            player: avPlayer,
            engine: engine,
            onPlay: { [weak self] in await self?.play() },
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
