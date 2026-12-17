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
    @ObservationIgnored private var leftParty = false
    @ObservationIgnored private let systemIntegration = PlayerSystemIntegration()

    init(partyId: String, client: MarinerClient) {
        self.partyId = partyId
        self.client = client
        let player = AVPlaybackPlayer()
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

    func load() async {
        await engine.prepareForLoad(itemId: "")
        do {
            let fetched = try await client.party(id: partyId)
            guard !Task.isCancelled, !engine.isTornDown else { return }
            detail = fetched
            configureSystemIntegration()
            guard let transport = fetched.transport,
                  let session = transport.session
            else {
                engine.fail(message: strings.party.endedNote)
                return
            }
            try await attach(session: session, transport: transport, duration: fetched.durationSeconds)
            startStream()
        } catch is CancellationError {
            // The view went away mid-load; teardown owns cleanup.
        } catch {
            guard !engine.isTornDown, !Task.isCancelled else { return }
            engine.fail(error)
        }
    }

    func togglePlayback() async {
        let target = !isPlaying
        engine.setLocalPlayback(target)
        await sendControl(target ? .play : .pause)
    }

    func skip(by seconds: Double) async {
        let target = max(0, min(duration > 0 ? duration : position + seconds, position + seconds))
        engine.setAuthoritativePosition(target)
        await sendControl(.seek(position: target))
    }

    func sendChat(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try await client.sendPartyChat(id: partyId, kind: .text, body: trimmed)
            actionError = nil
        } catch MarinerError.unauthorized {
            engine.markAuthExpired()
        } catch {
            actionError = error.localizedDescription
        }
    }

    func sendReaction(_ emoji: String) async {
        do {
            try await client.sendPartyChat(id: partyId, kind: .reaction, body: emoji)
            actionError = nil
        } catch MarinerError.unauthorized {
            engine.markAuthExpired()
        } catch {
            actionError = error.localizedDescription
        }
    }

    func leaveAndTearDown() async {
        stopStream()
        _ = engine.tearDown()
        systemIntegration.stop()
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

    private func stopStream() {
        streamTask?.cancel()
        streamTask = nil
        roomStream?.stop()
        roomStream = nil
    }

    // MARK: - Room events and transport sync

    private func startStream() {
        stopStream()
        let stream = PartyRoomStream(
            partyId: partyId,
            source: ClientPartyEventSource(client: client),
            onEvent: { [weak self] event in
                self?.apply(event)
            },
            onResync: { [weak self] fresh in
                self?.applyResync(fresh)
            },
            onUnauthorized: { [weak self] in
                self?.engine.markAuthExpired()
            }
        )
        roomStream = stream
        streamTask = Task {
            await stream.run()
        }
    }

    private func applyResync(_ fresh: PartyDetail) {
        detail = fresh
        if let transport = fresh.transport {
            sync(transport)
        }
    }

    private func apply(_ event: PartyRoomEvent) {
        switch event {
        case let .updated(state, seats, transport):
            if let detail {
                self.detail = detail.merging(
                    state: state,
                    seats: seats,
                    transport: transport,
                    keepTransport: transport != nil
                )
            }
            if let transport {
                sync(transport)
            }
        case let .transport(transport):
            if let detail {
                self.detail = detail.merging(transport: transport)
            }
            sync(transport)
        case let .live(transport):
            if let detail {
                self.detail = detail.merging(state: "live", transport: transport)
            }
            sync(transport)
        case let .chat(message):
            if let detail {
                self.detail = detail.appendingChat(message)
            }
        case .ended:
            engine.endRoom()
            roomStream?.stop()
            streamTask?.cancel()
        }
    }

    private func sync(_ transport: PartyTransport) {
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
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.attach(
                        session: session,
                        transport: transport,
                        duration: duration
                    )
                } catch {
                    MarinerLog.playback.error("Party stream re-attach failed")
                }
            }
        case let .update(update):
            engine.setAuthoritativePosition(
                update.positionSeconds,
                playing: update.playing
            )
            if let target = update.seekPlayerSeconds {
                Task { [weak self] in
                    await self?.engine.seekPlayer(toPlayerSeconds: target)
                }
            }
            if let play = update.localPlaybackChange {
                engine.setLocalPlayback(play)
            }
        }
    }

    private func sendControl(_ action: PartyControlAction) async {
        do {
            try await client.controlParty(id: partyId, action: action)
            actionError = nil
        } catch MarinerError.unauthorized {
            engine.markAuthExpired()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func configureSystemIntegration() {
        systemIntegration.start(
            player: avPlayer,
            onPlay: { [weak self] in
                Task { @MainActor [weak self] in await self?.sendControl(.play) }
            },
            onPause: { [weak self] in
                Task { @MainActor [weak self] in await self?.sendControl(.pause) }
            },
            onSeek: { [weak self] target in
                Task { @MainActor [weak self] in await self?.sendControl(.seek(position: target)) }
            }
        )
    }

    private func updateNowPlaying() {
        systemIntegration.updateNowPlaying(
            title: detail?.itemTitle,
            subtitle: strings.party.live,
            position: position,
            duration: duration,
            isPlaying: isPlaying
        )
    }
}
