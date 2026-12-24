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
    public internal(set) var position: Double = 0
    public internal(set) var duration: Double = 0
    public private(set) var isPlaying = false
    public internal(set) var isBuffering = false
    public private(set) var authExpired = false
    public internal(set) var windowStart: Double = 0
    public internal(set) var currentSessionId: String?
    public internal(set) var playbackRate: Double = 1
    public internal(set) var availableQualityCaps: [PlaybackQualityCap] = []
    public internal(set) var selectedQualityCap: PlaybackQualityCap?
    /// The bitmap subtitle track id requested when the active solo HLS session
    /// was minted. This is a request only: the server session response carries
    /// no burn-in acknowledgement.
    public internal(set) var requestedBurnSubtitleTrackId: String?
    /// True once a failed solo direct source has switched to adaptive HLS.
    /// Reset for a new item load, offline or party source.
    public internal(set) var didFallBackToHLS = false

    public var onPresentationChanged: (() -> Void)?
    public var onPlaybackEnded: (() -> Void)?
    public var onAudioSelectionChanged: (() -> Void)?

    @ObservationIgnored let player: any PlaybackPlayer
    @ObservationIgnored let audio: PlaybackAudioController
    @ObservationIgnored var service: (any PlaybackService)?
    @ObservationIgnored private let recordsProgress: Bool
    @ObservationIgnored var clientSessionId: String
    @ObservationIgnored private let progressRecorder = PlaybackProgressRecorder()
    @ObservationIgnored private var machine = PlaybackStateMachine()
    @ObservationIgnored var source: PlaybackSource?
    @ObservationIgnored var reader: PlaybackHLSReader?
    @ObservationIgnored var sourceGeneration = 0
    var interrupted = false
    var didReachEnd = false
    var localPlaybackHold = false
    @ObservationIgnored var initialSeekInFlight = false
    @ObservationIgnored var itemId = ""
    @ObservationIgnored var pendingSeekContentSeconds: Double = 0
    @ObservationIgnored var pendingSeekThreshold: Double = 0
    @ObservationIgnored var shouldPlayWhenReady = true
    @ObservationIgnored var currentVolume: Float?
    @ObservationIgnored var offlineProgressHandler: (@MainActor (Double, Double) async throws -> Void)?
    @ObservationIgnored var tornDown = false
    @ObservationIgnored var burnSwitchGeneration = 0
    @ObservationIgnored var isBurnSwitchInFlight = false
    @ObservationIgnored let fallsBackToHLSOnDirectFailure: Bool
    @ObservationIgnored var fallbackTask: Task<Void, Never>?
    @ObservationIgnored var directFallbackToken = 0
    @ObservationIgnored var directFallbackUsed = false
    @ObservationIgnored var hlsRestartTask: Task<Void, Never>?
    @ObservationIgnored var hlsRestartReleaseTask: Task<Void, Never>?
    @ObservationIgnored var hlsRestartToken = 0
    /// Speculative native seeks must retire within this bound so their token
    /// cannot suppress ticks indefinitely. Normal buffered seeks complete in
    /// milliseconds while an unresolved edge seek can wait without a callback.
    @ObservationIgnored var speculativeSeekTimeout: Duration = .seconds(2)
    /// Injectable sleep seam for deterministic speculative seek timeouts.
    @ObservationIgnored var speculativeSeekSleep: @MainActor (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    /// A completed speculative native seek must still show playback advancing
    /// within this bound; otherwise the engine falls back once to a fresh
    /// reader anchored at the target.
    @ObservationIgnored var speculativeProgressTimeout: Duration = .seconds(2)
    /// Injectable sleep seam for deterministic speculative progress checks.
    @ObservationIgnored var speculativeProgressSleep: @MainActor (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    @ObservationIgnored var seekGeneration = 0
    @ObservationIgnored var activeNativeSeekToken: Int?
    @ObservationIgnored var seekLandingContentSeconds: Double?
    @ObservationIgnored var seekPreviousContentSeconds: Double?
    @ObservationIgnored var seekPlayerBeforeContentSeconds: Double?
    @ObservationIgnored var pendingSpeculativeSeek: SpeculativeSeekWaiter?
    @ObservationIgnored var speculativePlaybackTarget: Double?
    @ObservationIgnored var speculativePlaybackBaseline: Double?
    @ObservationIgnored var speculativePlaybackConfirmationTask: Task<Void, Never>?
    @ObservationIgnored var speculativePlaybackConfirmationToken = 0

    /// Identity of the active source plus the restart generation that owns
    /// it. Operations that suspend must revalidate this lease before mutating
    /// engine state so a newer source or item load always wins.
    struct SourceLease: Equatable, Sendable {
        let itemId: String
        let generation: Int
        let restartToken: Int
    }

    func captureSourceLease() -> SourceLease {
        SourceLease(
            itemId: itemId,
            generation: sourceGeneration,
            restartToken: hlsRestartToken
        )
    }

    func isCurrentLease(_ lease: SourceLease) -> Bool {
        !tornDown && !Task.isCancelled &&
            itemId == lease.itemId &&
            sourceGeneration == lease.generation &&
            hlsRestartToken == lease.restartToken
    }

    public init(
        player: any PlaybackPlayer,
        service: (any PlaybackService)? = nil,
        recordsProgress: Bool = true,
        clientSessionId: String = UUID().uuidString,
        fallsBackToHLSOnDirectFailure: Bool = false
    ) {
        self.player = player
        self.audio = PlaybackAudioController(player: player)
        self.service = service
        self.recordsProgress = recordsProgress
        self.clientSessionId = clientSessionId
        self.fallsBackToHLSOnDirectFailure = fallsBackToHLSOnDirectFailure
    }

    public var audioState: PlaybackAudioState {
        PlaybackAudioState(
            itemID: itemId,
            sourceGeneration: sourceGeneration,
            selectionRevision: audio.revision
        )
    }

    public var sourceKind: PlaybackSourceKind? { source?.kind }
    public var isTornDown: Bool { tornDown }
    /// True once local playback reached the end and stays stopped there
    /// until an explicit replay/seek, a new session, or teardown.
    public var hasReachedEnd: Bool { didReachEnd }
    /// True while an audio interruption is active.
    public var isInterrupted: Bool { interrupted }
    /// True after a declined interruption until user resume, server pause,
    /// an authoritative seek or a new session clears the local-only hold.
    public var hasLocalPlaybackHold: Bool { localPlaybackHold }
    public var partyLocalPlaybackState: PartyLocalPlaybackState {
        PartyLocalPlaybackState(
            hasReachedEnd: didReachEnd,
            isInterrupted: interrupted,
            hasLocalPlaybackHold: localPlaybackHold
        )
    }
    /// Only solo on-demand sources backed by a player with native rate control
    /// expose speed choices; party playback stays at normal speed to keep room
    /// transport sync intact and conformers without rate support stay at 1x.
    public var supportsPlaybackRate: Bool {
        guard player.supportsPlaybackRate,
              !tornDown,
              phase == .loading || phase == .ready
        else { return false }
        switch source?.kind {
        case .direct, .hls, .offline:
            return true
        case .party, nil:
            return false
        }
    }
    /// Solo adaptive HLS with more than one verified server tier (a meaningful
    /// alternative to automatic) and a player that applies native AVPlayerItem
    /// quality preferences.
    public var supportsQualityControls: Bool {
        guard player.supportsPlaybackQualityPreference,
              !tornDown,
              phase == .loading || phase == .ready,
              source?.kind == .hls
        else { return false }
        return availableQualityCaps.count > 1
    }
    public var timebase: PlaybackTimebase {
        PlaybackTimebase(windowStart: windowStart, contentDuration: duration)
    }
    public var playerSeconds: Double { player.currentTimeSeconds }
    public var hasPlayerItem: Bool { player.hasItem }

    public func configure(service: any PlaybackService) {
        self.service = service
    }

    /// Disconnect the previous account's service after preparing a local load.
    public func clearService() {
        service = nil
    }

    // MARK: - Lifecycle

    /// Ends any prior owned session, clears the player and resets to a new
    /// loading state for `itemId`.
    public func prepareForLoad(itemId: String) async {
        guard !Task.isCancelled else { return }
        _ = cancelHlsRestart()
        reconcilePendingSpeculativeSeekForProgress()
        if !tornDown, source != nil, position > 0 {
            _ = recordProgress(final: true)
        }
        let release = detach()
        resetForLoad(itemId: itemId)
        await release?.value
    }

    public func cleanup(endSession: Bool) async {
        let pendingRestart = cancelHlsRestart()
        cancelDirectFallback()
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        reconcilePendingSpeculativeSeekForProgress()
        clearSeekLandingFence()
        let release = detach(endSession: endSession)
        await release?.value
        await pendingRestart.release?.value
        if endSession {
            await pendingRestart.task?.value
        }
    }

    /// Cancels any HLS window/replay restart and hands back its in-flight
    /// tasks so teardown and explicit source changes can wait for reader
    /// releases they already started. Bumping the token also fences a stale
    /// restart whose release completes after this call.
    @discardableResult
    func cancelHlsRestart() -> (
        task: Task<Void, Never>?,
        release: Task<Void, Never>?
    ) {
        hlsRestartToken += 1
        let task = hlsRestartTask
        let release = hlsRestartReleaseTask
        task?.cancel()
        hlsRestartTask = nil
        hlsRestartReleaseTask = nil
        return (task, release)
    }

    /// Invalidate before any suspension. A previous DELETE or seek can then
    /// finish without clearing the replacement's state.
    func detach(endSession: Bool = true) -> Task<Void, Never>? {
        retirePendingSpeculativeSeek(.cancelled)
        cancelSpeculativePlaybackConfirmation(clearTarget: true)
        sourceGeneration += 1
        seekGeneration &+= 1
        activeNativeSeekToken = nil
        initialSeekInFlight = false
        resetAudioSelection()
        player.eventHandler = nil
        player.clearItem()
        isPlaying = false
        isBuffering = false
        source = nil
        currentSessionId = nil
        defer { reader = nil }
        return endSession ? reader?.release() : nil
    }

    @discardableResult
    public func tearDown() -> Task<Void, Never>? {
        guard !tornDown else { return nil }
        tornDown = true
        interrupted = false
        localPlaybackHold = false
        let pendingRestart = cancelHlsRestart()
        cancelDirectFallback()
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        reconcilePendingSpeculativeSeekForProgress()
        clearSeekLandingFence()
        let final = position > 0 ? recordProgress(final: true) : nil
        let release = detach()
        let tasks: [Task<Void, Never>] = [
            final,
            release,
            pendingRestart.release,
            pendingRestart.task,
        ].compactMap { $0 }
        guard !tasks.isEmpty else { return nil }
        return Task {
            for task in tasks {
                await task.value
            }
        }
    }

    public func presentResumePrompt(position: Double, duration: Double) {
        self.duration = max(duration, 0)
        self.position = max(position, 0)
        isBuffering = false
    }

    private func resetForLoad(itemId: String) {
        cancelSpeculativePlaybackConfirmation(clearTarget: true)
        cancelDirectFallback()
        didFallBackToHLS = false
        directFallbackUsed = false
        tornDown = false
        interrupted = false
        didReachEnd = false
        localPlaybackHold = false
        progressRecorder.reset()
        self.itemId = itemId
        source = nil
        currentSessionId = nil
        position = 0
        duration = 0
        windowStart = 0
        isPlaying = false
        isBuffering = true
        activeNativeSeekToken = nil
        clearSeekLandingFence()
        pendingSeekContentSeconds = 0
        pendingSeekThreshold = 0
        shouldPlayWhenReady = true
        currentVolume = nil
        offlineProgressHandler = nil
        requestedBurnSubtitleTrackId = nil
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        resetQualityControls()
        transition(.beginLoading)
    }

    func resetQualityControls() {
        availableQualityCaps = []
        selectedQualityCap = nil
    }

    func updateQualityCaps(for session: HlsSession) {
        let caps = PlaybackQualityCap.verifiedCaps(forActiveTiers: session.activeTiers)
        availableQualityCaps = caps
        if caps.count <= 1 || selectedQualityCap.map({ !caps.contains($0) }) == true {
            selectedQualityCap = nil
        }
    }

    func applyQualityPreference() {
        guard player.supportsPlaybackQualityPreference else { return }
        player.applyPlaybackQualityPreference(source?.kind == .hls ? selectedQualityCap : nil)
    }

    // MARK: - Player events

    public func handle(_ event: PlaybackPlayerEvent) async {
        guard !tornDown, !didReachEnd, source != nil, phase == .loading || phase == .ready else { return }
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
        case let .audioSelectionChanged(snapshot):
            handleAudioSelectionChanged(snapshot)
        case let .audioSelectionApplyFailed(snapshot):
            handleAudioSelectionApplyFailed(snapshot)
        }
    }

    private func itemBecameReady() async {
        guard !initialSeekInFlight else { return }
        let generation = sourceGeneration
        if duration <= 0 {
            let seconds = player.itemDurationSeconds
            if seconds.isFinite, seconds > 0 {
                duration = seconds
            }
        }
        let target = timebase.playerTime(forContentSeconds: pendingSeekContentSeconds)
        if target > pendingSeekThreshold {
            initialSeekInFlight = true
            let before = timebase.contentTime(fromPlayerSeconds: player.currentTimeSeconds)
            beginSeekLandingFence(
                target: pendingSeekContentSeconds,
                previousContent: position,
                playerBeforeContent: before
            )
            await player.seek(toSeconds: target)
            guard isCurrent(generation), phase.failureMessage == nil, !didReachEnd else { return }
            initialSeekInFlight = false
            // A newer room snapshot or seek may have arrived while AVPlayer sought.
            let latestContent = pendingSeekContentSeconds
            let latest = timebase.playerTime(forContentSeconds: latestContent)
            if abs(latest - target) > pendingSeekThreshold {
                player.seekNow(toSeconds: latest)
            }
            position = clampedPosition(latestContent)
            updateSeekLandingTarget(position)
        }
        pendingSeekContentSeconds = 0
        if shouldPlayWhenReady && !interrupted {
            player.play()
        }
        isBuffering = false
        transition(.itemReady)
        onPresentationChanged?()
        await loadAudioSelectionIfNeeded(for: generation)
    }

    private func loadAudioSelectionIfNeeded(for generation: Int) async {
        let loaded = await audio.loadIfNeeded(
            generation: generation,
            isEligible: isDirectOrOfflineAudioSource && (phase == .loading || phase == .ready),
            stillCurrent: { [weak self] in
                guard let self else { return false }
                return generation == self.sourceGeneration && !self.isTornDown && !Task.isCancelled
            }
        )
        guard loaded else { return }
        onAudioSelectionChanged?()
        onPresentationChanged?()
    }

    private func applyTimeControl(_ status: PlaybackPlayerTimeControlStatus) {
        guard !interrupted || status == .paused else { return }
        let hasSpeculativeIntent = pendingSpeculativeSeek != nil
            || speculativePlaybackTarget != nil
        switch status {
        case .playing:
            isPlaying = true
            isBuffering = false
            transition(.itemReady)
            if hasSpeculativeIntent {
                if !interrupted, !localPlaybackHold {
                    shouldPlayWhenReady = true
                }
                scheduleSpeculativePlaybackConfirmationIfNeeded()
            }
        case .waitingToPlay:
            isPlaying = true
            isBuffering = true
            if hasSpeculativeIntent {
                if !interrupted, !localPlaybackHold {
                    shouldPlayWhenReady = true
                }
                scheduleSpeculativePlaybackConfirmationIfNeeded()
            }
        case .paused:
            isPlaying = false
            isBuffering = false
            if hasSpeculativeIntent {
                shouldPlayWhenReady = false
                cancelSpeculativePlaybackConfirmation(clearTarget: false)
            }
        }
        onPresentationChanged?()
    }

    private func timeDidMove(to playerSeconds: Double) async {
        guard !tornDown, !initialSeekInFlight, activeNativeSeekToken == nil,
              pendingSeekContentSeconds == 0, playerSeconds.isFinite else { return }
        let contentSeconds = timebase.contentTime(fromPlayerSeconds: playerSeconds)
        if let landing = seekLandingContentSeconds {
            let tolerance = seekLandingTolerance
            let nearTarget = abs(contentSeconds - landing) <= tolerance
            let staleAnchors = [seekPreviousContentSeconds, seekPlayerBeforeContentSeconds]
                .compactMap { $0 }
            if !nearTarget, staleAnchors.contains(where: { abs(contentSeconds - $0) <= tolerance }) {
                return
            }
            clearSeekLandingFence()
        }
        position = contentSeconds
        noteSpeculativePlaybackProgress(contentSeconds)
        if isBuffering { isBuffering = false }
        transition(.itemReady)
        onPresentationChanged?()
        await recordProgress(final: false)?.value
    }

    private func failPlayback(message: String?) {
        if beginDirectFallbackIfNeeded() { return }
        reconcileSpeculativeStateBeforeFailure()
        isPlaying = false
        isBuffering = false
        transition(.fail(message ?? strings.player.playbackFailed))
    }

    private func playbackEnded() async {
        guard !tornDown else { return }
        retirePendingSpeculativeSeek(.cancelled)
        cancelSpeculativePlaybackConfirmation(clearTarget: true)
        didReachEnd = true
        shouldPlayWhenReady = false
        isPlaying = false
        isBuffering = false
        seekGeneration &+= 1
        activeNativeSeekToken = nil
        clearSeekLandingFence()
        if duration > 0 {
            position = duration
        }
        let progressTask = recordProgress(final: true)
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
            pause()
            return
        }
        play()
    }

    public func play() {
        guard !tornDown, phase == .ready || phase == .loading else { return }
        didReachEnd = false
        localPlaybackHold = false
        shouldPlayWhenReady = true
        guard phase == .ready, !interrupted else { return }
        if duration > 0, position >= duration - 0.5 {
            // The server starts every HLS transcode at the requested anchor
            // (`-ss start_seconds`) while exposing a player timeline from 0.
            // Any positive effective windowStart shifts a player-zero seek by
            // that anchor, so replay from the end mints a fresh content-zero
            // reader through the restart path. An exact zero anchor keeps the
            // existing same-session seek path.
            if source?.kind == .hls, windowStart > 0 {
                position = 0
                _ = beginHlsRestart(at: 0)
                onPresentationChanged?()
                return
            }
            player.seekNow(toSeconds: 0)
            position = 0
            beginSeekLandingFence(target: 0, previousContent: nil, playerBeforeContent: nil)
            onPresentationChanged?()
        }
        player.play()
        scheduleSpeculativePlaybackConfirmationIfNeeded()
    }

    public func pause() {
        shouldPlayWhenReady = false
        cancelSpeculativePlaybackConfirmation(clearTarget: false)
        player.pause()
    }

    /// Sets the solo AVPlayer rate. The rate survives pause, resume, seeks,
    /// HLS window restarts and item reloads within this engine instance, but
    /// party sync and unsupported values are rejected.
    @discardableResult
    public func setPlaybackRate(_ rate: Double) -> Bool {
        guard supportsPlaybackRate, PlaybackSpeed.isValid(rate) else { return false }
        guard playbackRate != rate else { return true }
        playbackRate = rate
        player.setPlaybackRate(rate)
        onPresentationChanged?()
        return true
    }

    /// Selects a preferred maximum resolution and bitrate for solo adaptive
    /// HLS, or `nil` for automatic. It only accepts verified caps available in
    /// the current session and never applies to party, offline or direct
    /// playback.
    @discardableResult
    public func setQualityCap(_ cap: PlaybackQualityCap?) -> Bool {
        guard supportsQualityControls, source?.kind == .hls else { return false }
        if let cap, !availableQualityCaps.contains(cap) { return false }
        guard selectedQualityCap != cap else { return true }
        selectedQualityCap = cap
        applyQualityPreference()
        onPresentationChanged?()
        return true
    }

    /// Audio interruptions suspend the local renderer only. User commands
    /// and room snapshots can still change the desired state while suspended.
    public func beginInterruption() {
        guard !tornDown, !interrupted else { return }
        interrupted = true
        cancelSpeculativePlaybackConfirmation(clearTarget: false)
        player.pause()
        isPlaying = false
        onPresentationChanged?()
    }

    public func endInterruption(shouldResume: Bool) {
        guard interrupted else { return }
        interrupted = false
        guard shouldResume else {
            shouldPlayWhenReady = false
            localPlaybackHold = true
            onPresentationChanged?()
            return
        }
        guard !localPlaybackHold else { return }
        if shouldPlayWhenReady, phase == .ready, player.hasItem {
            player.play()
            scheduleSpeculativePlaybackConfirmationIfNeeded()
        }
    }

    /// Explicit user resume for a locally suspended party session. Clears the
    /// local hold, aligns the player with the authoritative content position
    /// and starts playback locally without posting any room control.
    @discardableResult
    public func resumeLocalPlayback(authoritativeSeconds: Double) async -> Bool {
        guard !tornDown, !didReachEnd, phase == .ready || phase == .loading,
              interrupted || localPlaybackHold else { return false }
        shouldPlayWhenReady = true
        if interrupted {
            localPlaybackHold = false
            onPresentationChanged?()
            return true
        }
        let target = clampedPosition(authoritativeSeconds)
        if phase == .loading {
            localPlaybackHold = false
            position = target
            pendingSeekContentSeconds = target
            onPresentationChanged?()
            return true
        }
        guard player.hasItem else { return false }
        let mediaTarget = timebase.playerTime(forContentSeconds: target)
        await player.seek(toSeconds: mediaTarget)
        guard !tornDown, phase == .ready, !interrupted, !didReachEnd,
              localPlaybackHold, shouldPlayWhenReady else { return false }
        localPlaybackHold = false
        position = target
        player.play()
        isPlaying = true
        onPresentationChanged?()
        return true
    }

    public func setLocalPlayback(_ play: Bool) {
        guard !tornDown, phase == .ready || phase == .loading else { return }
        if play, interrupted || localPlaybackHold || didReachEnd { return }
        shouldPlayWhenReady = play
        guard !interrupted, phase == .ready else { return }
        if play {
            player.play()
            scheduleSpeculativePlaybackConfirmationIfNeeded()
            isPlaying = true
        } else {
            cancelSpeculativePlaybackConfirmation(clearTarget: false)
            player.pause()
            isPlaying = false
        }
        onPresentationChanged?()
    }

    public func setAuthoritativePosition(_ seconds: Double, playing: Bool? = nil) {
        guard !tornDown, phase != .ended, seconds.isFinite else { return }
        let clamped = clampedPosition(seconds)
        position = clamped
        if didReachEnd, !timebase.isAtCompletion(clamped) {
            didReachEnd = false
        }
        if phase == .loading {
            pendingSeekContentSeconds = position
        }
        if let playing {
            if !playing {
                shouldPlayWhenReady = false
                localPlaybackHold = false
            } else if !didReachEnd, !interrupted, !localPlaybackHold {
                shouldPlayWhenReady = true
            }
        }
        onPresentationChanged?()
    }

    // MARK: - Failure and auth

    public func fail(_ error: Error) {
        guard !tornDown else { return }
        if error is CancellationError { return }
        reconcileSpeculativeStateBeforeFailure()
        if let mariner = error as? MarinerError, mariner.isUnauthorized {
            isPlaying = false
            isBuffering = false
            transition(.unauthorized(mariner.localizedDescription))
        } else {
            if beginDirectFallbackIfNeeded() { return }
            isPlaying = false
            isBuffering = false
            transition(.fail(error.localizedDescription))
        }
    }

    public func fail(message: String) {
        guard !tornDown else { return }
        reconcileSpeculativeStateBeforeFailure()
        if beginDirectFallbackIfNeeded() { return }
        isPlaying = false
        isBuffering = false
        transition(.fail(message))
    }

    public func markAuthExpired() {
        reconcileSpeculativeStateBeforeFailure()
        transition(.authExpired)
    }

    public func endRoom() {
        _ = cancelHlsRestart()
        cancelDirectFallback()
        didFallBackToHLS = false
        didReachEnd = false
        localPlaybackHold = false
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        clearSeekLandingFence()
        _ = detach()
        shouldPlayWhenReady = false
        transition(.end)
    }

    // MARK: - Progress

    private func recordProgress(final: Bool) -> Task<Void, Never>? {
        // Local copies persist only through their injected local writer and
        // never report progress to the server, including ticks, ending,
        // teardown and replacement. Online reporting is unchanged. A resume
        // prompt has no installed source yet, so dismissing it must not issue
        // a progress write for the unplayed saved position.
        guard recordsProgress, let source, duration > 0, !itemId.isEmpty else { return nil }
        let position = position
        let duration = duration
        let save: @MainActor () async throws -> Void
        let unauthorized: @MainActor () -> Void
        if source.kind == .offline {
            guard let offlineProgressHandler else { return nil }
            save = { try await offlineProgressHandler(position, duration) }
            unauthorized = {}
        } else {
            guard let service else { return nil }
            let itemId = itemId
            save = { try await service.savePlaybackState(itemId: itemId, position: position, duration: duration) }
            unauthorized = { [weak self] in self?.markAuthExpired() }
        }
        if final {
            return progressRecorder.recordFinal(
                position: position, duration: duration, save: save, onUnauthorized: unauthorized
            )
        }
        return progressRecorder.recordIfNeeded(
            position: position, duration: duration, save: save, onUnauthorized: unauthorized
        )
    }

    // MARK: - Helpers

    func clampedPosition(_ target: Double) -> Double {
        timebase.clampedContentSeconds(target)
    }

    func transition(_ event: PlaybackPhaseEvent) {
        machine.apply(event)
        phase = machine.phase
        authExpired = machine.authExpired
    }
}
