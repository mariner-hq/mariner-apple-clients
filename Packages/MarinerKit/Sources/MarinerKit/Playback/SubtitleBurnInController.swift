import Foundation
import Observation

public enum PlaybackBurnInOutcome: Equatable, Sendable {
    case applied
    case failedRecovered(message: String)
    case failed(message: String)
    case unauthorized
    case cancelled
    case superseded
    case unsupported
}

/// Honest UI state for a failed burn-in change: what the viewer asked for,
/// what selection to restore on revert, and the localized error detail.
public struct SubtitleBurnInFailure: Equatable, Sendable {
    public let desiredSelectionId: String?
    public let desiredBurnTrackId: String?
    public let previousSelectionId: String?
    public let message: String

    public init(
        desiredSelectionId: String?,
        desiredBurnTrackId: String?,
        previousSelectionId: String?,
        message: String
    ) {
        self.desiredSelectionId = desiredSelectionId
        self.desiredBurnTrackId = desiredBurnTrackId
        self.previousSelectionId = previousSelectionId
        self.message = message
    }
}

/// Coordinates solo adaptive HLS image subtitle burn-in between the subtitle
/// selection session and the playback engine's reader lifecycle. Every request
/// is scoped to an action token so overlapping selections, retries, reverts,
/// item changes and cancellation cannot let a stale task publish failure state
/// or override a newer choice.
@MainActor
@Observable
public final class SubtitleBurnInController {
    public private(set) var isPending = false
    public private(set) var pendingBurnTrackId: String?
    public private(set) var failure: SubtitleBurnInFailure?

    @ObservationIgnored private let engine: PlaybackEngine
    @ObservationIgnored private let session: PlayerSubtitleSession
    @ObservationIgnored private var actionGeneration = 0
    @ObservationIgnored private var pendingPreviousSelectionId: String?

    public init(engine: PlaybackEngine, session: PlayerSubtitleSession) {
        self.engine = engine
        self.session = session
    }

    public func reset() {
        actionGeneration += 1
        isPending = false
        pendingBurnTrackId = nil
        pendingPreviousSelectionId = nil
        failure = nil
    }

    /// Applies an explicit subtitle selection. Changing the verified burnable
    /// image track (or switching to text/Off from one) re-mints the solo HLS
    /// reader at the current content position; text/Off changes with no active
    /// burn stay network-free. The HLS response never confirms burn-in, so the
    /// engine state remains a requested mode.
    public func selectSubtitle(
        _ id: String?,
        itemID: String,
        using source: some SubtitleFetching
    ) async -> SubtitleLoadOutcome {
        actionGeneration += 1
        let token = actionGeneration
        let priorFailure = failure
        let hadPendingBurn = isPending
        let pendingPrevious = pendingPreviousSelectionId
        let previousSelectionId: String?
        if let priorFailure, priorFailure.desiredSelectionId == id {
            previousSelectionId = priorFailure.previousSelectionId
        } else if hadPendingBurn {
            previousSelectionId = pendingPrevious
        } else if let previousBurn = engine.requestedBurnSubtitleTrackId {
            previousSelectionId = previousBurn
        } else {
            previousSelectionId = session.selectedSubtitleId
        }
        let previousBurn = engine.requestedBurnSubtitleTrackId
        let nextBurn = session.allowsImageBurnInSelection
            ? SubtitleSelection.verifiedBurnTrackID(
                selectedID: id,
                in: session.tracks,
                itemID: itemID
            )
            : nil
        let suppressTextDuringSwitch = nextBurn == nil && (previousBurn != nil || hadPendingBurn)
        if suppressTextDuringSwitch {
            session.setTextOverlaySuppressed(true)
        }
        let outcome = await session.selectSubtitle(id, using: source)
        guard token == actionGeneration, !Task.isCancelled else { return .stale }
        if outcome == .unauthorized || outcome == .stale {
            if outcome == .stale, suppressTextDuringSwitch {
                session.setTextOverlaySuppressed(false)
            }
            return outcome
        }
        failure = nil
        guard nextBurn != previousBurn || hadPendingBurn else {
            if suppressTextDuringSwitch {
                session.setTextOverlaySuppressed(false)
            }
            return outcome
        }
        guard engine.sourceKind == .hls || hadPendingBurn else {
            if suppressTextDuringSwitch {
                session.setTextOverlaySuppressed(false)
            }
            return outcome
        }
        isPending = true
        pendingBurnTrackId = nextBurn
        pendingPreviousSelectionId = previousSelectionId
        let switchOutcome = await engine.switchBurnSubtitle(to: nextBurn)
        guard token == actionGeneration, !Task.isCancelled else { return .stale }
        isPending = false
        pendingBurnTrackId = nil
        pendingPreviousSelectionId = nil
        switch switchOutcome {
        case .applied:
            session.setTextOverlaySuppressed(false)
            failure = nil
            return outcome
        case let .failedRecovered(message):
            if nextBurn == nil, previousBurn != nil {
                // Clearing burn-in failed and the previous burn remains active.
                // Restore its image selection so no text or forced cue overlays
                // the still-burned video.
                let restoreID = previousSelectionId ?? previousBurn
                let restoreOutcome = await session.selectSubtitle(restoreID, using: source)
                guard token == actionGeneration, !Task.isCancelled else { return .stale }
                if restoreOutcome == .unauthorized { return .unauthorized }
            }
            session.setTextOverlaySuppressed(false)
            failure = SubtitleBurnInFailure(
                desiredSelectionId: id,
                desiredBurnTrackId: nextBurn,
                previousSelectionId: previousSelectionId,
                message: message
            )
            return outcome
        case .unauthorized:
            failure = nil
            return .unauthorized
        case .failed:
            failure = nil
            return .failed
        case .cancelled, .superseded:
            return .stale
        case .unsupported:
            if suppressTextDuringSwitch {
                session.setTextOverlaySuppressed(false)
            }
            return outcome
        }
    }

    /// Retries the failed selection and burn request while preserving the
    /// original restore target for a later revert.
    public func retry(
        itemID: String,
        using source: some SubtitleFetching
    ) async -> SubtitleLoadOutcome {
        guard let failure else { return .stale }
        return await selectSubtitle(failure.desiredSelectionId, itemID: itemID, using: source)
    }

    /// Restores the subtitle selection that was active before the failed
    /// burn-in change. The engine has already recovered that stream mode.
    public func revert(
        itemID: String,
        using source: some SubtitleFetching
    ) async -> SubtitleLoadOutcome {
        guard let failure else { return .stale }
        actionGeneration += 1
        let token = actionGeneration
        let target = failure.previousSelectionId
        self.failure = nil
        isPending = false
        pendingBurnTrackId = nil
        pendingPreviousSelectionId = nil
        session.setTextOverlaySuppressed(false)
        let outcome = await session.selectSubtitle(target, using: source)
        guard token == actionGeneration, !Task.isCancelled else { return .stale }
        return outcome
    }
}
