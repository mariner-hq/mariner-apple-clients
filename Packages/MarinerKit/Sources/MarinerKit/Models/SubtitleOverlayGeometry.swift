import Foundation

/// Pure vertical and width bounds for the custom subtitle overlay. The bottom
/// anchor keeps low captions above controls and high captions lifted, while
/// both the anchor and available text height are capped by the video bounds
/// so large Dynamic Type text cannot grow outside the stage.
public struct SubtitleOverlayGeometry: Sendable, Equatable {
    public let bottomInset: Double
    public let availableTextHeight: Double
    public let maxTextWidth: Double

    public init(
        containerWidth: Double,
        containerHeight: Double,
        position: SubtitleStyle.Position,
        preferredLowClearance: Double,
        horizontalMargin: Double = 24,
        topMargin: Double = 12,
        maxWidth: Double = 560
    ) {
        let width = containerWidth.isFinite ? max(containerWidth, 0) : 0
        let height = containerHeight.isFinite ? max(containerHeight, 0) : 0
        let clearance = preferredLowClearance.isFinite ? max(preferredLowClearance, 0) : 0
        let margin = horizontalMargin.isFinite ? max(horizontalMargin, 0) : 0
        let top = topMargin.isFinite ? max(topMargin, 0) : 0
        let widthCap = maxWidth.isFinite ? max(maxWidth, 0) : 0

        let anchorFraction = position == .high ? 0.30 : 0.15
        let maximumBottomFraction = position == .high ? 0.35 : 0.25
        let bottomCap = height * maximumBottomFraction
        let desiredMinimum = clearance + (position == .high ? 48 : 0)
        let anchored = height * anchorFraction
        let capped = min(max(anchored, min(desiredMinimum, bottomCap)), bottomCap)

        self.bottomInset = capped
        self.availableTextHeight = max(height - capped - min(top, height), 0)
        self.maxTextWidth = min(max(width - margin * 2, 0), widthCap)
    }
}
