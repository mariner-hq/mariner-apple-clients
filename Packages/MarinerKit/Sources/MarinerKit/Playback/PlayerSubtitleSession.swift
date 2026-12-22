import Foundation
import Observation

/// Network boundary for subtitle discovery and WebVTT text. `MarinerClient`
/// conforms directly; tests inject a fake.
public protocol SubtitleFetching: Sendable {
    func subtitles(itemId: String) async throws -> [SubtitleTrack]
    func subtitleVTT(itemId: String, trackId: String) async throws -> String
}

extension MarinerClient: SubtitleFetching {}

public enum SubtitleLoadOutcome: Sendable, Equatable {
    case loaded
    case unauthorized
    case failed
    case stale
}

public enum SubtitleDiscoveryState: Sendable, Equatable {
    case idle
    case loading
    case loaded
    case failed
}

public enum SubtitleCueLoadState: Sendable, Equatable {
    case idle
    case loading
    case loaded
    case failed
}

/// Owns solo text subtitle selection, async WebVTT loading, session-only sync
/// offset and appearance style. Every request is scoped to an item generation,
/// a discovery token and a selection token, so late responses and stale 401s
/// never mutate a replacement item, a newer discovery or a newer selection.
@MainActor
@Observable
public final class PlayerSubtitleSession {
    public private(set) var tracks: [SubtitleTrack] = []
    public private(set) var selectedSubtitleId: String?
    public private(set) var activeSubtitleText: String?
    public private(set) var syncOffset: Double = 0
    public private(set) var style: SubtitleStyle = .standard
    public private(set) var discoveryState: SubtitleDiscoveryState = .idle
    public private(set) var cueLoadState: SubtitleCueLoadState = .idle
    /// True only for solo adaptive HLS playback, where an explicit verified
    /// burnable bitmap track can be requested as the stream's burned-in
    /// subtitles. Direct, offline and party playback keep this false.
    public var allowsImageBurnInSelection = false
    /// Suppresses text/forced rendering while a burn request is active or a
    /// burn-to-text/Off reader re-mint is pending, so sidecar cues never draw
    /// over still-burned video. Cues may still preload for the replacement.
    public private(set) var isTextOverlaySuppressed = false

    @ObservationIgnored public var onUnauthorized: (@MainActor () -> Void)?
    @ObservationIgnored private var itemID: String?
    @ObservationIgnored private var itemGeneration = 0
    @ObservationIgnored private var discoveryGeneration = 0
    @ObservationIgnored private var selectionGeneration = 0
    @ObservationIgnored private var cues: [VttCue] = []
    @ObservationIgnored private var position: Double = 0
    @ObservationIgnored private var hasManualSelection = false
    @ObservationIgnored private var automaticPreference = SubtitleSelectionPreference()
    @ObservationIgnored private var trackSource: (any SubtitleFetching)?
    @ObservationIgnored private var trackRefreshObserver: NSObjectProtocol?
    @ObservationIgnored private let textProcessor: any SubtitleTextProcessing

    public init() {
        textProcessor = LiveSubtitleTextProcessing()
    }

    init(textProcessor: any SubtitleTextProcessing) {
        self.textProcessor = textProcessor
    }

    isolated deinit {
        if let trackRefreshObserver {
            NotificationCenter.default.removeObserver(trackRefreshObserver)
        }
    }

    public var effectiveSubtitleTrack: SubtitleTrack? {
        guard !isTextOverlaySuppressed else { return nil }
        return resolvedTextTrack
    }

    private var resolvedTextTrack: SubtitleTrack? {
        SubtitleSelection.effectiveTrack(selectedID: selectedSubtitleId, in: tracks)
    }

    /// True only while a forced track is actually loaded and showing while the
    /// explicit selection is Off. Failed or still-loading cues never claim the
    /// forced track is visible.
    public var showsForcedTrackWhileOff: Bool {
        selectedSubtitleId == nil
            && !isTextOverlaySuppressed
            && resolvedTextTrack != nil
            && cueLoadState == .loaded
    }

    /// Invalidates in-flight work and clears per-item state. The session-only
    /// appearance style is kept; the sync offset resets for the new item.
    public func reset(itemID: String?) {
        itemGeneration += 1
        discoveryGeneration += 1
        selectionGeneration += 1
        self.itemID = itemID
        tracks = []
        selectedSubtitleId = nil
        activeSubtitleText = nil
        syncOffset = 0
        cues = []
        position = 0
        hasManualSelection = false
        automaticPreference = SubtitleSelectionPreference()
        allowsImageBurnInSelection = false
        isTextOverlaySuppressed = false
        discoveryState = .idle
        cueLoadState = .idle
        trackSource = nil
        if let trackRefreshObserver {
            NotificationCenter.default.removeObserver(trackRefreshObserver)
            self.trackRefreshObserver = nil
        }
    }

