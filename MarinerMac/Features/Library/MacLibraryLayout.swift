import CoreGraphics
import MarinerKit
import SwiftUI

/// Shared shell geometry and adaptive grid metrics for the macOS library
/// surfaces. Column widths match the native resizable sidebar role.
enum MacLibraryLayout {
    static let sidebarMinimumWidth: CGFloat = 180
    static let sidebarIdealWidth: CGFloat = 220
    static let sidebarMaximumWidth: CGFloat = 320
    static let sidebarDividerWidth: CGFloat = 9
    static let sidebarResizeStep: CGFloat = 20
    static let libraryGridMinimumWidth: CGFloat = 260

    static func clampedSidebarWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return sidebarIdealWidth }
        return min(max(width, sidebarMinimumWidth), sidebarMaximumWidth)
    }

    /// Drag direction is physical: in RTL the sidebar sits on the trailing
    /// (right) edge, so dragging the divider left widens it while dragging
    /// right narrows it. The visible width stays clamped to the sidebar role.
    static func sidebarWidth(
        startingAt start: CGFloat,
        dragTranslation: CGFloat,
        layoutDirection: LayoutDirection
    ) -> CGFloat {
        let directional = layoutDirection == .rightToLeft
            ? -dragTranslation
            : dragTranslation
        return clampedSidebarWidth(start + directional)
    }

    static func shouldCollapseSidebar(
        startingAt start: CGFloat,
        dragTranslation: CGFloat,
        layoutDirection: LayoutDirection
    ) -> Bool {
        let directional = layoutDirection == .rightToLeft
            ? -dragTranslation
            : dragTranslation
        return start + directional <= sidebarMinimumWidth / 2
    }

    static func adjustedSidebarWidth(_ width: CGFloat, delta: CGFloat) -> CGFloat {
        clampedSidebarWidth(width + delta)
    }

    /// Minimum adaptive poster column width, or nil when accessibility text
    /// sizes switch to a single flexible column.
    static func posterMinimumWidth(
        layout: MarinerThemeLayout,
        typeSize: DynamicTypeSize
    ) -> CGFloat? {
        guard !typeSize.isAccessibilitySize else { return nil }
        let wide = layout.cards.usesLandscapeAspect || layout.density == .spacious
        if wide { return layout.cards.gridMinimumWidth }
        return typeSize > .large ? 144 : 100
    }

    static func posterColumns(
        layout: MarinerThemeLayout,
        typeSize: DynamicTypeSize
    ) -> [GridItem] {
        guard let minimum = posterMinimumWidth(layout: layout, typeSize: typeSize) else {
            return [GridItem(.flexible(minimum: 160), alignment: .top)]
        }
        return [
            GridItem(
                .adaptive(minimum: minimum),
                spacing: layout.density.gridSpacing,
                alignment: .top
            ),
        ]
    }

    static func libraryColumns(
        typeSize: DynamicTypeSize,
        density: MarinerDensity
    ) -> [GridItem] {
        if typeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: density.gridSpacing, alignment: .top)]
        }
        return [
            GridItem(
                .adaptive(minimum: libraryGridMinimumWidth),
                spacing: density.gridSpacing,
                alignment: .top
            ),
        ]
    }
}

/// Reuses the most recent backdrop or poster artwork already present in the
/// loaded Home feed for a library cover, without issuing another request.
enum MacLibraryCoverArtwork {
    static func path(for library: MediaLibrary, in feed: HomeResponse) -> String? {
        let entries = feed.recentlyAdded.first { $0.id == library.id }?.recentlyAdded ?? []
        return entries.lazy.compactMap { $0.backdropUrl?.trimmedNonEmpty }.first
            ?? entries.lazy.compactMap { $0.posterUrl?.trimmedNonEmpty }.first
    }
}
