import MarinerKit
import SwiftUI

/// Shared adaptive two-region composition for auth and first-run surfaces.
/// Reads the measured viewport, active theme density and Dynamic Type size,
/// resolves `MarinerResponsiveLayout`, and switches vertical and horizontal
/// arrangements through `AnyLayout` so both regions keep their view identity
/// and state while resizing or rotating.
struct MarinerAdaptiveComposition<Brand: View, Content: View>: View {
    @Environment(\.marinerViewportSize) private var viewportSize
    @Environment(\.marinerLayout) private var themeLayout
    @Environment(\.dynamicTypeSize) private var typeSize
    private let verticalInsets: (MarinerResponsiveLayout) -> (top: CGFloat, bottom: CGFloat)
    private let brand: (MarinerResponsiveLayout) -> Brand
    private let content: (MarinerResponsiveLayout) -> Content

    init(
        verticalInsets: @escaping (MarinerResponsiveLayout) -> (top: CGFloat, bottom: CGFloat),
        @ViewBuilder brand: @escaping (MarinerResponsiveLayout) -> Brand,
        @ViewBuilder content: @escaping (MarinerResponsiveLayout) -> Content
    ) {
        self.verticalInsets = verticalInsets
        self.brand = brand
        self.content = content
    }

    var body: some View {
        let layout = MarinerResponsiveLayout(
            size: viewportSize,
            density: themeLayout.density,
            usesLargeText: typeSize.isAccessibilitySize
        )
        let composition = layout.isHorizontal
            ? AnyLayout(HStackLayout(alignment: .center, spacing: layout.sectionSpacing))
            : AnyLayout(VStackLayout(alignment: .center, spacing: layout.sectionSpacing))
        let insets = verticalInsets(layout)
        composition {
            brand(layout)
                .frame(width: layout.isMeasured && layout.isHorizontal ? layout.brandColumnWidth : nil)
            content(layout)
                .frame(width: layout.isMeasured ? layout.contentColumnWidth : nil)
                .frame(maxWidth: MarinerResponsiveLayout.contentMaxWidth)
        }
        .padding(.horizontal, layout.horizontalMargin)
        .padding(.top, insets.top)
        .padding(.bottom, insets.bottom)
        .frame(maxWidth: .infinity)
    }
}
