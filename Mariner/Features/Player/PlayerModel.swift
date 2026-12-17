import AVFoundation
import Foundation
import MarinerKit
import Observation

/// Owns one playback session: tech probe and plan, AVPlayer item, HLS session
/// lifecycle, resume/save state and transport commands. UI observes it and
/// calls the commands; all AVFoundation work stays on the main actor.
@MainActor
@Observable
final class PlayerModel {
    enum Phase: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var item: MediaItem?
    private(set) var plan: PlaybackPlan?
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var authExpired = false

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private let clientSessionId = UUID().uuidString
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failObserver: NSObjectProtocol?
    @ObservationIgnored private var client: MarinerClient?
    @ObservationIgnored private var itemId = ""
    @ObservationIgnored private var hlsSession: HlsSession?
    @ObservationIgnored private var windowStart: Double = 0
    @ObservationIgnored private var contentDuration: Double = 0
    @ObservationIgnored private var pendingResume: Double = 0
    @ObservationIgnored private var lastSavedPosition: Double = -1
    @ObservationIgnored private var isSaving = false
    @ObservationIgnored private var tornDown = false

    /// AVFoundation's documented-in-practice options key for adding headers to
    /// media requests (HLS playlists/segments and direct streams).
    private static let headerFieldsKey = "AVURLAssetHTTPHeaderFieldsKey"

    var avPlayer: AVPlayer { player }

    var modeLabel: String? {
        switch plan?.mode {
        case .direct: strings.player.directPlay
        case .hls: strings.player.adaptiveStream
        case nil: nil
        }
    }

    // MARK: - Lifecycle

    func load(itemId: String, client: MarinerClient) async {
        cleanup(endSession: true)
        tornDown = false
        self.client = client
        self.itemId = itemId
        phase = .loading
        item = nil
        plan = nil
        position = 0
        duration = 0
        isPlaying = false
        isBuffering = true
        authExpired = false
        lastSavedPosition = -1
        hlsSession = nil
        windowStart = 0
        contentDuration = 0
        pendingResume = 0

        do {
            async let itemTask = client.item(id: itemId)
            async let techTask = client.technicalInfo(itemId: itemId)
            async let stateTask = client.playbackState(itemId: itemId)
            let loadedItem = try await itemTask
            let technical = try await techTask
            let savedState = try await stateTask
            guard !Task.isCancelled, !tornDown else { return }

            self.item = loadedItem
            let plan = PlaybackPlanner.plan(for: technical)
            self.plan = plan
            let knownDuration = technical.summary?.durationSeconds ?? loadedItem.durationSeconds ?? 0
            let resume = PlaybackPlanner.resumePosition(from: savedState, knownDuration: knownDuration)
            duration = max(knownDuration, 0)
            position = resume
            try await startPlayback(
                plan: plan,
                itemId: itemId,
                resume: resume,
                knownDuration: knownDuration,
                client: client
            )
        } catch MarinerError.unauthorized {
            guard !tornDown else { return }
            authExpired = true
            isBuffering = false
            phase = .failed((MarinerError.unauthorized as Error).localizedDescription)
        } catch is CancellationError {
            // The view went away mid-load; teardown owns cleanup.
        } catch {
            guard !tornDown, !Task.isCancelled else { return }
            isBuffering = false
            phase = .failed(error.localizedDescription)
        }
    }

    func retry(client: MarinerClient) async {
        await load(itemId: itemId, client: client)
    }

    /// Stops playback immediately and saves the final position, then releases
    /// any server HLS session. Safe to call from `onDisappear`.
    func tearDown() {
        guard !tornDown else { return }
        tornDown = true
        let finalPosition = position
        let finalDuration = contentDuration
        let id = itemId
        let activeClient = client
        let sessionId = hlsSession?.sessionId
        let sessionClientId = clientSessionId
        cleanup(endSession: false)

        guard let activeClient else { return }
        Task {
            if finalDuration > 0, finalPosition > 0 {
                _ = try? await activeClient.updatePlaybackState(
                    itemId: id,
                    positionSeconds: finalPosition,
                    durationSeconds: finalDuration
                )
            }
            if let sessionId {
                try? await activeClient.endHlsSession(
                    sessionId: sessionId,
                    clientSessionId: sessionClientId
                )
            }
        }
    }

    // MARK: - Transport