    public func setTextOverlaySuppressed(_ suppressed: Bool) {
        guard isTextOverlaySuppressed != suppressed else { return }
        isTextOverlaySuppressed = suppressed
        refreshActiveText()
    }

    public func updatePosition(_ seconds: Double) {
        guard seconds.isFinite else { return }
        position = max(0, seconds)
        refreshActiveText()
    }

    public func setSyncOffset(_ seconds: Double) {
        let clamped = SubtitleTiming.clamp(seconds)
        guard clamped != syncOffset else { return }
        syncOffset = clamped
        refreshActiveText()
    }

    public func adjustSyncOffset(by delta: Double) {
        setSyncOffset(SubtitleTiming.adjusted(syncOffset, by: delta))
    }

    public func setStyle(_ style: SubtitleStyle) {
        guard self.style != style else { return }
        self.style = style
    }

    /// Loads discoverable tracks for the current item. Overlapping calls for the
    /// same item are ordered by a discovery token: only the newest request may
    /// publish tracks, auto-select or report a 401.
    public func loadTracks(
        itemId: String,
        using source: some SubtitleFetching,
        preference: SubtitleSelectionPreference
    ) async -> SubtitleLoadOutcome {
        guard itemID == itemId, !Task.isCancelled else { return .stale }
        let itemToken = itemGeneration
        discoveryGeneration += 1
        let discoveryToken = discoveryGeneration
        selectionGeneration += 1
        automaticPreference = preference
        trackSource = source
        discoveryState = .loading
        defer {
            if discoveryToken == discoveryGeneration, discoveryState == .loading {
                discoveryState = .failed
            }
        }
        cueLoadState = .idle
        tracks = []
        cues = []
        activeSubtitleText = nil
        do {
            let loaded = try await source.subtitles(itemId: itemId)
            guard current(
                itemID: itemId,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            ), !Task.isCancelled else { return .stale }
            tracks = loaded
            discoveryState = .loaded
            observeTrackChanges(for: itemId)
            if let selectedSubtitleId,
               !loaded.contains(where: { $0.id == selectedSubtitleId && isSelectable($0) })
            {
                hasManualSelection = false
            }
            if !hasManualSelection {
                selectedSubtitleId = SubtitleSelection.selectTrack(
                    from: loaded,
                    preference: automaticPreference
                )?.id
            }
            let cueOutcome = await reloadCues(
                itemId: itemId,
                source: source,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            )
            guard current(
                itemID: itemId,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            ), !Task.isCancelled else { return .stale }
            switch cueOutcome {
            case .unauthorized:
                return .unauthorized
            case .staleItem:
                return .stale
            case .loaded, .failed, .superseded:
                return .loaded
            }
        } catch MarinerError.unauthorized {
            guard current(
                itemID: itemId,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            ), !Task.isCancelled else { return .stale }
            discoveryState = .failed
            onUnauthorized?()
            return .unauthorized
        } catch is CancellationError {
            guard current(
                itemID: itemId,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            ) else { return .stale }
            discoveryState = .failed
            return .stale
        } catch {
            guard current(
                itemID: itemId,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            ), !Task.isCancelled else { return .stale }
            discoveryState = .failed
            return .failed
        }
    }

    /// Applies a manual track choice, including Off. A choice made while track
    /// discovery is still pending is remembered and applied when tracks arrive;
    /// choosing the same track again retries its WebVTT load.
    @discardableResult
    public func selectSubtitle(
        _ id: String?,
        using source: some SubtitleFetching
    ) async -> SubtitleLoadOutcome {
        guard let itemID, !Task.isCancelled else { return .stale }
        if let id {
            let track = tracks.first { $0.id == id }
            let isKnownServable = track?.servable == true
            let isKnownBurnableImage = track.map {
                allowsImageBurnInSelection
                    && SubtitleSelection.isVerifiedBurnableImageTrack($0, itemID: itemID)
            } == true
            if !isKnownServable && !isKnownBurnableImage {
                guard discoveryState == .loading || discoveryState == .idle else {
                    return .stale
                }
                hasManualSelection = true
                selectedSubtitleId = id
                selectionGeneration += 1
                cues = []
                activeSubtitleText = nil
                cueLoadState = .idle
                return .loaded
            }
            if isKnownBurnableImage {
                hasManualSelection = true
                selectedSubtitleId = id
                selectionGeneration += 1
                cues = []
                activeSubtitleText = nil
                cueLoadState = .idle
                return .loaded
            }
        }
        hasManualSelection = true
        selectedSubtitleId = id
        let outcome = await reloadCues(
            itemId: itemID,
            source: source,
            itemToken: itemGeneration,
            discoveryToken: discoveryGeneration
        )
        return mapCueOutcome(outcome)
    }

