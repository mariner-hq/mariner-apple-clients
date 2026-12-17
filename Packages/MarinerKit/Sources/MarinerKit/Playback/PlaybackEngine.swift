import Foundation
import Observation

/// Shared playback session core for solo, offline and party playback. Owns the
/// explicit phase machine, player boundary wiring, source/session lifecycle,
/// HLS window arithmetic, resume seeking and progress recording. Feature
/// models keep only their feature-specific orchestration (extras, party room
/// state, menus) and observe this engine.
@MainActor
@Observable
public final class PlaybackEngine {
    public private(set) var phase: PlaybackPhase = .idle
    public private(set) var position: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var isPlaying = false
    public private(set) var isBuffering = false
    public private(set) var authExpired = false
    public private(set) var windowStart: Double = 0
    public private(set) var currentSessionId: String?

    public var onPresentationChanged: (() -> Void)?
    public var onPlaybackEnded: (() -> Void)?

    @ObservationIgnored private let player: any PlaybackPlayer
    @ObservationIgnored private var service: (any PlaybackService)?
    @ObservationIgnored private let recordsProgress: Bool
    @ObservationIgnored private let clientSessionId: String
    @ObservationIgnored private let progressRecorder = PlaybackProgressRecorder()
    @ObservationIgnored private var machine = PlaybackStateMachine()
    @ObservationIgnored private var source: PlaybackSource?
    @ObservationIgnored private var ownedHLSSessionId: String?
    @ObservationIgnored private var itemId = ""
    @ObservationIgnored private var pendingSeekContentSeconds: Double = 0
    @ObservationIgnored private var pendingSeekThreshold: Double = 0
    @ObservationIgnored private var shouldPlayWhenReady = true
    @ObservationIgnored private var currentVolume: Float?
    @ObservationIgnored private var tornDown = false

    public init(
        player: any PlaybackPlayer,
        service: (any PlaybackService)? = nil,
        recordsProgress: Bool = true,
        clientSessionId: String = UUID().uuidString
    ) {
        self.player = player
        self.service = service
        self.recordsProgress = recordsProgress
        self.clientSessionId = clientSessionId
        player.eventHandler = { [weak self] event in
            Task { @MainActor [weak self] in
                await self?.handle(event)
            }
        }
    }

    public var sourceKind: PlaybackSourceKind? { source?.kind }
    public var isTornDown: Bool { tornDown }
    public var timebase: PlaybackTimebase {
        PlaybackTimebase(windowStart: windowStart, contentDuration: duration)
    }
    public var playerSeconds: Double { player.currentTimeSeconds }
    public var hasPlayerItem: Bool { player.hasItem }

    public func configure(service: any PlaybackService) {
        self.service = service
    }

    // MARK: - Lifecycle

    /// Ends any prior owned session, clears the player and resets to a new
    /// loading state for `itemId`.
    public func prepareForLoad(itemId: String) async {
        await cleanup(endSession: true)
        resetForLoad(itemId: itemId)
    }

    public func cleanup(endSession: Bool) async {
        player.clearItem()
        if endSession {
            await endOwnedSession()
        } else {
            ownedHLSSessionId = nil
        }
        source = nil
        currentSessionId = nil
    }

    @discardableResult
    public func tearDown() -> Task<Void, Never>? {
        guard !tornDown else { return nil }
        tornDown = true
        let finalPosition = position
        let finalDuration = duration
        let finalItemId = itemId
        let finalSessionId = ownedHLSSessionId
        let sessionClientId = clientSessionId
        let activeService = service
        let shouldRecordFinal = recordsProgress
            && finalDuration > 0
            && finalPosition > 0
            && !finalItemId.isEmpty
        ownedHLSSessionId = nil
        currentSessionId = nil
        source = nil
        player.clearItem()
        if shouldRecordFinal, let activeService {
            progressRecorder.recordFinal(
                position: finalPosition,
                duration: finalDuration,
                save: {
                    try await activeService.savePlaybackState(
                        itemId: finalItemId,
                        position: finalPosition,
                        duration: finalDuration
                    )
                },
                onUnauthorized: { [weak self] in self?.markAuthExpired() }
            )
        }
        guard let finalSessionId, let activeService else { return nil }
        return Task { @MainActor in
            try? await activeService.endHlsSession(
                sessionId: finalSessionId,
                clientSessionId: sessionClientId
            )
        }
    }

    public func presentResumePrompt(position: Double, duration: Double) {
        self.duration = max(duration, 0)
        self.position = max(position, 0)
        isBuffering = false
    }

