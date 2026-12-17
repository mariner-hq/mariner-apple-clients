import AVFoundation
import Foundation
import MarinerKit
import Observation

/// Owns a live watch-party playback session: attaches to the party's shared
/// HLS session, keeps the server timeline authoritative from room SSE events,
/// forwards transport controls and sends chat.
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

    private(set) var phase: Phase = .loading
    private(set) var detail: PartyDetail?
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = true
    private(set) var authExpired = false
    private(set) var actionError: String?

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var currentSessionId: String?
    @ObservationIgnored private var windowStart: Double = 0
    @ObservationIgnored private var pendingSeek: Double = 0
    @ObservationIgnored private var shouldPlay = true
    @ObservationIgnored private var tornDown = false
    @ObservationIgnored private var leftParty = false
    @ObservationIgnored private let systemIntegration = PlayerSystemIntegration()

    private static let headerFieldsKey = "AVURLAssetHTTPHeaderFieldsKey"

    var avPlayer: AVPlayer { player }

    init(partyId: String, client: MarinerClient) {
        self.partyId = partyId
        self.client = client
    }

    func load() async {
        tornDown = false
        phase = .loading
        do {
            let fetched = try await client.party(id: partyId)
            guard !Task.isCancelled, !tornDown else { return }
            detail = fetched
            duration = fetched.durationSeconds
            configureSystemIntegration()
            guard let transport = fetched.transport,
                  let session = transport.session
            else {
                phase = .failed(strings.party.endedNote)
                return
            }
            position = transport.positionSeconds
            shouldPlay = transport.playing
            try await attach(session: session, transport: transport)
            startStream()
        } catch MarinerError.unauthorized {
            authExpired = true
            phase = .failed(strings.errors.unauthorized)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func togglePlayback() async {
        let target = !isPlaying
        applyLocalPlay(target)
        await sendControl(target ? .play : .pause)
    }

    func skip(by seconds: Double) async {
        let target = max(0, min(duration > 0 ? duration : position + seconds, position + seconds))
        position = target
        await sendControl(.seek(position: target))
    }

    func sendChat(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try await client.sendPartyChat(id: partyId, kind: .text, body: trimmed)
            actionError = nil
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            actionError = error.localizedDescription
        }
    }

    func sendReaction(_ emoji: String) async {
        do {
            try await client.sendPartyChat(id: partyId, kind: .reaction, body: emoji)
            actionError = nil
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            actionError = error.localizedDescription
        }
    }

    func leaveAndTearDown() async {
        streamTask?.cancel()
        streamTask = nil
        cleanup()
        guard !leftParty else { return }
        leftParty = true
        try? await client.leaveParty(id: partyId)
    }

    func tearDown() {
        streamTask?.cancel()
        streamTask = nil
        cleanup()
    }

    // MARK: - Session attachment

    private func attach(session: PartySessionInfo, transport: PartyTransport) async throws {
        currentSessionId = session.sessionId
        windowStart = session.sessionStartSeconds
        position = transport.positionSeconds
        pendingSeek = max(0, transport.positionSeconds - windowStart)
        shouldPlay = transport.playing

        let path = "/api/v1/hls/\(session.sessionId)/master.m3u8"
        try await PlayerStreamWaiter.waitForPlaylist(path: path, client: client)
        guard !tornDown, !Task.isCancelled else { return }
        guard let url = client.resolvedURL(forPath: path) else {
            throw MarinerError.invalidServerAddress
        }
        install(url: url)
    }

    private func install(url: URL) {
        statusObservation?.invalidate()
        timeControlObservation?.invalidate()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        let headers = client.mediaRequestHeaders()
        let options: [String: Any] = headers.isEmpty ? [:] : [Self.headerFieldsKey: headers]
        let asset = AVURLAsset(url: url, options: options)
        let playerItem = AVPlayerItem(asset: asset)
        isBuffering = true
        phase = .loading
        statusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.itemStatusChanged(status, message: message)
            }
        }
        player.replaceCurrentItem(with: playerItem)
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor [weak self] in
                self?.timeControlChanged(status)
            }
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                guard let self, !self.tornDown, seconds.isFinite else { return }
                let timebase = PlaybackTimebase(windowStart: self.windowStart, contentDuration: self.duration)
                self.position = timebase.contentTime(fromPlayerSeconds: seconds)
                if self.isBuffering { self.isBuffering = false }
                self.updateNowPlaying()
            }
        }
    }

    private func itemStatusChanged(_ status: AVPlayerItem.Status, message: String?) {
        guard !tornDown else { return }
        switch status {
        case .readyToPlay:
            phase = .ready
            let target = pendingSeek
            pendingSeek = 0
            if target > 0.25 {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.player.seek(
                        to: CMTime(seconds: target, preferredTimescale: 600),
                        toleranceBefore: .zero,
                        toleranceAfter: .zero
                    )
                    if self.shouldPlay { self.player.play() }
                    self.isBuffering = false
                }
            } else if shouldPlay {
                player.play()
                isBuffering = false
            }
        case .failed:
            phase = .failed(message ?? strings.player.playbackFailed)
            isBuffering = false
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        guard !tornDown else { return }
        switch status {
        case .playing:
            isPlaying = true
            isBuffering = false
            updateNowPlaying()
        case .waitingToPlayAtSpecifiedRate:
            isBuffering = true
        case .paused:
            isPlaying = false
            isBuffering = false
            updateNowPlaying()
        @unknown default:
            break
        }
    }

    // MARK: - Room events and transport sync

    private func startStream() {
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            var backoff: UInt64 = 1
            while !Task.isCancelled {
                guard let self, !self.tornDown, self.phase != .ended else { return }
                do {
                    for try await event in self.client.partyEventStream(id: self.partyId) {
                        guard !Task.isCancelled, !self.tornDown else { return }
                        backoff = 1
                        self.apply(event)
                        if self.phase == .ended { return }
                    }
                } catch MarinerError.unauthorized {
                    self.authExpired = true
                    return
                } catch {
                    if Task.isCancelled || self.tornDown { return }
                    MarinerLog.party.info("Party player stream dropped; reconnecting")
                }
                guard !Task.isCancelled, !self.tornDown, self.phase != .ended else { return }
                do {
                    try await Task.sleep(for: .seconds(backoff))
                } catch {
                    return
                }
                backoff = min(backoff * 2, 10)
                if let fresh = try? await self.client.party(id: self.partyId),
                   !Task.isCancelled,
                   !self.tornDown {
                    self.detail = fresh
                    if let transport = fresh.transport {
                        self.sync(transport)
                    } else if fresh.state == "live" {
                        // A live room without a transport snapshot cannot be
                        // steered; wait for the next event or resync.
                        continue
                    }
                }
            }
        }
    }

    private func apply(_ event: PartyRoomEvent) {
        switch event {
        case let .updated(state, seats, transport):
            if let detail {
                self.detail = detail.merging(state: state, seats: seats, transport: transport, keepTransport: transport != nil)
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
            phase = .ended
            streamTask?.cancel()
        }
    }

    private func sync(_ transport: PartyTransport) {
        guard let session = transport.session else { return }
        if session.sessionId != currentSessionId {
            Task { [weak self] in
                do {
                    try await self?.attach(session: session, transport: transport)
                } catch {
                    MarinerLog.playback.error("Party stream re-attach failed")
                }
            }
            return
        }
        position = transport.positionSeconds
        shouldPlay = transport.playing
        guard phase == .ready, player.currentItem != nil else { return }
        let timebase = PlaybackTimebase(windowStart: windowStart, contentDuration: duration)
        if timebase.needsResync(
            playerSeconds: player.currentTime().seconds,
            authoritativeSeconds: transport.positionSeconds
        ) {
            let target = timebase.playerTime(forContentSeconds: transport.positionSeconds)
            Task { [weak self] in
                await self?.player.seek(
                    to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                )
            }
        }
        if transport.playing != isPlaying {
            applyLocalPlay(transport.playing)
        }
    }

    private func applyLocalPlay(_ play: Bool) {
        if play {
            player.play()
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
    }

    private func sendControl(_ action: PartyControlAction) async {
        do {
            try await client.controlParty(id: partyId, action: action)
            actionError = nil
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func configureSystemIntegration() {
        systemIntegration.start(
            player: player,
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

    private func cleanup() {
        systemIntegration.stop()
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}
