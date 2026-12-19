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
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    private(set) var resumePromptPosition: Double?
    private(set) var didFinish = false
    private(set) var unavailableMessage: String?

    var subtitleTracks: [SubtitleTrack] { subtitleSession.tracks }
    var selectedSubtitleId: String? { subtitleSession.selectedSubtitleId }
    var activeSubtitleText: String? { subtitleSession.activeSubtitleText }
    var showsForcedWhileOff: Bool { subtitleSession.showsForcedTrackWhileOff }
    var subtitleDiscoveryState: SubtitleDiscoveryState { subtitleSession.discoveryState }
    var subtitleCueLoadState: SubtitleCueLoadState { subtitleSession.cueLoadState }
    var subtitleSyncOffset: Double { subtitleSession.syncOffset }
    var subtitleStyle: SubtitleStyle { subtitleSession.style }
    var subtitleState: SubtitleState { SubtitleState(itemID: itemId, generation: loadGeneration) }
    var audioOptions: [PlaybackAudioOption] { engine.audioOptions }
    var selectedAudioOptionID: String? { engine.selectedAudioOptionID }
    var supportsAudioTrackSelection: Bool { engine.supportsAudioTrackSelection }
    var audioSelectionApplyFailed: Bool { engine.audioSelectionApplyFailed }
    var audioState: PlaybackAudioState { engine.audioState }

    @ObservationIgnored let engine: PlaybackEngine
    @ObservationIgnored private let playbackPlayer: AVPlaybackPlayer
    @ObservationIgnored let subtitleSession: PlayerSubtitleSession
    @ObservationIgnored let burnInController: SubtitleBurnInController
    @ObservationIgnored var client: MarinerClient?
    @ObservationIgnored private var itemId = ""
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var extrasTask: Task<Void, Never>?
    @ObservationIgnored let systemIntegration = PlayerSystemIntegration()
    @ObservationIgnored private let extrasPoller = PlayerExtrasPoller()
    @ObservationIgnored private(set) var settings = PlaybackPreferences()
    @ObservationIgnored private var primaryAudioLanguage: String?
    private struct OfflineContext {
        let item: MediaItem
        let localURL: URL
        let copy: OfflinePlaybackCopy?
        let store: DownloadsStore?
        let knownDuration: Double
    }

    @ObservationIgnored private var offlineContext: OfflineContext?
    var isOfflinePlayback: Bool { offlineContext != nil || unavailableMessage != nil }
    @ObservationIgnored private var lastSubtitleAudioLanguage: String?
    @ObservationIgnored private var hasPublishedSubtitleAudioLanguage = false
    @ObservationIgnored private var audioPreferenceRevision = 0
    @ObservationIgnored private var audioPreferenceTask: Task<Void, Never>?
    @ObservationIgnored private var pendingStartPlan: PlaybackPlan?
    @ObservationIgnored private var pendingStartClient: MarinerClient?
    @ObservationIgnored private var pendingStartDuration: Double = 0

    var avPlayer: AVPlayer { playbackPlayer.avPlayer }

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

    init() {
        let player = AVPlaybackPlayer(includesFailureDetails: false)
        let engine = PlaybackEngine(
            player: player,
            service: nil,
            recordsProgress: true
        )
        let subtitles = PlayerSubtitleSession()
        playbackPlayer = player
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
        engine.configure(service: ClientPlaybackService(client: client))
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
                volume: Float(settings.defaultVolume) / 100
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

    private func isCurrent(_ generation: Int) -> Bool {
        generation == loadGeneration && !engine.isTornDown && !Task.isCancelled
    }

    private func prepare(itemId: String) async -> Int? {
        guard !Task.isCancelled else { return nil }
        loadGeneration += 1
        let generation = loadGeneration
        cancelExtras()
        cancelAudioPreferenceTask()
        burnInController.reset()
        subtitleSession.reset(itemID: itemId)
        primaryAudioLanguage = nil
        lastSubtitleAudioLanguage = nil
        hasPublishedSubtitleAudioLanguage = false
        systemIntegration.stop()
        item = nil
        plan = nil
        markers = nil
        trickplay = nil
        nextUp = nil
        clearOffer()
        resumePromptPosition = nil
        didFinish = false
        unavailableMessage = nil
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
                guard let current = store.currentLocalCopy(matching: copy) else {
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
                volume: Float(settings.defaultVolume) / 100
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
                guard let current = store.currentLocalCopy(matching: copy) else {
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
        } else {
            await load(itemId: itemId, client: client)
        }
    }

    /// Explicit download playback never falls back to the network when its
    /// saved copy is missing; it surfaces localized unavailability instead.
    @discardableResult
    func loadOffline(
        itemId: String,
        downloadID: String,
        localURL: URL?,
        downloads: DownloadsStore
    ) async -> Bool {
        guard let copy = downloads.localPlaybackCopy(for: itemId, downloadID: downloadID),
              copy.url == localURL
        else {
            showOfflineUnavailable()
            return false
        }
        let offlineItem = MediaItem(
            id: itemId,
            libraryId: "downloads",
            title: copy.title,
            favorited: false
        )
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
        settings = PlaybackPreferences()
        let resolvedCopy: OfflinePlaybackCopy?
        if let copy, let resumeStore {
            guard let current = resumeStore.currentLocalCopy(matching: copy) else {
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
            volume: Float(settings.defaultVolume) / 100,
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
        systemIntegration.stop()
        engine.clearService()
        client = nil
        item = nil
        plan = nil
        markers = nil
        trickplay = nil
        nextUp = nil
        resumePromptPosition = nil
        didFinish = false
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
        systemIntegration.stop()
        return task
    }

    // MARK: - Transport

    func togglePlayback() {
        engine.togglePlayback()
    }

    func skip(by seconds: Double) async {
        await seek(to: position + seconds)
    }

    func skipMarker(_ marker: MediaMarker) async {
        guard let end = marker.endSeconds else { return }
        await seek(to: end)
    }

    /// Jumps to a chapter's start through the engine's content timeline, so
    /// HLS window restarts and rate preservation stay in one place. Chapter
    /// ends are never used or inferred for seeking. A selection captured for
    /// an earlier item or load generation (for example after autoplay advances)
    /// is ignored instead of seeking the replacement item.
    func selectChapter(_ chapter: MediaMarker, state: ChapterState) async {
        guard isCurrent(state.generation),
              state.itemID == itemId,
              chapters.contains(chapter)
        else { return }
        await seek(to: chapter.startSeconds)
    }

    /// Single marker publication point for extras loading and polling.
    func updateMarkers(_ response: MarkersResponse) {
        markers = response
    }

    @discardableResult
    func setPlaybackRate(_ rate: Double) -> Bool {
        engine.setPlaybackRate(rate)
    }

    @discardableResult
    func setQualityCap(_ cap: PlaybackQualityCap?) -> Bool {
        engine.setQualityCap(cap)
    }

    private func clearOffer() {
        countdownTask?.cancel()
        countdownTask = nil
        nextOffer?.dismiss()
        nextOffer = nil
    }

    /// Applies a native audible option for direct or local offline playback.
    /// The captured menu state rejects actions from an earlier item or option
    /// load before they reach AVFoundation, and failures remain observable.
    @discardableResult
    func selectAudioOption(
        _ id: String,
        state: PlaybackAudioState
    ) -> PlaybackAudioSelectionResult {
        engine.selectAudioOption(id, state: state)
    }

    func dismissNextUp(_ offer: NextUpOffer) {
        guard nextOffer === offer else { return }
        clearOffer()
    }

    func playNext(_ offer: NextUpOffer) async {
        guard nextOffer === offer, !isOfflinePlayback, !engine.isTornDown,
              !authExpired, !Task.isCancelled, phase == .ready, let client else { return }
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
            self.startCountdown(for: offer)
        }
    }

    private func startCountdown(for offer: NextUpOffer) {
        guard offer.remaining != nil else { return }
        countdownTask = Task { [weak self] in
            guard await offer.countDown(), let self, self.nextOffer === offer else { return }
            // Preparing the next episode cancels outstanding timers, not this load.
            self.countdownTask = nil
            await self.playNext(offer)
        }
    }

    func selectSubtitle(
        _ id: String?,
        client: MarinerClient,
        state: SubtitleState? = nil
    ) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await burnInController.selectSubtitle(id, itemID: itemId, using: client)
    }

    var canBurnInImageSubtitles: Bool {
        engine.sourceKind == .hls && !isOfflinePlayback
    }

    var requestedBurnSubtitleTrackId: String? {
        engine.requestedBurnSubtitleTrackId
    }

    var isSubtitleBurnInPending: Bool { burnInController.isPending }

    var pendingBurnSubtitleTrackId: String? { burnInController.pendingBurnTrackId }

    var subtitleBurnFailure: SubtitleBurnInFailure? { burnInController.failure }

    func canSelectSubtitleTrack(_ track: SubtitleTrack) -> Bool {
        if track.servable { return true }
        guard subtitleSession.allowsImageBurnInSelection,
              canBurnInImageSubtitles
        else { return false }
        return SubtitleSelection.isVerifiedBurnableImageTrack(track, itemID: itemId)
    }

    func retrySubtitleBurn(client: MarinerClient, state: SubtitleState? = nil) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await burnInController.retry(itemID: itemId, using: client)
    }

    func revertSubtitleBurn(client: MarinerClient, state: SubtitleState? = nil) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await burnInController.revert(itemID: itemId, using: client)
    }

    /// Retries track discovery or the current subtitle track after its failure.
    func retrySubtitles(client: MarinerClient, state: SubtitleState? = nil) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await subtitleSession.retry(
            using: client,
            preference: subtitlePreference
        )
    }

    func isCurrentSubtitleState(_ state: SubtitleState?) -> Bool {
        guard let state else { return true }
        return state == subtitleState
    }

    private var subtitlePreference: SubtitleSelectionPreference {
        SubtitleSelectionPreference(
            settings: settings,
            audioLanguage: activeAudioLanguage
        )
    }

    /// Prefer the effective AVFoundation option for direct/offline playback.
    /// An effective option with an unknown language stays unknown rather than
    /// falling back to technical track zero; technical metadata only fills in
    /// when AVFoundation exposes no effective option.
    private var activeAudioLanguage: String? {
        PlaybackAudioLanguage.subtitleAudioLanguage(
            effectiveOption: engine.selectedAudioOption,
            technicalPrimary: primaryAudioLanguage
        )
    }

    private func cancelAudioPreferenceTask() {
        audioPreferenceRevision += 1
        audioPreferenceTask?.cancel()
        audioPreferenceTask = nil
    }

    private func audioSelectionChanged() {
        guard !isOfflinePlayback, let client, !engine.isTornDown else { return }
        let language = activeAudioLanguage
        guard !hasPublishedSubtitleAudioLanguage || language != lastSubtitleAudioLanguage else {
            return
        }
        hasPublishedSubtitleAudioLanguage = true
        lastSubtitleAudioLanguage = language
        cancelAudioPreferenceTask()
        let revision = audioPreferenceRevision
        let generation = loadGeneration
        let preference = subtitlePreference
        audioPreferenceTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.isCurrent(generation),
                  self.audioPreferenceRevision == revision,
                  !self.isOfflinePlayback,
                  self.activeAudioLanguage == language
            else { return }
            _ = await self.subtitleSession.updatePreference(preference, using: client)
        }
    }

    @discardableResult
    func setSubtitleSyncOffset(_ seconds: Double) -> Double {
        subtitleSession.setSyncOffset(seconds)
        return subtitleSession.syncOffset
    }

    @discardableResult
    func adjustSubtitleSyncOffset(by delta: Double) -> Double {
        subtitleSession.adjustSyncOffset(by: delta)
        return subtitleSession.syncOffset
    }

    func resetSubtitleSyncOffset() {
        subtitleSession.setSyncOffset(0)
    }

    func setSubtitleStyle(_ style: SubtitleStyle) {
        subtitleSession.setStyle(style)
    }

    func seek(to target: Double) async {
        await engine.seek(toContentSeconds: target)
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
            startCountdown(for: offer)
        }
    }

    var finishShouldDismiss: Bool {
        guard didFinish, !awaitingNextUp, nextUp == nil, !authExpired else { return false }
        return settings.onFinish == "home" || settings.onFinish == "details"
    }

    private func presentationChanged() {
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
