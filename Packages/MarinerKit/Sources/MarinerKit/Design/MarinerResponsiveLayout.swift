import CoreGraphics

/// Pure platform-neutral responsive metrics for adaptive auth and first-run
/// layouts. Views measure the real available viewport and resolve this value
/// with the active theme density and text-size preference.
public struct MarinerResponsiveLayout: Sendable, Equatable {
    public let size: CGSize
    public let density: MarinerDensity
    private let usesLargeText: Bool

    public static let contentMaxWidth: CGFloat = 480
    public static let brandColumnMaxWidth: CGFloat = 240
    public static let brandColumnMinWidth: CGFloat = 140
    public static let minimumContentColumnWidth: CGFloat = 300
    public static let horizontalMinimumWidth: CGFloat = 540
    public static let shortHeightLimit: CGFloat = 500

    public init(
        size: CGSize = .zero,
        density: MarinerDensity = .comfortable,
        usesLargeText: Bool = false
    ) {
        self.size = size
        self.density = density
        self.usesLargeText = usesLargeText
    }

    public var isMeasured: Bool {
        width > 0 && height > 0
    }

    private var width: CGFloat { max(0, size.width) }
    private var height: CGFloat { max(0, size.height) }

    /// Screen gutter derived from the theme density role, one step inside the
    /// general screen margin.
    public var horizontalMargin: CGFloat {
        density.screenMargin + MarinerSpacing.xs
    }

    /// Shared spacing for stacked sections and horizontal columns.
    public var sectionSpacing: CGFloat {
        density.sectionSpacing
    }

    public var availableWidth: CGFloat {
        max(0, width - horizontalMargin * 2)
    }

    private var horizontalBrandWidth: CGFloat {
        let preferred = availableWidth * 0.32
        let minimum = min(Self.brandColumnMinWidth, availableWidth * 0.35)
        return min(Self.brandColumnMaxWidth, max(minimum, preferred))
    }

    private var horizontalContentWidth: CGFloat {
        min(Self.contentMaxWidth, max(0, availableWidth - sectionSpacing - horizontalBrandWidth))
    }

    /// True only for a short landscape viewport wide enough for a brand column
    /// and a usable content column. Large accessibility text, narrow split
    /// windows and portrait heights reduced by the keyboard stay in one column.
    public var isHorizontal: Bool {
        guard isMeasured, !usesLargeText else { return false }
        guard width > height, height < Self.shortHeightLimit else { return false }
        guard width >= Self.horizontalMinimumWidth else { return false }
        return horizontalContentWidth >= Self.minimumContentColumnWidth
    }

    /// Leading brand column in the horizontal composition, or the full
    /// available width when stacked.
    public var brandColumnWidth: CGFloat {
        guard isMeasured else { return Self.brandColumnMaxWidth }
        return isHorizontal ? horizontalBrandWidth : availableWidth
    }

    /// Bounded reading column for the form or tour steps. Wide iPads keep a
    /// centered maximum, narrow widths use the full available width, and
    /// horizontal compositions guarantee at least the minimum usable column.
    public var contentColumnWidth: CGFloat {
        guard isMeasured else { return Self.contentMaxWidth }
        return isHorizontal ? horizontalContentWidth : min(Self.contentMaxWidth, availableWidth)
    }

    /// Scales the Port Light mark to the measured surface without letting it
    /// dominate short landscape viewports.
    public func brandMarkSize(preferred: CGFloat) -> CGFloat {
        guard isMeasured else { return preferred }
        if isHorizontal {
            let widthLimit = width * 0.12
            let heightLimit = height * 0.20
            return min(preferred, max(48, min(widthLimit, heightLimit)))
        }
        let widthLimit = width * 0.225
        let heightLimit = height * 0.16
        return min(preferred, max(56, min(widthLimit, heightLimit)))
    }
}