    private func resetForLoad(itemId: String) {
        tornDown = false
        progressRecorder.reset()
        self.itemId = itemId
        source = nil
        ownedHLSSessionId = nil
        currentSessionId = nil
        position = 0
        duration = 0
        windowStart = 0
        isPlaying = false
        isBuffering = true
        pendingSeekContentSeconds = 0
        pendingSeekThreshold = 0
        shouldPlayWhenReady = true
        currentVolume = nil
        transition(.beginLoading)
    }

    // MARK: - Starting sources

    public func start(
        plan: PlaybackPlan,
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?
    ) async throws {
        switch plan.mode {
        case .direct:
            try await startDirect(
                itemId: itemId,
                resume: resume,
                knownDuration: knownDuration,
                volume: volume
            )
        case .hls:
            try await startHls(
                itemId: itemId,
                resume: resume,
                knownDuration: knownDuration,
                volume: volume
            )
        }
    }

    public func startDirect(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?
    ) async throws {
        guard let url = service?.streamURL(itemId: itemId) else {
            throw MarinerError.invalidServerAddress
        }
        guard !tornDown, !Task.isCancelled else { return }
        let total = max(knownDuration, 0)
        duration = total
        position = clampedPosition(resume)
        windowStart = 0
        currentSessionId = nil
        let source = PlaybackSource.direct(url: url, contentDuration: total)
        install(
            source: source,
            volume: volume,
            pendingSeekContent: position,
            pendingSeekThreshold: 0,
            shouldPlay: true
        )
    }

    public func startHls(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?
    ) async throws {
        guard let service else {
            throw MarinerError.invalidServerAddress
        }
        let session = try await service.startHlsSession(
            itemId: itemId,
            startSeconds: resume,
            clientSessionId: clientSessionId
        )
        ownedHLSSessionId = session.sessionId
        currentSessionId = session.sessionId
        let total = max(
            session.durationSeconds > 0 ? session.durationSeconds : knownDuration,
            0
        )
        duration = total
        position = clampedPosition(resume)
        windowStart = session.startSeconds
        guard !tornDown, !Task.isCancelled else { return }
        try await service.waitForPlaylist(path: session.masterPlaylistUrl)
        guard !tornDown, !Task.isCancelled else { return }
        guard let url = service.resolvedURL(forPath: session.masterPlaylistUrl) else {
            throw MarinerError.invalidServerAddress
        }
        let source = PlaybackSource.hls(
            url: url,
            session: session,
            knownDuration: knownDuration
        )
        install(
            source: source,
            volume: volume,
            pendingSeekContent: nil,
            pendingSeekThreshold: 0,
            shouldPlay: true
        )
    }

    public func startOffline(url: URL, volume: Float?) async {
        guard !tornDown, !Task.isCancelled else { return }
        let loadedDuration = await player.assetDurationSeconds(for: url)
        guard !tornDown, !Task.isCancelled else { return }
        if let loadedDuration, loadedDuration.isFinite, loadedDuration > 0 {
            duration = loadedDuration
        }
        position = 0
        windowStart = 0
        currentSessionId = nil
        let source = PlaybackSource.offline(url: url, contentDuration: duration)
        install(
            source: source,
            volume: volume,
            pendingSeekContent: nil,
            pendingSeekThreshold: 0,
            shouldPlay: true
        )
    }

    public func attachParty(
        session: PartySessionInfo,
        transport: PartyTransport,
        duration: Double,
        volume: Float?
    ) async throws {
        guard let service else {
            throw MarinerError.invalidServerAddress
        }
        currentSessionId = session.sessionId
        windowStart = session.sessionStartSeconds
        self.duration = max(duration, 0)
        position = max(transport.positionSeconds, 0)
        pendingSeekContentSeconds = transport.positionSeconds
        pendingSeekThreshold = 0.25
        shouldPlayWhenReady = transport.playing
        let path = "/api/v1/hls/\(session.sessionId)/master.m3u8"
        try await service.waitForPlaylist(path: path)
        guard !tornDown, !Task.isCancelled else { return }
        guard let url = service.resolvedURL(forPath: path) else {
            throw MarinerError.invalidServerAddress
        }
        let source = PlaybackSource.party(
            url: url,
            session: session,
            contentDuration: self.duration
        )
        install(
            source: source,
            volume: volume,
            pendingSeekContent: pendingSeekContentSeconds,
            pendingSeekThreshold: 0.25,
            shouldPlay: shouldPlayWhenReady
        )
    }

