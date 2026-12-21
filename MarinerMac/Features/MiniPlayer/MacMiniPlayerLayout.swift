import CoreGraphics
import MarinerKit
import SwiftUI

/// Pure layout policy for the compact in-shell mini-player. Measured widths
/// are logical points inside any Easy Reading layout scale, so accessibility
/// text sizes stack the bar and drop optional skip controls when space runs
/// out while keeping play/pause, expand and close reachable.
enum MacMiniPlayerLayout {
    static let barIdentifier = "mac.miniPlayer.bar"
    static let progressIdentifier = "mac.miniPlayer.progress"
    static let stackedLayoutThreshold: CGFloat = 620
    static let skipControlsMinimumWidth: CGFloat = 380
    static let transitionDuration: Double = 0.18

    static func usesStackedLayout(
        availableWidth: CGFloat?,
        typeSize: DynamicTypeSize
    ) -> Bool {
        if typeSize.isAccessibilitySize { return true }
        guard let width = measuredWidth(availableWidth) else { return false }
        return width < stackedLayoutThreshold
    }

    static func showsSkipControls(availableWidth: CGFloat?) -> Bool {
        guard let width = measuredWidth(availableWidth) else { return true }
        return width >= skipControlsMinimumWidth
    }

    static func progressFraction(position: Double, duration: Double) -> Double {
        guard position.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    static func animation(reduceMotion: Bool, allowsMotion: Bool) -> Animation? {
        guard allowsMotion, !reduceMotion else { return nil }
        return .easeOut(duration: transitionDuration)
    }

    private static func measuredWidth(_ width: CGFloat?) -> CGFloat? {
        guard let width, width.isFinite else { return nil }
        return max(0, width)
    }
}
