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
    private(set) var nextUp: MediaItem?
    private(set) var nextUpDismissed = false
    private(set) var resumePromptPosition: Double?
    private(set) var didFinish = false

    var subtitleTracks: [SubtitleTrack] { subtitleSession.tracks }
    var selectedSubtitleId: String? { subtitleSession.selectedSubtitleId }
    var activeSubtitleText: String? { subtitleSession.activeSubtitleText }
    var showsForcedWhileOff: Bool { subtitleSession.showsForcedTrackWhileOff }
    var subtitleDiscoveryState: SubtitleDiscoveryState { subtitleSession.discoveryState }
    var subtitleCueLoadState: SubtitleCueLoadState { subtitleSession.cueLoadState }
    var subtitleSyncOffset: Double { subtitleSession.syncOffset }
    var subtitleStyle: SubtitleStyle { subtitleSession.style }
    var subtitleState: SubtitleState { SubtitleState(itemID: itemId, generation: loadGeneration) }

    @ObservationIgnored let engine: PlaybackEngine
    @ObservationIgnored private let playbackPlayer: AVPlaybackPlayer
    @ObservationIgnored let subtitleSession = PlayerSubtitleSession()
    @ObservationIgnored var client: MarinerClient?
    @ObservationIgnored private var itemId = ""
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var extrasTask: Task<Void, Never>?
    @ObservationIgnored let systemIntegration = PlayerSystemIntegration()
    @ObservationIgnored private let extrasPoller = PlayerExtrasPoller()
    @ObservationIgnored private(set) var settings = PlaybackPreferences()
    @ObservationIgnored private var primaryAudioLanguage: String?
    private struct PendingOfflineStart {
        let item: MediaItem
        let url: URL
        let downloadID: String?
        let store: DownloadsStore?
        let knownDuration: Double
    }

    @ObservationIgnored private var offlineItem: MediaItem?
    @ObservationIgnored private var offlineURL: URL?
    @ObservationIgnored private var offlineDownloadID: String?
    @ObservationIgnored private var offlineResumeStore: DownloadsStore?
    @ObservationIgnored private var pendingOfflineStart: PendingOfflineStart?
    var isOfflinePlayback: Bool { offlineURL != nil }
    @ObservationIgnored private var pendingStartPlan: PlaybackPlan?
    @ObservationIgnored private var pendingStartClient: MarinerClient?
    @ObservationIgnored private var pendingStartDuration: Double = 0

    var avPlayer: AVPlayer { playbackPlayer.avPlayer }

    var phase: Phase {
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
        let player = AVPlaybackPlayer()
        let engine = PlaybackEngine(
            player: player,
            service: nil,
            recordsProgress: true
        )
        playbackPlayer = player
        self.engine = engine
        engine.onPlaybackEnded = { [weak self] in
            self?.playbackEnded()
        }
        engine.onPresentationChanged = { [weak self] in
            self?.presentationChanged()
        }
        subtitleSession.onUnauthorized = { [weak self] in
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
        subtitleSession.reset(itemID: itemId)
        primaryAudioLanguage = nil
        systemIntegration.stop()
        item = nil
        plan = nil
        markers = nil
        trickplay = nil
        nextUp = nil
        nextUpDismissed = false
        resumePromptPosition = nil
        didFinish = false
        pendingStartPlan = nil
        pendingStartClient = nil
        pendingStartDuration = 0
        pendingOfflineStart = nil
        offlineItem = nil
        offlineURL = nil
        offlineDownloadID = nil
        offlineResumeStore = nil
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
        if let pending = pendingOfflineStart, !engine.isTornDown {
            resumePromptPosition = nil
            pendingOfflineStart = nil
            await startOfflinePlayback(
                item: pending.item,
                localURL: pending.url,
                downloadID: pending.downloadID,
                resumeStore: pending.store,
                resume: resume,
                knownDuration: pending.knownDuration
            )
            return
        }
        guard let plan = pendingStartPlan, let client = pendingStartClient, !engine.isTornDown else { return }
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
            startExtras(itemId: itemId, client: client)
        } catch is CancellationError {
            // View went away while starting.
        } catch {
            guard isCurrent(generation) else { return }
            engine.fail(error)
        }
    }

    func retry(client: MarinerClient) async {
        guard !engine.isTornDown else { return }
        if let offlineItem, let offlineURL {
            let downloadID = offlineDownloadID
            let store = offlineResumeStore
            let savedState = downloadID.flatMap { store?.localResume(for: $0, itemID: offlineItem.id) }
            await loadOffline(
                item: offlineItem,
                localURL: offlineURL,
                downloadID: downloadID,
                savedState: savedState,
                resumeStore: store
            )
        } else {
            await load(itemId: itemId, client: client)
        }
    }

    /// Plays a locally saved copy without touching the network. The engine has
    /// no service and no client is retained, so observers, ticks, dismissal and
    /// retries stay on the local file. A saved local resume position is applied
    /// to the same prompt and preference rules as online playback.
    func loadOffline(
        item: MediaItem,
        localURL: URL,
        downloadID: String? = nil,
        savedState: PlaybackState? = nil,
        resumeStore: DownloadsStore? = nil
    ) async {
        guard await prepare(itemId: item.id) != nil else { return }
        offlineItem = item
        offlineURL = localURL
        offlineDownloadID = downloadID
        offlineResumeStore = resumeStore
        self.item = item
        configureSystemIntegration()
        let knownDuration = max(savedState?.durationSeconds ?? 0, item.durationSeconds ?? 0)
        let decision = PlaybackResumePlanner.decide(
            savedState: savedState,
            knownDuration: knownDuration,
            preferences: settings
        )
        if let prompt = decision.promptPosition {
            resumePromptPosition = prompt
            pendingOfflineStart = PendingOfflineStart(
                item: item,
                url: localURL,
                downloadID: downloadID,
                store: resumeStore,
                knownDuration: knownDuration
            )
            engine.presentResumePrompt(
                position: decision.startPosition,
                duration: knownDuration
            )
            return
        }
        await startOfflinePlayback(
            item: item,
            localURL: localURL,
            downloadID: downloadID,
            resumeStore: resumeStore,
            resume: decision.startPosition,
            knownDuration: knownDuration
        )
    }

    private func startOfflinePlayback(
        item: MediaItem,
        localURL: URL,
        downloadID: String?,
        resumeStore: DownloadsStore?,
        resume: Double,
        knownDuration: Double
    ) async {
        await engine.startOffline(
            url: localURL,
            volume: Float(settings.defaultVolume) / 100,
            resume: resume,
            knownDuration: knownDuration,
            saveProgress: offlineProgressHandler(
                itemID: item.id,
                downloadID: downloadID,
                store: resumeStore
            )
        )
    }

    private func offlineProgressHandler(
        itemID: String,
        downloadID: String?,
        store: DownloadsStore?
    ) -> (@MainActor (Double, Double) async throws -> Void)? {
        guard let downloadID, let store else { return nil }
        return { position, duration in
            _ = await store.saveLocalResume(
                downloadID: downloadID,
                itemID: itemID,
                position: position,
                duration: duration
            )
        }
    }

    /// Stops playback immediately and saves the final position, then releases
    /// any server HLS session. Safe to call from `onDisappear`.
    func tearDown() {
        guard !engine.isTornDown else { return }
        loadGeneration += 1
        cancelExtras()
        subtitleSession.reset(itemID: nil)
        _ = engine.tearDown()
        systemIntegration.stop()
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

    func dismissNextUp() {
        nextUpDismissed = true
    }

    func playNext(client: MarinerClient) async {
        guard !isOfflinePlayback, !engine.isTornDown, let next = nextUp else { return }
        await load(itemId: next.id, client: client)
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
        _ = await subtitleSession.selectSubtitle(id, using: client)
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
            audioLanguage: primaryAudioLanguage
        )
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
        didFinish = true
        if !isOfflinePlayback, settings.autoplayNext, let next = nextUp, let activeClient = client {
            let generation = loadGeneration
            Task { [weak self] in
                guard let self, self.isCurrent(generation) else { return }
                await self.load(itemId: next.id, client: activeClient)
            }
        }
    }

    private func presentationChanged() {
        updateActiveSubtitle()
        updateSystemNowPlaying()
    }

    // MARK: - Extras

    private func startExtras(itemId: String, client: MarinerClient) {
        extrasTask?.cancel()
        let generation = loadGeneration
        extrasTask = Task { [weak self] in
            await self?.loadExtras(itemId: itemId, client: client, generation: generation)
        }
    }

    private func cancelExtras() {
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

        guard !Task.isCancelled else { return }
        do {
            if let next = try await client.nextUp(itemId: itemId) {
                guard isCurrent(generation) else { return }
                nextUp = next
            }
        } catch MarinerError.unauthorized {
            guard isCurrent(generation) else { return }
            engine.markAuthExpired()
        } catch {
            // Next-up is optional.
        }
    }

    private func updateActiveSubtitle() {
        subtitleSession.updatePosition(position)
    }
}