    /// Updates the automatic selection inputs (for example after a native
    /// audio option changes the effective direct audio language). A manual
    /// subtitle choice always wins; during discovery the new preference is
    /// used when tracks arrive. When an automatic choice changes, its cues are
    /// reloaded under the same item/discovery tokens as a normal selection.
    @discardableResult
    public func updatePreference(
        _ preference: SubtitleSelectionPreference,
        using source: some SubtitleFetching
    ) async -> SubtitleLoadOutcome {
        guard let itemID, !Task.isCancelled else { return .stale }
        automaticPreference = preference
        guard !hasManualSelection else { return .loaded }
        guard discoveryState == .loaded, !tracks.isEmpty else { return .loaded }
        let target = SubtitleSelection.selectTrack(
            from: tracks,
            preference: preference
        )?.id
        guard target != selectedSubtitleId else { return .loaded }
        let itemToken = itemGeneration
        let discoveryToken = discoveryGeneration
        selectedSubtitleId = target
        let outcome = await reloadCues(
            itemId: itemID,
            source: source,
            itemToken: itemToken,
            discoveryToken: discoveryToken
        )
        guard current(
            itemID: itemID,
            itemToken: itemToken,
            discoveryToken: discoveryToken
        ), !Task.isCancelled else { return .stale }
        return mapCueOutcome(outcome)
    }

    /// Reloads the track list after the detail subtitle manager downloads or
    /// deletes a track, without restarting playback. The current manual or
    /// automatic selection is preserved when it still points at a selectable
    /// track; only a changed effective selection reloads cues. Background
    /// refresh failures leave the existing list and selection intact.
    @discardableResult
    public func refreshTracks() async -> SubtitleLoadOutcome {
        guard let itemID, let source = trackSource, !Task.isCancelled else { return .stale }
        let itemToken = itemGeneration
        discoveryGeneration += 1
        let discoveryToken = discoveryGeneration
        let previousResolvedID = resolvedTextTrack?.id
        do {
            let loaded = try await source.subtitles(itemId: itemID)
            guard current(
                itemID: itemID,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            ), !Task.isCancelled else { return .stale }
            tracks = loaded
            discoveryState = .loaded
            if let selectedSubtitleId,
               !loaded.contains(where: { $0.id == selectedSubtitleId && isSelectable($0) })
            {
                hasManualSelection = false
            }
            if !hasManualSelection {
                selectedSubtitleId = SubtitleSelection.selectTrack(
                    from: loaded,
                    preference: automaticPreference
                )?.id
            }
            let resolvedID = resolvedTextTrack?.id
            if resolvedID == previousResolvedID, cueLoadState == .loaded {
                return .loaded
            }
            let cueOutcome = await reloadCues(
                itemId: itemID,
                source: source,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            )
            guard current(
                itemID: itemID,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            ), !Task.isCancelled else { return .stale }
            switch cueOutcome {
            case .unauthorized:
                return .unauthorized
            case .staleItem:
                return .stale
            case .loaded, .failed, .superseded:
                return .loaded
            }
        } catch MarinerError.unauthorized {
            guard current(
                itemID: itemID,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            ), !Task.isCancelled else { return .stale }
            onUnauthorized?()
            return .unauthorized
        } catch is CancellationError {
            return .stale
        } catch {
            guard current(
                itemID: itemID,
                itemToken: itemToken,
                discoveryToken: discoveryToken
            ), !Task.isCancelled else { return .stale }
            return .failed
        }
    }

    private func observeTrackChanges(for itemId: String) {
        if let trackRefreshObserver {
            NotificationCenter.default.removeObserver(trackRefreshObserver)
            self.trackRefreshObserver = nil
        }
        let itemToken = itemGeneration
        trackRefreshObserver = NotificationCenter.default.addObserver(
            forName: .subtitleTracksDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let changed = notification.object as? String, changed == itemId else { return }
            Task { @MainActor [weak self] in
                guard let self,
                      self.itemID == itemId,
                      self.itemGeneration == itemToken
                else { return }
                await self.refreshTracks()
            }
        }
    }