    private func install(
        source: PlaybackSource,
        volume: Float?,
        pendingSeekContent: Double?,
        pendingSeekThreshold: Double,
        shouldPlay: Bool
    ) {
        self.source = source
        windowStart = source.windowStart
        duration = max(source.contentDuration, 0)
        if source.ownsServerSession, let sessionId = source.sessionId {
            ownedHLSSessionId = sessionId
        }
        if let sessionId = source.sessionId {
            currentSessionId = sessionId
        }
        pendingSeekContentSeconds = pendingSeekContent ?? 0
        self.pendingSeekThreshold = pendingSeekThreshold
        shouldPlayWhenReady = shouldPlay
        if let volume {
            currentVolume = volume
            player.setVolume(volume)
        }
        let headers: [String: String] = source.kind == .offline
            ? [:]
            : (service?.mediaRequestHeaders() ?? [:])
        isBuffering = true
        transition(.loading)
        player.install(url: source.url, headers: headers)
    }

    // MARK: - Player events

    public func handle(_ event: PlaybackPlayerEvent) async {
        guard !tornDown else { return }
        switch event {
        case let .itemStatus(status, message):
            switch status {
            case .unknown:
                break
            case .readyToPlay:
                await itemBecameReady()
            case .failed:
                failPlayback(message: message)
            }
        case let .playbackFailed(message):
            failPlayback(message: message)
        case .reachedEnd:
            await playbackEnded()
        case let .timeControl(status):
            applyTimeControl(status)
        case let .timeMoved(seconds):
            await timeDidMove(to: seconds)
        }
    }

    private func itemBecameReady() async {
        guard !tornDown else { return }
        if duration <= 0 {
            let seconds = player.itemDurationSeconds
            if seconds.isFinite, seconds > 0 {
                duration = seconds
            }
        }
        let pending = pendingSeekContentSeconds
        pendingSeekContentSeconds = 0
        let target = timebase.playerTime(forContentSeconds: pending)
        if target > pendingSeekThreshold {
            await player.seek(toSeconds: target)
            guard !tornDown else { return }
        }
        if shouldPlayWhenReady {
            player.play()
        }
        isBuffering = false
        transition(.itemReady)
        onPresentationChanged?()
    }

    private func applyTimeControl(_ status: PlaybackPlayerTimeControlStatus) {
        switch status {
        case .playing:
            isPlaying = true
            isBuffering = false
            transition(.itemReady)
        case .waitingToPlay:
            isPlaying = true
            isBuffering = true
        case .paused:
            isPlaying = false
            isBuffering = false
        }
        onPresentationChanged?()
    }

    private func timeDidMove(to playerSeconds: Double) async {
        guard !tornDown, playerSeconds.isFinite else { return }
        position = timebase.contentTime(fromPlayerSeconds: playerSeconds)
        if isBuffering { isBuffering = false }
        transition(.itemReady)
        onPresentationChanged?()
        await maybeSaveProgress()
    }

    private func failPlayback(message: String?) {
        isPlaying = false
        isBuffering = false
        transition(.fail(message ?? strings.player.playbackFailed))
    }

    private func playbackEnded() async {
        guard !tornDown else { return }
        isPlaying = false
        isBuffering = false
        if duration > 0 {
            position = duration
        }
        let progressTask = recordFinalProgress(
            position: position,
            duration: duration
        )
        onPresentationChanged?()
        onPlaybackEnded?()
        if let progressTask {
            await progressTask.value
        }
    }

    // MARK: - Transport

    public func togglePlayback() {
        guard phase == .ready else { return }
        if isPlaying {
            player.pause()
            return
        }
        if duration > 0, position >= duration - 0.5 {
            player.seekNow(toSeconds: 0)
            position = 0
            onPresentationChanged?()
        }
        player.play()
    }

    public func pause() {
        player.pause()
    }

