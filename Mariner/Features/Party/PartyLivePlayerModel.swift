import AVFoundation
import Foundation
import MarinerKit
import Observation

/// Owns a live watch-party playback session: attaches to the party's shared
/// HLS session through the shared playback engine, keeps the server timeline
/// authoritative from room SSE events, forwards transport controls and sends
/// chat.
@MainActor
@Observable
final class PartyLivePlayerModel {
    enum Phase: Equatable {
        case loading
        case ready
        case ended
        case failed(String)
    }

    let partyId: String
    let client: MarinerClient

    private(set) var detail: PartyDetail?
    private(set) var actionError: String?

    @ObservationIgnored let engine: PlaybackEngine
    @ObservationIgnored private let playbackPlayer: AVPlaybackPlayer
    @ObservationIgnored private var roomStream: PartyRoomStream?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamID: UUID?
    @ObservationIgnored private var viewerId: String?
    @ObservationIgnored private var attachmentTask: Task<Void, Never>?
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var leftParty = false
    @ObservationIgnored private let systemIntegration = PlayerSystemIntegration()

    init(partyId: String, client: MarinerClient) {
        self.partyId = partyId
        self.client = client
        let player = AVPlaybackPlayer(includesFailureDetails: false)
        let engine = PlaybackEngine(
            player: player,
            service: ClientPlaybackService(client: client),
            recordsProgress: false
        )
        playbackPlayer = player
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

    var position: Double { engine.position }
    var duration: Double { engine.duration }
    var isPlaying: Bool { engine.isPlaying }
    var isBuffering: Bool { engine.isBuffering }
    var authExpired: Bool { engine.authExpired }
    var avPlayer: AVPlayer { playbackPlayer.avPlayer }

    func load(viewerId: String?) async {
        self.viewerId = viewerId
        guard !Task.isCancelled, !leftParty else { return }
        stopStream()
        systemIntegration.stop()
        let generation = generation
        await engine.prepareForLoad(itemId: "")
        guard isCurrent(generation) else { return }
        do {
            let fetched = try await client.party(id: partyId)
            guard isCurrent(generation) else { return }
            detail = fetched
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

    func togglePlayback() async {
        await sendControl(detail?.transport?.playing == true ? .pause : .play)
    }

    func skip(by seconds: Double) async {
        let target = max(0, min(duration > 0 ? duration : position + seconds, position + seconds))
        await sendControl(.seek(position: target))
    }

    func sendChat(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await perform {
            try await client.sendPartyChat(id: partyId, kind: .text, body: trimmed)
        }
    }

    func sendReaction(_ emoji: String) async {
        await perform {
            try await client.sendPartyChat(id: partyId, kind: .reaction, body: emoji)
        }
    }

    func leaveAndTearDown() async {
        tearDown()
        guard !leftParty else { return }
        leftParty = true
        try? await client.leaveParty(id: partyId)
    }

    func tearDown() {
        stopStream()
        _ = engine.tearDown()
        systemIntegration.stop()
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

    private func isCurrent(_ generation: Int) -> Bool {
        self.generation == generation && !Task.isCancelled && !engine.isTornDown
    }

    private func stopStream() {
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
        engine.fail(message: strings.party.actionFailed)
        systemIntegration.stop()
    }

    private func handleRoomRemoved(streamID: UUID) {
        guard self.streamID == streamID else { return }
        stopStream()
        engine.endRoom()
        systemIntegration.stop()
    }

    private func applyResync(_ fresh: PartyDetail, streamID: UUID) {
        guard self.streamID == streamID, !engine.isTornDown else { return }
        detail = fresh
        guard hasSeat(in: fresh) else {
            handleAccessLost(streamID: streamID)
            return
        }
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
            sync(transport)
        case let .live(transport):
            guard let detail else { return }
            let updated = detail.merging(state: "live", transport: transport)
            self.detail = updated
            guard hasSeat(in: updated) else {
                handleAccessLost(streamID: streamID)
                return
            }
            sync(transport)
        case let .chat(message):
            if let detail {
                self.detail = detail.appendingChat(message)
            }
        case .ended:
            stopStream()
            engine.endRoom()
            systemIntegration.stop()
        }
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

    private func sendControl(_ action: PartyControlAction) async {
        await perform {
            try await client.controlParty(id: partyId, action: action)
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        let generation = generation
        guard isCurrent(generation), engine.phase != .ended else { return }
        do {
            try await action()
            guard isCurrent(generation) else { return }
            actionError = nil
        } catch MarinerError.unauthorized {
            guard isCurrent(generation) else { return }
            engine.markAuthExpired()
        } catch {
            guard isCurrent(generation) else { return }
            actionError = error.localizedDescription
        }
    }

    private func configureSystemIntegration() {
        systemIntegration.start(
            player: avPlayer,
            engine: engine,
            onPlay: { [weak self] in await self?.sendControl(.play) },
            onPause: { [weak self] in await self?.sendControl(.pause) },
            onToggle: { [weak self] in await self?.togglePlayback() },
            onSeek: { [weak self] target in await self?.sendControl(.seek(position: target)) }
        )
    }

    private func updateNowPlaying() {
        systemIntegration.updateNowPlaying(
            title: detail?.itemTitle,
            subtitle: strings.party.live,
            position: position,
            duration: duration,
            isPlaying: isPlaying,
            playbackRate: engine.playbackRate
        )
    }
}
