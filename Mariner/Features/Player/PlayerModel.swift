import AVFoundation
import Foundation
import MarinerKit
import Observation

/// Owns one solo playback session: item/plan fetch, resume prompt, AVPlayer
/// engine, subtitles, markers, trickplay and next-up. UI observes it and calls
/// the commands; shared session/state behavior lives in `PlaybackEngine`.
@MainActor
@Observable
final class PlayerModel {
    enum Phase: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
        case unavailable(String)
    }

    /// Immutable chapter view for one render: sorted markers, active index and
    /// the item generation that produced them.
    struct ChapterState: Equatable {
        let itemID: String
        let generation: Int
        let chapters: [MediaMarker]
        let activeIndex: Int
    }

    /// Selection context captured when a subtitle control is tapped. A
    /// deferred task from a previous item or load generation is ignored.
    struct SubtitleState: Equatable {
        let itemID: String
        let generation: Int
    }

    enum QualityPresentation: Equatable {
        case direct
        case adaptive
        case offline
    }

    private(set) var item: MediaItem?
    private(set) var plan: PlaybackPlan?
    private(set) var markers: MarkersResponse?
    private(set) var trickplay: TrickplayManifest?
    private var nextUp: MediaItem?
    private var awaitingNextUp = false
    @ObservationIgnored private var nextUpTask: Task<Void, Never>?
    private(set) var nextOffer: NextUpOffer?
    @ObservationIgnored var countdownTask: Task<Void, Never>?
    @ObservationIgnored var nextUpSuspended = false
    private(set) var resumePromptPosition: Double?
    private(set) var didFinish = false
    private(set) var unavailableMessage: String?

    @ObservationIgnored let engine: PlaybackEngine
    @ObservationIgnored private let playbackPlayer: any PlaybackPlayer
    @ObservationIgnored let avPlayer: AVPlayer
    @ObservationIgnored private let serviceOverride: (any PlaybackService)?
    @ObservationIgnored let subtitleSession: PlayerSubtitleSession
    @ObservationIgnored let burnInController: SubtitleBurnInController
    @ObservationIgnored var client: MarinerClient?
    @ObservationIgnored var itemId = ""
    @ObservationIgnored var loadGeneration = 0
    @ObservationIgnored private var extrasTask: Task<Void, Never>?
    @ObservationIgnored let systemIntegration: PlayerSystemIntegration?
    @ObservationIgnored private let extrasPoller = PlayerExtrasPoller()
    @ObservationIgnored private(set) var settings = PlaybackPreferences()
    @ObservationIgnored var primaryAudioLanguage: String?
    private struct OfflineContext {
        let item: MediaItem
        let localURL: URL
        let copy: OfflinePlaybackCopy?
        let store: DownloadsStore?
        let knownDuration: Double
    }

    @ObservationIgnored private var offlineContext: OfflineContext?
    /// True once the current load entered the online path; offline playback
    /// keeps it false so end-of-session refresh stays offline.
    private(set) var usedOnlineService = false
    var isOfflinePlayback: Bool { offlineContext != nil || unavailableMessage != nil }
    @ObservationIgnored var lastSubtitleAudioLanguage: String?
    @ObservationIgnored var hasPublishedSubtitleAudioLanguage = false
    @ObservationIgnored var audioPreferenceRevision = 0
    @ObservationIgnored var audioPreferenceTask: Task<Void, Never>?
    @ObservationIgnored private var pendingStartPlan: PlaybackPlan?
    @ObservationIgnored private var pendingStartClient: MarinerClient?
    @ObservationIgnored private var pendingStartDuration: Double = 0

    var phase: Phase {
        if let unavailableMessage { return .unavailable(unavailableMessage) }
        switch engine.phase {
        case .idle:
            return .idle
        case .loading:
            return .loading
        case .ready, .ended:
            return .ready
        case let .failed(message):
            return .failed(message)
        }
    }

    var position: Double { engine.position }
    var duration: Double { engine.duration }
    var isPlaying: Bool { engine.isPlaying }
    var isBuffering: Bool { engine.isBuffering }
    private(set) var volumePercent: Double = 70
    private(set) var isMuted = false
    private(set) var hasStartedPlayback = false
    var effectiveVolumePercent: Double { isMuted ? 0 : volumePercent }
    var authExpired: Bool { engine.authExpired }
    var chapters: [MediaMarker] { markers?.chapters ?? [] }
    var chapterState: ChapterState {
        ChapterState(
            itemID: itemId,
            generation: loadGeneration,
            chapters: chapters,
            activeIndex: markers?.activeChapterIndex(at: position) ?? -1
        )
    }
    var playbackRate: Double { engine.playbackRate }
    var supportsPlaybackRate: Bool { engine.supportsPlaybackRate }
    var availableQualityCaps: [PlaybackQualityCap] { engine.availableQualityCaps }
    var selectedQualityCap: PlaybackQualityCap? { engine.selectedQualityCap }
    var supportsQualityControls: Bool { engine.supportsQualityControls }
    var qualityPresentation: QualityPresentation {
        switch engine.sourceKind {
        case .direct:
            return .direct
        case .offline:
            return .offline
        case .hls, .party:
            return .adaptive
        case nil:
            return isOfflinePlayback ? .offline : .adaptive
        }
    }

    convenience init() {
        let player = AVPlaybackPlayer(includesFailureDetails: false)
        self.init(
            player: player,
            serviceOverride: nil,
            systemIntegration: PlayerSystemIntegration(),
            avPlayer: player.avPlayer
        )
    }

    init(
        player: any PlaybackPlayer,
        serviceOverride: (any PlaybackService)? = nil,
        systemIntegration: PlayerSystemIntegration? = nil,
        avPlayer: AVPlayer? = nil
    ) {
        let engine = PlaybackEngine(
            player: player,
            service: nil,
            recordsProgress: true,
            fallsBackToHLSOnDirectFailure: true
        )
        let subtitles = PlayerSubtitleSession()
        playbackPlayer = player
        self.serviceOverride = serviceOverride
        self.systemIntegration = systemIntegration
        self.avPlayer = avPlayer ?? (player as? AVPlaybackPlayer)?.avPlayer ?? AVPlayer()
        self.engine = engine
        subtitleSession = subtitles
        burnInController = SubtitleBurnInController(engine: engine, session: subtitles)
        engine.onPlaybackEnded = { [weak self] in
            self?.playbackEnded()
        }
        engine.onPresentationChanged = { [weak self] in
            self?.presentationChanged()
        }
        engine.onAudioSelectionChanged = { [weak self] in
            self?.audioSelectionChanged()
        }
        subtitles.onUnauthorized = { [weak self] in
            self?.engine.markAuthExpired()
        }
    }

    // MARK: - Lifecycle

    func load(itemId: String, client: MarinerClient) async {
        guard let generation = await prepare(itemId: itemId) else { return }
        usedOnlineService = true
        engine.configure(service: serviceOverride ?? ClientPlaybackService(client: client))
        self.client = client

        do {
            async let itemTask = client.item(id: itemId)
            async let techTask = client.technicalInfo(itemId: itemId)
            async let stateTask = client.playbackState(itemId: itemId)
            async let preferencesTask: PreferencesResponse? = try? await client.preferences()
            let loadedItem = try await itemTask
            let technical = try await techTask
            let savedState = try await stateTask
            let preferencesResponse = await preferencesTask
            guard isCurrent(generation) else { return }
            settings = PlaybackPreferences(
                response: preferencesResponse ?? PreferencesResponse(preferences: [])
            )
            volumePercent = Double(settings.defaultVolume)
            applyVolume()
            primaryAudioLanguage = technical.primaryAudioLanguage
            item = loadedItem
            configureSystemIntegration()
            let plan = PlaybackPlanner.plan(for: technical)
            self.plan = plan
            let knownDuration = technical.summary?.durationSeconds ?? loadedItem.durationSeconds ?? 0
            let decision = PlaybackResumePlanner.decide(
                savedState: savedState,
                mediaItemId: itemId,
                knownDuration: knownDuration,
                preferences: settings
            )
            if let prompt = decision.promptPosition {
                resumePromptPosition = prompt
                pendingStartPlan = plan
                pendingStartClient = client
                pendingStartDuration = knownDuration
                engine.presentResumePrompt(
                    position: decision.startPosition,
                    duration: knownDuration
                )
                return
            }
            try await engine.start(
                plan: plan,
                itemId: itemId,
                resume: decision.startPosition,
                knownDuration: knownDuration,
                volume: nil
            )
            guard isCurrent(generation) else { return }
            subtitleSession.allowsImageBurnInSelection = engine.sourceKind == .hls
            startExtras(itemId: itemId, client: client)
        } catch is CancellationError {
            // The view went away mid-load; teardown owns cleanup.
        } catch {
            guard isCurrent(generation) else { return }
            engine.fail(error)
        }
    }

    func isCurrent(_ generation: Int) -> Bool {
        generation == loadGeneration && !engine.isTornDown && !Task.isCancelled
    }

    private func prepare(itemId: String) async -> Int? {
        guard !Task.isCancelled, !engine.isTornDown else { return nil }
        loadGeneration += 1
        let generation = loadGeneration
        cancelExtras()
        cancelAudioPreferenceTask()
        burnInController.reset()
        subtitleSession.reset(itemID: itemId)
        primaryAudioLanguage = nil
        lastSubtitleAudioLanguage = nil
        hasPublishedSubtitleAudioLanguage = false
        systemIntegration?.stop()
        item = nil
        plan = nil
        markers = nil
        trickplay = nil
        nextUp = nil
        clearOffer()
        resumePromptPosition = nil
        didFinish = false
        unavailableMessage = nil
        volumePercent = 70
        isMuted = false
        applyVolume()
        hasStartedPlayback = false
        pendingStartPlan = nil
        pendingStartClient = nil
        pendingStartDuration = 0
        offlineContext = nil
        await engine.prepareForLoad(itemId: itemId)
        guard isCurrent(generation) else { return nil }
        // Keep the previous service only long enough for prepareForLoad to
        // persist an online session's final position. Each load installs the
        // service it actually needs (none for local playback).
        engine.clearService()
        self.client = nil
        self.itemId = itemId
        return generation
    }

    func resumeFromPrompt() async {
        await startPending(resume: resumePromptPosition ?? 0)
    }

    func restartFromPrompt() async {
        await startPending(resume: 0)
    }

    private func startPending(resume: Double) async {
        let generation = loadGeneration
        guard resumePromptPosition != nil, !engine.isTornDown else { return }
        if let context = offlineContext {
            resumePromptPosition = nil
            if let copy = context.copy, let store = context.store {
                guard let current = store.currentPlayableLocalCopy(matching: copy) else {
                    showOfflineUnavailable()
                    return
                }
                let refreshed = OfflineContext(
                    item: context.item,
                    localURL: current.url,
                    copy: current,
                    store: store,
                    knownDuration: context.knownDuration
                )
                offlineContext = refreshed
                await startOfflinePlayback(context: refreshed, resume: resume)
            } else {
                await startOfflinePlayback(context: context, resume: resume)
            }
            return
        }
        guard let plan = pendingStartPlan, let client = pendingStartClient else { return }
        let knownDuration = pendingStartDuration
        resumePromptPosition = nil
        pendingStartPlan = nil
        pendingStartClient = nil
        pendingStartDuration = 0
        do {
            try await engine.start(
                plan: plan,
                itemId: itemId,
                resume: resume,
                knownDuration: knownDuration,
                volume: nil
            )
            guard isCurrent(generation) else { return }
            subtitleSession.allowsImageBurnInSelection = engine.sourceKind == .hls
            startExtras(itemId: itemId, client: client)
        } catch is CancellationError {
            // View went away while starting.
        } catch {
            guard isCurrent(generation) else { return }
            engine.fail(error)
        }
    }

    func retry(client: MarinerClient) async {
        guard !engine.isTornDown, unavailableMessage == nil else { return }
        if let context = offlineContext {
            if let copy = context.copy, let store = context.store {
                guard let current = store.currentPlayableLocalCopy(matching: copy) else {
                    showOfflineUnavailable()
                    return
                }
                await loadOffline(
                    item: context.item,
                    localURL: current.url,
                    copy: current,
                    savedState: store.localResume(for: current),
                    resumeStore: store
                )
            } else {
                await loadOffline(
                    item: context.item,
                    localURL: context.localURL,
                    savedState: nil,
                    resumeStore: nil
                )
            }
        } else if engine.didFallBackToHLS || plan?.mode == .hls {
            let generation = loadGeneration
            do {
                try await engine.retryWithFreshHLS()
                guard isCurrent(generation) else { return }
                if engine.didFallBackToHLS {
                    plan = PlaybackPlan(mode: .hls, reason: .playbackError)
                }
                subtitleSession.allowsImageBurnInSelection = engine.sourceKind == .hls
                if extrasTask == nil {
                    startExtras(itemId: itemId, client: client)
                }
            } catch is CancellationError {
                // View went away while retrying.
            } catch {
                guard isCurrent(generation) else { return }
                engine.fail(error)
            }
        } else {
            await load(itemId: itemId, client: client)
        }
    }

    /// Explicit download playback never falls back to the network when its
    /// saved copy is missing; it surfaces localized unavailability instead.
    @discardableResult
    func loadOffline(itemId: String, downloadID: String, localURL: URL?, downloads: DownloadsStore)
        async -> Bool {
        guard !Task.isCancelled, !engine.isTornDown else { return false }
        await downloads.validatePlaybackIfNeeded(for: itemId, downloadID: downloadID)
        guard !Task.isCancelled, !engine.isTornDown, !downloads.isInvalidated,
              let copy = downloads.playableLocalCopy(for: itemId, downloadID: downloadID),
              copy.url == localURL
        else {
            if !Task.isCancelled, !engine.isTornDown { showOfflineUnavailable() }
            return false
        }
        let offlineItem = MediaItem(id: itemId, libraryId: "downloads", title: copy.title, favorited: false)
        await loadOffline(
            item: offlineItem,
            localURL: copy.url,
            copy: copy,
            savedState: copy.resume,
            resumeStore: downloads
        )
        return unavailableMessage == nil
    }

    /// Plays a locally saved copy without touching the network. The engine has
    /// no service and no client is retained, so observers, ticks, dismissal and
    /// retries stay on the local file. Saved local resume state uses the
    /// default ask preferences because offline playback makes no preferences
    /// request, and the shared planner prompt.
    func loadOffline(
        item: MediaItem,
        localURL: URL,
        copy: OfflinePlaybackCopy? = nil,
        savedState: PlaybackState? = nil,
        resumeStore: DownloadsStore? = nil
    ) async {
        guard await prepare(itemId: item.id) != nil else { return }
        usedOnlineService = false
        settings = PlaybackPreferences()
        volumePercent = Double(settings.defaultVolume)
        applyVolume()
        let resolvedCopy: OfflinePlaybackCopy?
        if let copy, let resumeStore {
            guard let current = resumeStore.currentPlayableLocalCopy(matching: copy) else {
                showOfflineUnavailable()
                return
            }
            resolvedCopy = current
        } else {
            resolvedCopy = copy
        }
        let resolvedState: PlaybackState?
        if let resolvedCopy, let resumeStore {
            resolvedState = resumeStore.localResume(for: resolvedCopy)
        } else {
            resolvedState = savedState
        }
        let validState = resolvedState?.mediaItemId == item.id ? resolvedState : nil
        let savedDuration = validState.flatMap {
            $0.durationSeconds.isFinite && $0.durationSeconds > 0 ? $0.durationSeconds : nil
        } ?? 0
        let itemDuration = item.durationSeconds.flatMap {
            $0.isFinite && $0 > 0 ? $0 : nil
        } ?? 0
        let context = OfflineContext(
            item: item,
            localURL: resolvedCopy?.url ?? localURL,
            copy: resolvedCopy,
            store: resumeStore,
            knownDuration: max(savedDuration, itemDuration)
        )
        offlineContext = context
        self.item = item
        subtitleSession.allowsImageBurnInSelection = false
        configureSystemIntegration()
        let decision = PlaybackResumePlanner.decide(
            savedState: validState,
            mediaItemId: item.id,
            knownDuration: context.knownDuration,
            preferences: settings
        )
        if let prompt = decision.promptPosition {
            resumePromptPosition = prompt
            engine.presentResumePrompt(
                position: decision.startPosition,
                duration: context.knownDuration
            )
            return
        }
        await startOfflinePlayback(context: context, resume: decision.startPosition)
    }

    private func startOfflinePlayback(context: OfflineContext, resume: Double) async {
        await engine.startOffline(
            url: context.localURL,
            volume: nil,
            resume: resume,
            knownDuration: context.knownDuration,
            saveProgress: offlineProgressHandler(context: context)
        )
    }

    private func offlineProgressHandler(
        context: OfflineContext
    ) -> (@MainActor (Double, Double) async throws -> Void)? {
        guard let copy = context.copy, let store = context.store else { return nil }
        return { position, duration in
            _ = await store.saveLocalResume(for: copy, position: position, duration: duration)
        }
    }

    private func showOfflineUnavailable() {
        loadGeneration += 1
        clearOffer()
        cancelExtras()
        cancelAudioPreferenceTask()
        burnInController.reset()
        subtitleSession.reset(itemID: nil)
        primaryAudioLanguage = nil
        lastSubtitleAudioLanguage = nil
        hasPublishedSubtitleAudioLanguage = false
        _ = engine.tearDown()
        usedOnlineService = false
        systemIntegration?.stop()
        engine.clearService()
        client = nil
        item = nil
        plan = nil
        markers = nil
        trickplay = nil
        nextUp = nil
        resumePromptPosition = nil
        didFinish = false
        hasStartedPlayback = false
        pendingStartPlan = nil
        pendingStartClient = nil
        pendingStartDuration = 0
        offlineContext = nil
        itemId = ""
        unavailableMessage = strings.player.offlineCopyUnavailable
    }

    /// Stops playback immediately and saves the final position, then releases
    /// any server HLS session. Safe to call from `onDisappear`.
    @discardableResult
    func tearDown() -> Task<Void, Never>? {
        guard !engine.isTornDown else { return nil }
        loadGeneration += 1
        clearOffer()
        cancelExtras()
        cancelAudioPreferenceTask()
        burnInController.reset()
        subtitleSession.reset(itemID: nil)
        primaryAudioLanguage = nil
        lastSubtitleAudioLanguage = nil
        hasPublishedSubtitleAudioLanguage = false
        let task = engine.tearDown()
        engine.clearService()
        client = nil
        offlineContext = nil
        pendingStartPlan = nil
        pendingStartClient = nil
        pendingStartDuration = 0
        systemIntegration?.stop()
        return task
    }

    // MARK: - Local volume

    /// Sets the local player volume in preference percent units (0...100) on
    /// the existing playback player so it survives direct/HLS fallback and HLS
    /// window restarts without extra requests. Volume stays device-local.
    func setVolumePercent(_ percent: Double) {
        let clamped = min(100, max(0, percent.isFinite ? percent : 0))
        volumePercent = clamped
        isMuted = false
        applyVolume()
    }

    func adjustVolume(by delta: Double) {
        setVolumePercent(volumePercent + delta)
    }

    func toggleMute() {
        isMuted.toggle()
        applyVolume()
    }

    private func applyVolume() {
        playbackPlayer.setVolume(Float((isMuted ? 0 : volumePercent) / 100))
    }

    // MARK: - Transport

    /// Single marker publication point for extras loading and polling.
    func updateMarkers(_ response: MarkersResponse) {
        markers = response
    }

    private func clearOffer() {
        countdownTask?.cancel()
        countdownTask = nil
        nextOffer?.dismiss()
        nextOffer = nil
    }

    func dismissNextUp(_ offer: NextUpOffer) {
        guard nextOffer === offer else { return }
        clearOffer()
    }

    func playNext(_ offer: NextUpOffer) async {
        guard nextOffer === offer, !isOfflinePlayback, !engine.isTornDown,
              !nextUpSuspended, !authExpired, !Task.isCancelled, phase == .ready,
              let client else { return }
        await load(itemId: offer.item.id, client: client)
    }

    func setAutoplay(_ enabled: Bool, for offer: NextUpOffer) {
        guard nextOffer === offer, !offer.isSaving, let client else { return }
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            await offer.setAutoplay(enabled, client: client)
            guard let self, self.nextOffer === offer, !Task.isCancelled else { return }
            if offer.authExpired { self.engine.markAuthExpired() }
            self.settings.autoplayNext = offer.autoplay
            if !self.nextUpSuspended {
                self.startCountdown(for: offer)
            }
        }
    }

    func startCountdown(for offer: NextUpOffer) {
        guard !nextUpSuspended, offer.remaining != nil else { return }
        countdownTask = Task { [weak self] in
            guard await offer.countDown(), let self, self.nextOffer === offer,
                  !self.nextUpSuspended, !Task.isCancelled else { return }
            // Preparing the next episode cancels outstanding timers, not this load.
            self.countdownTask = nil
            await self.playNext(offer)
        }
    }

    // MARK: - Callbacks

    private func playbackEnded() {
        guard !didFinish else { return }
        didFinish = true
        resolveFinish()
    }

    private func resolveFinish() {
        guard didFinish, !awaitingNextUp else { return }
        if !isOfflinePlayback, let nextUp {
            let offer = NextUpOffer(item: nextUp, preferences: settings)
            nextOffer = offer
            if !nextUpSuspended {
                startCountdown(for: offer)
            }
        }
    }

    var finishShouldDismiss: Bool {
        guard didFinish, !awaitingNextUp, nextUp == nil, !authExpired else { return false }
        return settings.onFinish == "home" || settings.onFinish == "details"
    }

    private func presentationChanged() {
        if engine.didFallBackToHLS, plan?.mode == .direct {
            plan = PlaybackPlan(mode: .hls, reason: .playbackError)
        }
        if !isBuffering, isPlaying || position > 0 {
            hasStartedPlayback = true
        }
        subtitleSession.allowsImageBurnInSelection = engine.sourceKind == .hls
        if didFinish, isPlaying || position < duration {
            clearOffer()
            didFinish = false
        }
        updateActiveSubtitle()
        updateSystemNowPlaying()
    }

    // MARK: - Extras

    private func startExtras(itemId: String, client: MarinerClient) {
        extrasTask?.cancel()
        let generation = loadGeneration
        nextUpTask?.cancel()
        awaitingNextUp = true
        nextUpTask = Task { [weak self] in
            await self?.loadNextUp(itemId: itemId, client: client, generation: generation)
        }
        extrasTask = Task { [weak self] in
            await self?.loadExtras(itemId: itemId, client: client, generation: generation)
        }
    }

    private func cancelExtras() {
        nextUpTask?.cancel()
        nextUpTask = nil
        awaitingNextUp = false
        extrasTask?.cancel()
        extrasTask = nil
        extrasPoller.cancel()
    }

    private func loadExtras(itemId: String, client: MarinerClient, generation: Int) async {
        guard !Task.isCancelled else { return }
        let subtitleOutcome = await subtitleSession.loadTracks(
            itemId: itemId,
            using: client,
            preference: subtitlePreference
        )
        guard isCurrent(generation) else { return }
        if subtitleOutcome == .unauthorized || subtitleOutcome == .stale {
            return
        }

        guard !Task.isCancelled else { return }
        do {
            let response = try await client.markers(itemId: itemId)
            guard isCurrent(generation) else { return }
            updateMarkers(response)
            if response.isAnalysisPending {
                extrasPoller.startMarkerPolling(
                    itemId: itemId,
                    client: client,
                    onMarkers: { [weak self] updated in
                        guard let self, self.isCurrent(generation) else { return }
                        self.updateMarkers(updated)
                    },
                    onUnauthorized: { [weak self] in
                        guard let self, self.isCurrent(generation) else { return }
                        self.engine.markAuthExpired()
                    }
                )
            }
        } catch MarinerError.unauthorized {
            guard isCurrent(generation) else { return }
            engine.markAuthExpired()
            return
        } catch {
            // Markers are optional (503 when not configured).
        }

        guard !Task.isCancelled else { return }
        do {
            if let manifest = try await client.trickplayManifest(itemId: itemId) {
                guard isCurrent(generation) else { return }
                trickplay = manifest
            } else if isCurrent(generation) {
                extrasPoller.startTrickplayPolling(
                    itemId: itemId,
                    client: client,
                    onManifest: { [weak self] manifest in
                        guard let self, self.isCurrent(generation) else { return }
                        self.trickplay = manifest
                    },
                    onUnauthorized: { [weak self] in
                        guard let self, self.isCurrent(generation) else { return }
                        self.engine.markAuthExpired()
                    }
                )
            }
        } catch MarinerError.unauthorized {
            guard isCurrent(generation) else { return }
            engine.markAuthExpired()
            return
        } catch {
            // Trickplay is optional.
        }
    }

    private func loadNextUp(itemId: String, client: MarinerClient, generation: Int) async {
        guard isCurrent(generation) else { return }
        do {
            if let next = try await client.nextUp(itemId: itemId),
               next.id != itemId, next.id.trimmedNonEmpty != nil,
               next.missingSince == nil, next.albumId == nil {
                guard isCurrent(generation) else { return }
                nextUp = next
            }
        } catch MarinerError.unauthorized {
            guard isCurrent(generation) else { return }
            engine.markAuthExpired()
        } catch {
            // Next-up is optional.
        }
        guard isCurrent(generation) else { return }
        awaitingNextUp = false
        resolveFinish()
    }

    private func updateActiveSubtitle() {
        subtitleSession.updatePosition(position)
    }
}
