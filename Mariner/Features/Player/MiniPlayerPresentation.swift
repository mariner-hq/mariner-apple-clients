import Foundation
import MarinerKit

/// Pure copy, progress and accessibility derivation for the mini-player so
/// loading, playback and failure states stay testable without SwiftUI.
struct MiniPlayerPresentation: Equatable, Sendable {
    let title: String
    let context: String?
    let currentTimeText: String
    let timelineAccessibilityValue: String?
    let progressFraction: Double
    let isPlaying: Bool
    let isPlayable: Bool
    let expandAccessibilityLabel: String
    let expandAccessibilityValue: String

    init(
        item: MediaItem?,
        phase: PlayerModel.Phase,
        position: Double,
        duration: Double,
        isPlaying: Bool,
        strings: AppStrings,
        locale: Locale
    ) {
        let resolvedTitle: String
        let resolvedContext: String?
        switch phase {
        case .failed(_), .unavailable(_):
            if let item {
                resolvedTitle = item.displayTitle
                resolvedContext = strings.player.playbackFailed
            } else {
                resolvedTitle = strings.player.couldNotPlay
                resolvedContext = nil
            }
        case .idle, .loading:
            if let item {
                resolvedTitle = item.displayTitle
                resolvedContext = item.contextLabel(locale: locale)
            } else {
                resolvedTitle = strings.player.preparing
                resolvedContext = nil
            }
        case .ready:
            resolvedTitle = item?.displayTitle ?? strings.common.untitled
            resolvedContext = item?.contextLabel(locale: locale)
        }

        let fraction = MiniPlayerMetrics.progressFraction(position: position, duration: duration)
        let ready = phase == .ready
        let timeline: String? = (item != nil || duration > 0)
            ? PlayerTimelineText.accessibilityValue(position: position, duration: duration)
            : nil
        let valueParts = [resolvedContext, timeline].compactMap { $0 }

        title = resolvedTitle
        context = resolvedContext
        currentTimeText = MiniPlayerMetrics.currentTimeText(position: position)
        timelineAccessibilityValue = timeline
        progressFraction = fraction
        self.isPlaying = ready && isPlaying
        isPlayable = ready
        expandAccessibilityLabel = "\(strings.player.expandPlayer), \(resolvedTitle)"
        expandAccessibilityValue = valueParts.joined(separator: ", ")
    }
}
