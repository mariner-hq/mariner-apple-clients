import CoreGraphics
import SwiftUI

/// Safe-area insets measured alongside the viewport, kept platform-neutral so
/// layout rules stay testable without a hosting view.
public struct MarinerViewportInsets: Sendable, Equatable {
    public var top: CGFloat
    public var leading: CGFloat
    public var bottom: CGFloat
    public var trailing: CGFloat

    public init(
        top: CGFloat = 0,
        leading: CGFloat = 0,
        bottom: CGFloat = 0,
        trailing: CGFloat = 0
    ) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    public init(_ insets: EdgeInsets) {
        self.init(
            top: insets.top,
            leading: insets.leading,
            bottom: insets.bottom,
            trailing: insets.trailing
        )
    }

    public static let zero = MarinerViewportInsets()
}

/// Real available viewport of the surface currently presenting content.
/// Composition decisions read these points instead of device idioms, so split
/// view, Stage Manager, landscape phones and iPads adapt from the same rules.
public struct MarinerViewport: Sendable, Equatable {
    public var size: CGSize
    public var safeAreaInsets: MarinerViewportInsets

    public init(
        size: CGSize = .zero,
        safeAreaInsets: MarinerViewportInsets = .zero
    ) {
        self.size = size
        self.safeAreaInsets = safeAreaInsets
    }

    public static let zero = MarinerViewport()

    public var width: CGFloat { max(0, size.width) }
    public var height: CGFloat { max(0, size.height) }
    public var isMeasured: Bool { width > 0 && height > 0 }

    /// Usable width after the measured safe-area insets are removed.
    public var contentWidth: CGFloat {
        max(0, width - safeAreaInsets.leading - safeAreaInsets.trailing)
    }

    /// Usable height after the measured safe-area insets are removed.
    public var contentHeight: CGFloat {
        max(0, height - safeAreaInsets.top - safeAreaInsets.bottom)
    }

    public var isLandscape: Bool {
        isMeasured && contentWidth > contentHeight
    }

    /// Viewports shorter than this cannot comfortably stack a brand header
    /// over a form or tour without a long scroll, so they compose horizontally.
    public static let shortHeightLimit: CGFloat = 500

    /// Width at which the viewport reads as a wide tablet or desktop surface.
    public static let wideWidth: CGFloat = 700

    public var isWide: Bool {
        isMeasured && contentWidth >= Self.wideWidth
    }

    /// True for short landscape viewports, including phones on their side and
    /// compact multitasking windows.
    public var prefersHorizontalComposition: Bool {
        isLandscape && contentHeight < Self.shortHeightLimit
    }
}

/// Axis selected for an adaptive two-region screen.
public enum MarinerCompositionAxis: String, Sendable, Hashable, CaseIterable {
    case vertical
    case horizontal
}

/// Shared responsive metrics for adaptive auth and first-run surfaces. All
/// values derive from the measured viewport and the active theme's density and
/// target roles, so the same rules respond to portrait phones, landscape
/// phones, wide iPads and split-view resizes.
public struct MarinerResponsiveLayout: Sendable, Equatable {
    public let viewport: MarinerViewport
    public let density: MarinerDensity
    public let targets: MarinerTargetSize

    public static let contentMaxWidth: CGFloat = 480
    public static let brandColumnMaxWidth: CGFloat = 240
    public static let brandColumnMinWidth: CGFloat = 140

    public init(
        viewport: MarinerViewport,
        density: MarinerDensity = .comfortable,
        targets: MarinerTargetSize = .standard
    ) {
        self.viewport = viewport
        self.density = density
        self.targets = targets
    }

    public var axis: MarinerCompositionAxis {
        viewport.prefersHorizontalComposition ? .horizontal : .vertical
    }

    public var isHorizontal: Bool { axis == .horizontal }

    /// Screen gutter derived from the theme density role, keeping the auth
    /// family one step inside the general screen margin.
    public var horizontalMargin: CGFloat {
        density.screenMargin + MarinerSpacing.xs
    }

    public var columnSpacing: CGFloat {
        density.sectionSpacing
    }

    public var sectionSpacing: CGFloat {
        density.sectionSpacing
    }

    public var minimumTargetHeight: CGFloat {
        targets.minimumTargetHeight
    }

    /// Width left after safe areas and the horizontal screen margins.
    public var availableWidth: CGFloat {
        max(0, viewport.contentWidth - horizontalMargin * 2)
    }

    /// Bounded reading column for the form or tour steps. Stays at most
    /// `contentMaxWidth` on wide iPads and shrinks with narrow split views.
    public var contentColumnWidth: CGFloat {
        guard viewport.isMeasured else { return Self.contentMaxWidth }
        switch axis {
        case .vertical:
            return min(Self.contentMaxWidth, availableWidth)
        case .horizontal:
            let remaining = availableWidth - columnSpacing - brandColumnWidth
            return min(Self.contentMaxWidth, max(0, remaining))
        }
    }

    /// Width of the leading brand column in the horizontal composition. In
    /// the vertical composition the brand header spans the available width.
    public var brandColumnWidth: CGFloat {
        guard viewport.isMeasured else { return Self.brandColumnMaxWidth }
        switch axis {
        case .vertical:
            return availableWidth
        case .horizontal:
            let preferred = availableWidth * 0.32
            let minimum = min(Self.brandColumnMinWidth, availableWidth * 0.35)
            return min(Self.brandColumnMaxWidth, max(minimum, preferred))
        }
    }

    /// Scales the Port Light mark and hero to the measured surface without
    /// letting it dominate short landscape viewports.
    public func brandMarkSize(preferred: CGFloat) -> CGFloat {
        guard viewport.isMeasured else { return preferred }
        switch axis {
        case .vertical:
            let widthLimit = viewport.contentWidth * 0.225
            let heightLimit = viewport.contentHeight * 0.16
            return min(preferred, max(56, min(widthLimit, heightLimit)))
        case .horizontal:
            let widthLimit = viewport.contentWidth * 0.12
            let heightLimit = viewport.contentHeight * 0.20
            return min(preferred, max(48, min(widthLimit, heightLimit)))
        }
    }
}

public extension EnvironmentValues {
    /// Measured viewport injected by `MarinerViewportContainer`; `.zero` means
    /// the surface has not measured yet and layouts fall back to a flexible
    /// vertical column.
    @Entry var marinerViewport: MarinerViewport = .zero
}

/// Measures the real bounds and safe areas offered to its content and injects
/// them through the environment. Put this outside the screen's ScrollView so
/// scrolling content grows freely instead of being clipped to a geometry.
public struct MarinerViewportContainer<Content: View>: View {
    @ViewBuilder let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        GeometryReader { proxy in
            content()
                .environment(
                    \.marinerViewport,
                    MarinerViewport(
                        size: proxy.size,
                        safeAreaInsets: MarinerViewportInsets(proxy.safeAreaInsets)
                    )
                )
        }
    }
}