    func togglePlayback() {
        guard case .ready = phase else { return }
        if isPlaying {
            player.pause()
            return
        }
        if contentDuration > 0, position >= contentDuration - 0.5 {
            player.seek(to: .zero)
            position = 0
        }
        player.play()
    }

    func skip(by seconds: Double, client: MarinerClient) async {
        await seek(to: position + seconds, client: client)
    }

    func seek(to target: Double, client: MarinerClient) async {
        guard target.isFinite, player.currentItem != nil else { return }
        let clamped = max(0, min(contentDuration > 0 ? contentDuration : target, target))
        position = clamped

        switch plan?.mode {
        case .direct:
            await player.seek(
                to: CMTime(seconds: clamped, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        case .hls:
            if clamped < windowStart - 0.25 {
                await restartHls(at: clamped, client: client)
            } else {
                let mediaTarget = max(0, clamped - windowStart)
                await player.seek(
                    to: CMTime(seconds: mediaTarget, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                )
            }
        case nil:
            break
        }
    }

    // MARK: - Start

    private func startPlayback(
        plan: PlaybackPlan,
        itemId: String,
        resume: Double,
        knownDuration: Double,
        client: MarinerClient
    ) async throws {
        var url: URL
        var window = 0.0
        var total = knownDuration

        switch plan.mode {
        case .direct:
            guard let directURL = client.streamURL(itemId: itemId) else {
                throw MarinerError.invalidServerAddress
            }
            url = directURL
        case .hls:
            let session = try await client.startHlsSession(
                itemId: itemId,
                startSeconds: resume,
                clientSessionId: clientSessionId
            )
            hlsSession = session
            window = session.startSeconds
            if session.durationSeconds > 0 {
                total = session.durationSeconds
            }
            try await waitForPlaylist(path: session.masterPlaylistUrl, client: client)
            guard let playlistURL = client.resolvedURL(forPath: session.masterPlaylistUrl) else {
                throw MarinerError.invalidServerAddress
            }
            url = playlistURL
        }

        guard !tornDown, !Task.isCancelled else { return }
        windowStart = window
        contentDuration = max(total, 0)
        duration = contentDuration
        pendingResume = plan.mode == .direct ? resume : 0
        installPlayerItem(url: url, client: client)
    }

    private func installPlayerItem(url: URL, client: MarinerClient) {
        let headers = client.mediaRequestHeaders()
        let options: [String: Any] = headers.isEmpty ? [:] : [Self.headerFieldsKey: headers]
        let asset = AVURLAsset(url: url, options: options)
        let playerItem = AVPlayerItem(asset: asset)
        observeItem(playerItem)
        player.replaceCurrentItem(with: playerItem)
        observeTimeControl()
        addTimeObserver()
        observeNotifications(for: playerItem)
        isBuffering = true
        phase = .loading
    }

    private func restartHls(at contentPosition: Double, client: MarinerClient) async {
        guard let plan, plan.mode == .hls else { return }
        cleanup(endSession: true)
        isBuffering = true
        phase = .loading
        position = contentPosition

        do {
            let session = try await client.startHlsSession(
                itemId: itemId,
                startSeconds: contentPosition,
                clientSessionId: clientSessionId
            )
            guard !tornDown, !Task.isCancelled else { return }
            hlsSession = session
            windowStart = session.startSeconds
            if session.durationSeconds > 0 {
                contentDuration = session.durationSeconds
                duration = session.durationSeconds
            }
            try await waitForPlaylist(path: session.masterPlaylistUrl, client: client)
            guard !tornDown, !Task.isCancelled else { return }
            guard let url = client.resolvedURL(forPath: session.masterPlaylistUrl) else {
                throw MarinerError.invalidServerAddress
            }
            pendingResume = 0
            installPlayerItem(url: url, client: client)
            position = contentPosition
        } catch MarinerError.unauthorized {
            guard !tornDown else { return }
            authExpired = true
            isBuffering = false
            phase = .failed((MarinerError.unauthorized as Error).localizedDescription)
        } catch is CancellationError {
            // Torn down while restarting.
        } catch {
            guard !tornDown, !Task.isCancelled else { return }
            isBuffering = false
            phase = .failed(error.localizedDescription)
        }
    }

    private func waitForPlaylist(path: String, client: MarinerClient) async throws {
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if Task.isCancelled { throw CancellationError() }
            do {
                _ = try await client.fetchData(path: path)
                return
            } catch let error as MarinerError {
                if case let .server(status, _, _) = error, status == 404 || status == 503 {
                    try await Task.sleep(for: .milliseconds(250))
                    continue
                }
                throw error
            }
        }
        throw MarinerError.server(
            status: 408,
            code: "timeout",
            message: strings.player.streamTimeout
        )
    }

    // MARK: - Observations

    private func observeItem(_ item: AVPlayerItem) {
        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] playerItem, _ in
            let status = playerItem.status
            let message = playerItem.error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.itemStatusChanged(status, message: message)
            }
        }
    }

    private func itemStatusChanged(_ status: AVPlayerItem.Status, message: String?) {
        guard !tornDown else { return }
        switch status {
        case .readyToPlay:
            Task { [weak self] in
                await self?.beginPlaybackWhenReady()
            }
        case .failed:
            isBuffering = false
            isPlaying = false
            phase = .failed(message ?? strings.player.playbackFailed)
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func beginPlaybackWhenReady() async {
        guard !tornDown else { return }
        if pendingResume > 0 {
            let target = pendingResume
            pendingResume = 0
            _ = await player.seek(
                to: CMTime(seconds: target, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        }
        guard !tornDown else { return }
        player.play()
        isBuffering = false
        phase = .ready
    }

    private func observeTimeControl() {
        timeControlObservation?.invalidate()
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor [weak self] in
                self?.timeControlChanged(status)
            }
        }
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        guard !tornDown else { return }
        switch status {
        case .playing:
            isPlaying = true
            isBuffering = false
            if case .ready = phase {} else { phase = .ready }
        case .waitingToPlayAtSpecifiedRate:
            isPlaying = true
            isBuffering = true
        case .paused:
            isPlaying = false
            isBuffering = false
        @unknown default:
            break
        }
    }

    private func addTimeObserver() {
        if let token = timeObserver {
            player.removeTimeObserver(token)
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in
                self?.timeDidMove(to: seconds)
            }
        }
    }

    private func timeDidMove(to playerSeconds: Double) {
        guard !tornDown, playerSeconds.isFinite else { return }
        let content = windowStart + playerSeconds
        position = max(0, contentDuration > 0 ? min(content, contentDuration) : content)
        if isBuffering { isBuffering = false }
        if case .ready = phase {} else { phase = .ready }
        maybeSaveProgress()
    }

    private func observeNotifications(for item: AVPlayerItem) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.playbackEnded()
            }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, !self.tornDown else { return }
                self.isPlaying = false
                self.isBuffering = false
                self.phase = .failed(message ?? strings.player.playbackFailed)
            }
        }
    }

    private func playbackEnded() {
        guard !tornDown else { return }
        isPlaying = false
        isBuffering = false
        if contentDuration > 0 {
            position = contentDuration
        }
        if let client {
            let id = itemId
            let pos = position
            let dur = contentDuration
            guard dur > 0 else { return }
            lastSavedPosition = pos
            isSaving = true
            Task { [weak self] in
                defer { self?.isSaving = false }
                do {
                    _ = try await client.updatePlaybackState(
                        itemId: id,
                        positionSeconds: pos,
                        durationSeconds: dur
                    )
                } catch MarinerError.unauthorized {
                    self?.authExpired = true
                } catch {
                    // Best-effort save; playback already ended.
                }
            }
        }
    }

    private func maybeSaveProgress() {
        guard !tornDown, !isSaving, contentDuration > 0, position > 0,
              let client else { return }
        guard abs(position - lastSavedPosition) >= 5 else { return }
        lastSavedPosition = position
        let id = itemId
        let pos = position
        let dur = contentDuration
        isSaving = true
        Task { [weak self] in
            defer { self?.isSaving = false }
            do {
                _ = try await client.updatePlaybackState(
                    itemId: id,
                    positionSeconds: pos,
                    durationSeconds: dur
                )
            } catch MarinerError.unauthorized {
                self?.authExpired = true
            } catch {
                // Resume saves are best-effort and retried on the next tick.
            }
        }
    }

    private func cleanup(endSession: Bool) {
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let token = timeObserver {
            player.removeTimeObserver(token)
            timeObserver = nil
        }
        let center = NotificationCenter.default
        if let endObserver {
            center.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failObserver {
            center.removeObserver(failObserver)
            self.failObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)

        if endSession, let session = hlsSession, let client {
            let sessionId = session.sessionId
            let clientId = clientSessionId
            Task {
                try? await client.endHlsSession(sessionId: sessionId, clientSessionId: clientId)
            }
        }
        hlsSession = nil
    }
}
