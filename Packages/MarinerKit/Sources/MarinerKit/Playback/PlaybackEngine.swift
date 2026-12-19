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
    public internal(set) var isBuffering = false
    public private(set) var authExpired = false
    public private(set) var windowStart: Double = 0
    public private(set) var currentSessionId: String?
    public private(set) var playbackRate: Double = 1
    public private(set) var availableQualityCaps: [PlaybackQualityCap] = []
    public private(set) var selectedQualityCap: PlaybackQualityCap?
    /// The bitmap subtitle track id requested when the active solo HLS session
    /// was minted. This is a request only: the server session response carries
    /// no burn-in acknowledgement.
    public private(set) var requestedBurnSubtitleTrackId: String?

    public var onPresentationChanged: (() -> Void)?
    public var onPlaybackEnded: (() -> Void)?
    public var onAudioSelectionChanged: (() -> Void)?

    @ObservationIgnored private let player: any PlaybackPlayer
    @ObservationIgnored let audio: PlaybackAudioController
    @ObservationIgnored var service: (any PlaybackService)?
    @ObservationIgnored private let recordsProgress: Bool
    @ObservationIgnored private var clientSessionId: String
    @ObservationIgnored private let progressRecorder = PlaybackProgressRecorder()
    @ObservationIgnored private var machine = PlaybackStateMachine()
    @ObservationIgnored var source: PlaybackSource?
    @ObservationIgnored private var reader: PlaybackHLSReader?
    @ObservationIgnored var sourceGeneration = 0
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored var didReachEnd = false
    @ObservationIgnored private var initialSeekInFlight = false
    @ObservationIgnored var itemId = ""
    @ObservationIgnored private var pendingSeekContentSeconds: Double = 0
    @ObservationIgnored private var pendingSeekThreshold: Double = 0
    @ObservationIgnored private var shouldPlayWhenReady = true
    @ObservationIgnored var currentVolume: Float?
    @ObservationIgnored private var offlineProgressHandler: (@MainActor (Double, Double) async throws -> Void)?
    @ObservationIgnored var tornDown = false
    @ObservationIgnored var burnSwitchGeneration = 0
    @ObservationIgnored var isBurnSwitchInFlight = false

    public init(
        player: any PlaybackPlayer,
        service: (any PlaybackService)? = nil,
        recordsProgress: Bool = true,
        clientSessionId: String = UUID().uuidString
    ) {
        self.player = player
        self.audio = PlaybackAudioController(player: player)
        self.service = service
        self.recordsProgress = recordsProgress
        self.clientSessionId = clientSessionId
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
        if !tornDown, source != nil, position > 0 {
            _ = recordProgress(final: true)
        }
        let release = detach()
        resetForLoad(itemId: itemId)
        await release?.value
    }

    public func cleanup(endSession: Bool) async {
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        await detach(endSession: endSession)?.value
    }

    /// Invalidate before any suspension. A previous DELETE or seek can then
    /// finish without clearing the replacement's state.
    func detach(endSession: Bool = true) -> Task<Void, Never>? {
        sourceGeneration += 1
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
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        let final = position > 0 ? recordProgress(final: true) : nil
        let release = detach()
        guard let final else { return release }
        return Task {
            await final.value
            await release?.value
        }
    }

    public func presentResumePrompt(position: Double, duration: Double) {
        self.duration = max(duration, 0)
        self.position = max(position, 0)
        isBuffering = false
    }

    private func resetForLoad(itemId: String) {
        tornDown = false
        interrupted = false
        didReachEnd = false
        progressRecorder.reset()
        self.itemId = itemId
        source = nil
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
        offlineProgressHandler = nil
        requestedBurnSubtitleTrackId = nil
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        resetQualityControls()
        transition(.beginLoading)
    }

    private func resetQualityControls() {
        availableQualityCaps = []
        selectedQualityCap = nil
    }

    private func updateQualityCaps(for session: HlsSession) {
        let caps = PlaybackQualityCap.verifiedCaps(forActiveTiers: session.activeTiers)
        availableQualityCaps = caps
        if caps.count <= 1 || selectedQualityCap.map({ !caps.contains($0) }) == true {
            selectedQualityCap = nil
        }
    }

    private func applyQualityPreference() {
        guard player.supportsPlaybackQualityPreference else { return }
        player.applyPlaybackQualityPreference(source?.kind == .hls ? selectedQualityCap : nil)
    }

    // MARK: - Starting sources

    private func beginSource() -> Int {
        _ = detach()
        didReachEnd = false
        isBuffering = true
        transition(.loading)
        return sourceGeneration
    }

    func isCurrent(_ generation: Int) -> Bool {
        generation == sourceGeneration && !tornDown && !Task.isCancelled
    }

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
        guard !tornDown, !Task.isCancelled, self.itemId == itemId else { return }
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        _ = beginSource()
        resetQualityControls()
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
            pendingSeekThreshold: 0
        )
    }

    public func startHls(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?
    ) async throws {
        try await startHls(itemId: itemId, resume: resume, knownDuration: knownDuration, volume: volume, subtitleTrackId: nil)
    }

    public func startHls(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?,
        subtitleTrackId: String?
    ) async throws {
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        try await loadHls(
            itemId: itemId,
            resume: resume,
            knownDuration: knownDuration,
            volume: volume,
            subtitleTrackId: subtitleTrackId
        )
    }

    func loadHls(
        itemId: String,
        resume: Double,
        knownDuration: Double,
        volume: Float?,
        subtitleTrackId: String?
    ) async throws {
        guard let service else {
            throw MarinerError.invalidServerAddress
        }
        guard !tornDown, !Task.isCancelled, self.itemId == itemId else { return }
        let generation = beginSource()
        availableQualityCaps = []
        // A shared session may be returned again before the previous reader's
        // DELETE completes. Never reuse that registration for its replacement.
        let reader = PlaybackHLSReader(service: service, clientId: clientSessionId)
        clientSessionId = UUID().uuidString
        self.reader = reader
        let session: HlsSession
        let url: URL
        let requestedBurn = subtitleTrackId?.trimmedNonEmpty
        do {
            session = try await reader.start(
                itemId: itemId,
                resume: resume,
                subtitleTrackId: requestedBurn
            )
            guard isCurrent(generation) else { throw CancellationError() }
            updateQualityCaps(for: session)
            currentSessionId = session.sessionId
            duration = max(session.durationSeconds > 0 ? session.durationSeconds : knownDuration, 0)
            position = clampedPosition(resume)
            windowStart = session.startSeconds
            try await service.waitForPlaylist(path: session.masterPlaylistUrl)
            guard isCurrent(generation) else { throw CancellationError() }
            guard let resolved = service.resolvedURL(forPath: session.masterPlaylistUrl) else {
                throw MarinerError.invalidServerAddress
            }
            url = resolved
        } catch {
            if sourceGeneration == generation {
                self.reader = nil
                currentSessionId = nil
                availableQualityCaps = []
            }
            await reader.release()?.value
            guard isCurrent(generation) else { return }
            throw error
        }
        requestedBurnSubtitleTrackId = requestedBurn
        let source = PlaybackSource.hls(
            url: url,
            session: session,
            knownDuration: knownDuration
        )
        install(
            source: source,
            volume: volume,
            pendingSeekContent: nil,
            pendingSeekThreshold: 0
        )
    }

    public func startOffline(
        url: URL,
        volume: Float?,
        resume: Double = 0,
        knownDuration: Double = 0,
        saveProgress: (@MainActor (Double, Double) async throws -> Void)? = nil
    ) async {
        guard !tornDown, !Task.isCancelled else { return }
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        let generation = beginSource()
        resetQualityControls()
        let loadedDuration = await player.assetDurationSeconds(for: url)
        guard isCurrent(generation) else { return }
        if let loadedDuration, loadedDuration.isFinite, loadedDuration > 0 {
            duration = loadedDuration
        } else {
            duration = max(knownDuration.isFinite ? knownDuration : 0, 0)
        }
        position = clampedPosition(resume)
        windowStart = 0
        currentSessionId = nil
        offlineProgressHandler = saveProgress
        let source = PlaybackSource.offline(url: url, contentDuration: duration)
        install(
            source: source,
            volume: volume,
            pendingSeekContent: position > 0 ? position : nil,
            pendingSeekThreshold: 0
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
        guard !tornDown, !Task.isCancelled, phase != .ended else { return }
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
        let generation = beginSource()
        resetQualityControls()
        currentSessionId = session.sessionId
        windowStart = session.sessionStartSeconds
        self.duration = max(duration, 0)
        position = max(transport.positionSeconds, 0)
        pendingSeekContentSeconds = transport.positionSeconds
        pendingSeekThreshold = 0.25
        shouldPlayWhenReady = transport.playing
        let path = "/api/v1/hls/\(session.sessionId)/master.m3u8"
        do {
            try await service.waitForPlaylist(path: path)
        } catch {
            guard isCurrent(generation) else { return }
            currentSessionId = nil
            throw error
        }
        guard isCurrent(generation) else { return }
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
            pendingSeekThreshold: 0.25
        )
    }

    private func install(
        source: PlaybackSource,
        volume: Float?,
        pendingSeekContent: Double?,
        pendingSeekThreshold: Double
    ) {
        self.source = source
        windowStart = source.windowStart
        duration = max(source.contentDuration, 0)
        if source.kind != .offline { offlineProgressHandler = nil }
        if let sessionId = source.sessionId {
            currentSessionId = sessionId
        }
        pendingSeekContentSeconds = pendingSeekContent ?? 0
        self.pendingSeekThreshold = pendingSeekThreshold
        if source.kind == .party || !player.supportsPlaybackRate {
            playbackRate = 1
        }
        if let volume {
            currentVolume = volume
            player.setVolume(volume)
        }
        let request = source.kind == .offline ? nil : service?.mediaRequest(for: source.url)
        isBuffering = true
        transition(.loading)
        let generation = sourceGeneration
        player.eventHandler = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.isCurrent(generation) else { return }
                await self.handle(event)
            }
        }
        player.install(url: request?.url ?? source.url, headers: request?.headers ?? [:])
        applyQualityPreference()
        if player.supportsPlaybackRate {
            player.setPlaybackRate(playbackRate)
        }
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
            await player.seek(toSeconds: target)
            guard isCurrent(generation), phase.failureMessage == nil, !didReachEnd else { return }
            initialSeekInFlight = false
            // A newer room snapshot may have arrived while AVPlayer sought.
            let latest = timebase.playerTime(forContentSeconds: pendingSeekContentSeconds)
            if abs(latest - target) > pendingSeekThreshold {
                player.seekNow(toSeconds: latest)
            }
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
        guard !tornDown, !initialSeekInFlight, pendingSeekContentSeconds == 0,
              playerSeconds.isFinite else { return }
        position = timebase.contentTime(fromPlayerSeconds: playerSeconds)
        if isBuffering { isBuffering = false }
        transition(.itemReady)
        onPresentationChanged?()
        await recordProgress(final: false)?.value
    }

    private func failPlayback(message: String?) {
        isPlaying = false
        isBuffering = false
        transition(.fail(message ?? strings.player.playbackFailed))
    }

    private func playbackEnded() async {
        guard !tornDown else { return }
        didReachEnd = true
        shouldPlayWhenReady = false
        isPlaying = false
        isBuffering = false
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
        shouldPlayWhenReady = true
        guard phase == .ready, !interrupted else { return }
        if duration > 0, position >= duration - 0.5 {
            player.seekNow(toSeconds: 0)
            position = 0
            onPresentationChanged?()
        }
        player.play()
    }

    public func pause() {
        shouldPlayWhenReady = false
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
        player.pause()
        isPlaying = false
        onPresentationChanged?()
    }

    public func endInterruption(shouldResume: Bool) {
        guard interrupted else { return }
        interrupted = false
        guard shouldResume else {
            shouldPlayWhenReady = false
            return
        }
        if shouldPlayWhenReady, phase == .ready, player.hasItem {
            player.play()
        }
    }

    public func setLocalPlayback(_ play: Bool) {
        guard !tornDown, phase == .ready || phase == .loading else { return }
        shouldPlayWhenReady = play
        guard !interrupted, phase == .ready else { return }
        if play {
            didReachEnd = false
            player.play()
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
        onPresentationChanged?()
    }

    public func setAuthoritativePosition(_ seconds: Double, playing: Bool? = nil) {
        guard !tornDown, phase != .ended, seconds.isFinite else { return }
        position = max(0, seconds)
        if phase == .loading {
            pendingSeekContentSeconds = position
        }
        if let playing {
            shouldPlayWhenReady = playing
        }
        onPresentationChanged?()
    }

    public func seekPlayer(toPlayerSeconds seconds: Double) async {
        guard !tornDown, !Task.isCancelled, player.hasItem, seconds.isFinite else { return }
        await player.seek(toSeconds: seconds)
    }

    public func seek(toContentSeconds target: Double) async {
        guard target.isFinite, player.hasItem, !tornDown, !Task.isCancelled else { return }
        didReachEnd = false
        let clamped = max(0, min(duration > 0 ? duration : target, target))
        if initialSeekInFlight {
            pendingSeekContentSeconds = clamped
            position = clamped
            onPresentationChanged?()
            return
        }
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
        burnSwitchGeneration += 1
        isBurnSwitchInFlight = false
        requestedBurnSubtitleTrackId = nil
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

    private func clampedPosition(_ target: Double) -> Double {
        let nonnegative = max(0, target.isFinite ? target : 0)
        guard duration > 0 else { return nonnegative }
        return min(nonnegative, duration)
    }

    func transition(_ event: PlaybackPhaseEvent) {
        machine.apply(event)
        phase = machine.phase
        authExpired = machine.authExpired
    }
}
