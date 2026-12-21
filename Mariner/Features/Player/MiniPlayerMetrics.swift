import CoreGraphics
import Foundation
import MarinerKit

/// Pure sizing, progress and skip-control rules for the compact mini-player.
enum MiniPlayerMetrics {
    static let outerHorizontalMargin: CGFloat = 12
    static let cardHorizontalPadding: CGFloat = 12
    static let cardVerticalPadding: CGFloat = 8
    static let controlSpacing: CGFloat = 4
    static let rowSpacing: CGFloat = 8
    static let skipControlsMinimumInfoWidth: CGFloat = 104
    static let progressBarHeight: CGFloat = 4
    static let progressBarMinimumFill: CGFloat = 2

    /// Skip buttons stay available whenever the row can keep a readable title
    /// area beside four 44pt+ controls; accessibility layouts stack them and
    /// always keep them.
    static func showsSkipControls(
        availableWidth: CGFloat,
        controlSize: CGFloat,
        isAccessibilitySize: Bool
    ) -> Bool {
        if isAccessibilitySize { return true }
        let controls = controlSize * 4
        let spacing = controlSpacing * 3
        return availableWidth >= controls + spacing + skipControlsMinimumInfoWidth
    }

    static func progressFraction(position: Double, duration: Double) -> Double {
        guard position.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    static func currentTimeText(position: Double) -> String {
        MediaFormatting.clockText(seconds: position)
    }

    static func progressFillWidth(availableWidth: CGFloat, fraction: Double) -> CGFloat {
        guard availableWidth.isFinite, availableWidth > 0,
              fraction.isFinite, fraction > 0 else { return 0 }
        let filled = availableWidth * min(max(fraction, 0), 1)
        return min(availableWidth, max(progressBarMinimumFill, filled))
    }
}
