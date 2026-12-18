import Foundation
import Observation

/// Network boundary for subtitle discovery and WebVTT text. Production uses
/// `ClientSubtitleSource`; tests inject a fake.
@MainActor
public protocol SubtitleFetching: AnyObject {
    func subtitles(itemId: String) async throws -> [SubtitleTrack]
    func subtitleVTT(itemId: String, trackId: String) async throws -> String
}

/// `MarinerClient` adapter for the subtitle session.
@MainActor
public final class ClientSubtitleSource: SubtitleFetching {
    private let client: MarinerClient

    public init(client: MarinerClient) {
        self.client = client
    }

    public func subtitles(itemId: String) async throws -> [SubtitleTrack] {
        try await client.subtitles(itemId: itemId)
    }

    public func subtitleVTT(itemId: String, trackId: String) async throws -> String {
        try await client.subtitleVTT(itemId: itemId, trackId: trackId)
    }
}

public enum SubtitleLoadOutcome: Sendable, Equatable {
    case loaded
    case unauthorized
    case failed
    case stale
}

/// Owns solo text subtitle selection, async WebVTT loading, session-only sync
/// offset and appearance style. Every request is scoped to one item generation
/// and selection token so late responses never mutate a replacement item or a
/// newer selection. An unauthorized response notifies the player only when it
/// belongs to the current item and selection.
@MainActor
@Observable
public final class PlayerSubtitleSession {
    public private(set) var tracks: [SubtitleTrack] = []
    public private(set) var selectedSubtitleId: String?
    public private(set) var activeSubtitleText: String?
    public private(set) var syncOffset: Double = 0
    public private(set) var style: SubtitleStyle = .standard

    @ObservationIgnored public var onUnauthorized: (@MainActor () -> Void)?
    @ObservationIgnored private var itemID: String?
    @ObservationIgnored private var itemGeneration = 0
    @ObservationIgnored private var selectionGeneration = 0
    @ObservationIgnored private var cues: [VttCue] = []
    @ObservationIgnored private var position: Double = 0
    @ObservationIgnored private var hasManualSelection = false

    public init() {}

    public var effectiveSubtitleTrack: SubtitleTrack? {
        SubtitleSelection.effectiveTrack(selectedID: selectedSubtitleId, in: tracks)
    }

    /// True while an explicit Off (or no) selection still shows a forced track.
    public var showsForcedTrackWhileOff: Bool {
        selectedSubtitleId == nil && effectiveSubtitleTrack != nil
    }

    /// Invalidates in-flight work and clears per-item state. The session-only
    /// appearance style is kept; the sync offset resets for the new item.
    public func reset(itemID: String?) {
        itemGeneration += 1
        selectionGeneration += 1
        self.itemID = itemID
        tracks = []
        selectedSubtitleId = nil
        activeSubtitleText = nil
        syncOffset = 0
        cues = []
        position = 0
        hasManualSelection = false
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

    public func loadTracks(
        itemId: String,
        using source: some SubtitleFetching,
        preference: SubtitleSelectionPreference
    ) async -> SubtitleLoadOutcome {
        guard itemID == itemId, !Task.isCancelled else { return .stale }
        let itemToken = itemGeneration
        do {
            let loaded = try await source.subtitles(itemId: itemId)
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .stale
            }
            tracks = loaded
            if !hasManualSelection {
                selectedSubtitleId = SubtitleSelection.selectTrack(
                    from: loaded,
                    preference: preference
                )?.id
            }
            let cueOutcome = await reloadCues(
                itemId: itemId,
                source: source,
                itemToken: itemToken
            )
            switch cueOutcome {
            case .unauthorized:
                return .unauthorized
            case .staleItem:
                return .stale
            case .loaded, .failed, .superseded:
                return .loaded
            }
        } catch MarinerError.unauthorized {
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .stale
            }
            onUnauthorized?()
            return .unauthorized
        } catch is CancellationError {
            return .stale
        } catch {
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .stale
            }
            return .failed
        }
    }

    @discardableResult
    public func selectSubtitle(
        _ id: String?,
        using source: some SubtitleFetching
    ) async -> SubtitleLoadOutcome {
        guard itemID != nil, !Task.isCancelled else { return .stale }
        if let id {
            guard tracks.contains(where: { $0.id == id && $0.servable }) else {
                return .stale
            }
        }
        hasManualSelection = true
        selectedSubtitleId = id
        let outcome = await reloadCues(
            itemId: itemID ?? "",
            source: source,
            itemToken: itemGeneration
        )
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
        itemToken: Int
    ) async -> CueLoadOutcome {
        selectionGeneration += 1
        let selectionToken = selectionGeneration
        cues = []
        activeSubtitleText = nil
        guard let track = effectiveSubtitleTrack else { return .loaded }
        do {
            let vtt = try await source.subtitleVTT(itemId: itemId, trackId: track.id)
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .staleItem
            }
            guard selectionToken == selectionGeneration,
                  effectiveSubtitleTrack?.id == track.id
            else { return .superseded }
            cues = WebVTT.parse(vtt)
            refreshActiveText()
            return .loaded
        } catch MarinerError.unauthorized {
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .staleItem
            }
            guard selectionToken == selectionGeneration,
                  effectiveSubtitleTrack?.id == track.id
            else { return .superseded }
            cues = []
            activeSubtitleText = nil
            onUnauthorized?()
            return .unauthorized
        } catch is CancellationError {
            return .staleItem
        } catch {
            guard current(itemID: itemId, itemToken: itemToken), !Task.isCancelled else {
                return .staleItem
            }
            guard selectionToken == selectionGeneration,
                  effectiveSubtitleTrack?.id == track.id
            else { return .superseded }
            cues = []
            activeSubtitleText = nil
            return .failed
        }
    }

    private func current(itemID: String, itemToken: Int) -> Bool {
        itemToken == itemGeneration && self.itemID == itemID
    }

    private func refreshActiveText() {
        let text = SubtitleTiming.activeText(in: cues, at: position, offset: syncOffset)
        if text != activeSubtitleText {
            activeSubtitleText = text
        }
    }
}