    public func setLocalPlayback(_ play: Bool) {
        if play {
            player.play()
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
        onPresentationChanged?()
    }

    public func setAuthoritativePosition(_ seconds: Double, playing: Bool? = nil) {
        guard seconds.isFinite else { return }
        position = max(0, seconds)
        if let playing {
            shouldPlayWhenReady = playing
        }
        onPresentationChanged?()
    }

    public func seekPlayer(toPlayerSeconds seconds: Double) async {
        guard !tornDown, seconds.isFinite else { return }
        await player.seek(toSeconds: seconds)
    }

    public func seek(toContentSeconds target: Double) async {
        guard target.isFinite, player.hasItem, !tornDown else { return }
        let clamped = max(0, min(duration > 0 ? duration : target, target))
        position = clamped
        onPresentationChanged?()
        switch source?.kind {
        case .direct, .offline:
            await player.seek(toSeconds: clamped)
        case .hls:
            if clamped < windowStart - 0.25 {
                await restartHls(at: clamped)
            } else {
                let mediaTarget = PlaybackTimebase(windowStart: windowStart)
                    .playerTime(forContentSeconds: clamped)
                await player.seek(toSeconds: mediaTarget)
            }
        case .party:
            let mediaTarget = timebase.playerTime(forContentSeconds: clamped)
            await player.seek(toSeconds: mediaTarget)
        case nil:
            break
        }
    }

    private func restartHls(at contentPosition: Double) async {
        guard let source, source.kind == .hls, let service else { return }
        let item = itemId
        let knownDuration = duration
        await cleanup(endSession: true)
        isBuffering = true
        transition(.loading)
        position = contentPosition
        do {
            let session = try await service.startHlsSession(
                itemId: item,
                startSeconds: contentPosition,
                clientSessionId: clientSessionId
            )
            ownedHLSSessionId = session.sessionId
            currentSessionId = session.sessionId
            guard !tornDown, !Task.isCancelled else { return }
            windowStart = session.startSeconds
            if session.durationSeconds > 0 {
                duration = session.durationSeconds
            }
            try await service.waitForPlaylist(path: session.masterPlaylistUrl)
            guard !tornDown, !Task.isCancelled else { return }
            guard let url = service.resolvedURL(forPath: session.masterPlaylistUrl) else {
                throw MarinerError.invalidServerAddress
            }
            let newSource = PlaybackSource.hls(
                url: url,
                session: session,
                knownDuration: knownDuration
            )
            install(
                source: newSource,
                volume: currentVolume,
                pendingSeekContent: nil,
                pendingSeekThreshold: 0,
                shouldPlay: true
            )
            position = contentPosition
            onPresentationChanged?()
        } catch is CancellationError {
            // The view went away mid-restart.
        } catch {
            guard !tornDown, !Task.isCancelled else { return }
            fail(error)
        }
    }

    // MARK: - Failure and auth

    public func fail(_ error: Error) {
        guard !tornDown else { return }
        if error is CancellationError { return }
        if let mariner = error as? MarinerError, mariner.isUnauthorized {
            isPlaying = false
            isBuffering = false
            transition(.unauthorized(mariner.localizedDescription))
        } else {
            isPlaying = false
            isBuffering = false
            transition(.fail(error.localizedDescription))
        }
    }

    public func fail(message: String) {
        guard !tornDown else { return }
        isPlaying = false
        isBuffering = false
        transition(.fail(message))
    }

    public func markAuthExpired() {
        transition(.authExpired)
    }

    public func endRoom() {
        transition(.end)
    }

    // MARK: - Progress

    private func maybeSaveProgress() async {
        guard recordsProgress,
              !tornDown,
              duration > 0,
              position > 0,
              !itemId.isEmpty,
              let service
        else { return }
        let savedPosition = position
        let savedDuration = duration
        let savedItemId = itemId
        let task = progressRecorder.recordIfNeeded(
            position: savedPosition,
            duration: savedDuration,
            save: {
                try await service.savePlaybackState(
                    itemId: savedItemId,
                    position: savedPosition,
                    duration: savedDuration
                )
            },
            onUnauthorized: { [weak self] in self?.markAuthExpired() }
        )
        if let task {
            await task.value
        }
    }

    private func recordFinalProgress(
        position: Double,
        duration: Double
    ) -> Task<Void, Never>? {
        guard recordsProgress,
              duration > 0,
              !itemId.isEmpty,
              let service
        else { return nil }
        let savedItemId = itemId
        return progressRecorder.recordFinal(
            position: position,
            duration: duration,
            save: {
                try await service.savePlaybackState(
                    itemId: savedItemId,
                    position: position,
                    duration: duration
                )
            },
            onUnauthorized: { [weak self] in self?.markAuthExpired() }
        )
    }

    // MARK: - Helpers

    private func clampedPosition(_ target: Double) -> Double {
        let nonnegative = max(0, target.isFinite ? target : 0)
        guard duration > 0 else { return nonnegative }
        return min(nonnegative, duration)
    }

    private func endOwnedSession() async {
        guard let sessionId = ownedHLSSessionId else { return }
        ownedHLSSessionId = nil
        guard let service else { return }
        try? await service.endHlsSession(
            sessionId: sessionId,
            clientSessionId: clientSessionId
        )
    }

    private func transition(_ event: PlaybackPhaseEvent) {
        machine.apply(event)
        phase = machine.phase
        authExpired = machine.authExpired
    }
}