    /// Retries whichever stage failed: discovery after a failed track list, or
    /// the current selected/forced track after a failed WebVTT fetch.
    @discardableResult
    public func retry(
        using source: some SubtitleFetching,
        preference: SubtitleSelectionPreference
    ) async -> SubtitleLoadOutcome {
        guard let itemID, !Task.isCancelled else { return .stale }
        if discoveryState == .failed {
            return await loadTracks(
                itemId: itemID,
                using: source,
                preference: preference
            )
        }
        let outcome = await reloadCues(
            itemId: itemID,
            source: source,
            itemToken: itemGeneration,
            discoveryToken: discoveryGeneration
        )
        return mapCueOutcome(outcome)
    }

    private enum CueLoadOutcome {
        case loaded
        case unauthorized
        case failed
        case staleItem
        case superseded
    }

    private func reloadCues(
        itemId: String,
        source: some SubtitleFetching,
        itemToken: Int,
        discoveryToken: Int
    ) async -> CueLoadOutcome {
        selectionGeneration += 1
        let selectionToken = selectionGeneration
        cues = []
        activeSubtitleText = nil
        guard current(
            itemID: itemId,
            itemToken: itemToken,
            discoveryToken: discoveryToken
        ) else { return .staleItem }
        guard let track = resolvedTextTrack else {
            cueLoadState = .idle
            return .loaded
        }
        cueLoadState = .loading
        defer {
            if selectionToken == selectionGeneration,
               discoveryToken == discoveryGeneration,
               current(itemID: itemId, itemToken: itemToken),
               cueLoadState == .loading {
                cueLoadState = .failed
            }
        }
        do {
            let vtt = try await source.subtitleVTT(itemId: itemId, trackId: track.id)
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .staleItem
            }
            guard discoveryToken == discoveryGeneration,
                  selectionToken == selectionGeneration,
                  resolvedTextTrack?.id == track.id
            else { return .superseded }
            let parsed = try await textProcessor.parseWebVTT(vtt)
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .staleItem
            }
            guard discoveryToken == discoveryGeneration,
                  selectionToken == selectionGeneration,
                  resolvedTextTrack?.id == track.id
            else { return .superseded }
            cues = parsed
            cueLoadState = .loaded
            refreshActiveText()
            return .loaded
        } catch MarinerError.unauthorized {
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .staleItem
            }
            guard discoveryToken == discoveryGeneration,
                  selectionToken == selectionGeneration,
                  resolvedTextTrack?.id == track.id
            else { return .superseded }
            cues = []
            activeSubtitleText = nil
            cueLoadState = .failed
            onUnauthorized?()
            return .unauthorized
        } catch is CancellationError {
            guard current(itemID: itemId, itemToken: itemToken),
                  discoveryToken == discoveryGeneration,
                  selectionToken == selectionGeneration
            else { return .staleItem }
            cueLoadState = .failed
            return .staleItem
        } catch {
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .staleItem
            }
            guard discoveryToken == discoveryGeneration,
                  selectionToken == selectionGeneration,
                  resolvedTextTrack?.id == track.id
            else { return .superseded }
            cues = []
            activeSubtitleText = nil
            cueLoadState = .failed
            return .failed
        }
    }

    private func mapCueOutcome(_ outcome: CueLoadOutcome) -> SubtitleLoadOutcome {
        switch outcome {
        case .loaded:
            return .loaded
        case .unauthorized:
            return .unauthorized
        case .failed:
            return .failed
        case .staleItem, .superseded:
            return .stale
        }
    }

    private func isSelectable(_ track: SubtitleTrack) -> Bool {
        if track.servable { return true }
        guard allowsImageBurnInSelection, let itemID else { return false }
        return SubtitleSelection.isVerifiedBurnableImageTrack(track, itemID: itemID)
    }

    private func current(
        itemID: String,
        itemToken: Int,
        discoveryToken: Int? = nil
    ) -> Bool {
        guard itemToken == itemGeneration, self.itemID == itemID else { return false }
        if let discoveryToken, discoveryToken != discoveryGeneration { return false }
        return true
    }

    private func refreshActiveText() {
        let text = isTextOverlaySuppressed
            ? nil
            : SubtitleTiming.activeText(in: cues, at: position, offset: syncOffset)
        if text != activeSubtitleText {
            activeSubtitleText = text
        }
    }
}
