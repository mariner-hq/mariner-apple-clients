import CoreGraphics
import SwiftUI
import Testing
@testable import MarinerKit

@Suite("Responsive viewport layout")
struct ResponsiveLayoutTests {
    @Test("viewport composition follows measured geometry instead of device idiom")
    func viewportClassification() {
        let portrait = MarinerViewport(size: CGSize(width: 390, height: 844))
        #expect(portrait.isMeasured)
        #expect(!portrait.isLandscape)
        #expect(!portrait.prefersHorizontalComposition)
        #expect(!portrait.isWide)

        let landscapePhone = MarinerViewport(size: CGSize(width: 844, height: 390))
        #expect(landscapePhone.isMeasured)
        #expect(landscapePhone.isLandscape)
        #expect(landscapePhone.prefersHorizontalComposition)
        #expect(landscapePhone.isWide)

        let boundary = MarinerViewport(size: CGSize(width: 1024, height: MarinerViewport.shortHeightLimit))
        #expect(boundary.isLandscape)
        #expect(!boundary.prefersHorizontalComposition)
        let shortSide = MarinerViewport(size: CGSize(width: 1024, height: MarinerViewport.shortHeightLimit - 1))
        #expect(shortSide.prefersHorizontalComposition)

        let ipadLandscape = MarinerViewport(size: CGSize(width: 1194, height: 834))
        #expect(ipadLandscape.isLandscape)
        #expect(!ipadLandscape.prefersHorizontalComposition)
        #expect(ipadLandscape.isWide)

        let square = MarinerViewport(size: CGSize(width: 500, height: 500))
        #expect(!square.isLandscape)
        #expect(!square.prefersHorizontalComposition)

        let unmeasured = MarinerViewport.zero
        #expect(!unmeasured.isMeasured)
        #expect(!unmeasured.prefersHorizontalComposition)
        #expect(unmeasured.contentWidth == 0)
        #expect(unmeasured.contentHeight == 0)
    }

    @Test("safe-area insets reduce the real available viewport")
    func viewportInsets() {
        let viewport = MarinerViewport(
            size: CGSize(width: 844, height: 390),
            safeAreaInsets: MarinerViewportInsets(top: 0, leading: 47, bottom: 21, trailing: 47)
        )
        #expect(viewport.contentWidth == 750)
        #expect(viewport.contentHeight == 369)
        #expect(viewport.isLandscape)
        #expect(viewport.prefersHorizontalComposition)
        #expect(viewport.isWide)

        let layout = MarinerResponsiveLayout(viewport: viewport)
        #expect(layout.axis == .horizontal)
        #expect(layout.horizontalMargin == 24)
        #expect(layout.availableWidth == 702)
        #expect(abs(layout.brandColumnWidth - 224.64) < 0.001)
        #expect(abs(layout.contentColumnWidth - 449.36) < 0.001)
        #expect(abs(layout.brandColumnWidth + layout.columnSpacing + layout.contentColumnWidth - layout.availableWidth) < 0.001)
    }

    @Test("wide iPad widths keep a bounded centered content column")
    func wideContentColumn() {
        for width in [CGFloat(678), 834, 1024, 1194, 1366] {
            let layout = MarinerResponsiveLayout(
                viewport: MarinerViewport(size: CGSize(width: width, height: 900))
            )
            #expect(layout.axis == .vertical)
            #expect(!layout.isHorizontal)
            #expect(layout.contentColumnWidth <= MarinerResponsiveLayout.contentMaxWidth)
            #expect(layout.contentColumnWidth <= layout.availableWidth)
        }
        let wide = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 1194, height: 834)))
        #expect(wide.contentColumnWidth == 480)
        #expect(wide.brandColumnWidth == wide.availableWidth)

        let narrowWidths: [(CGFloat, CGFloat)] = [(500, 452), (390, 342), (320, 272)]
        for (width, expected) in narrowWidths {
            let layout = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: width, height: 800)))
            #expect(layout.contentColumnWidth == expected)
            #expect(layout.viewport.isWide == (width - 48 >= MarinerViewport.wideWidth))
        }

        let tiny = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 40, height: 40)))
        #expect(tiny.availableWidth == 0)
        #expect(tiny.contentColumnWidth == 0)
    }

    @Test("short landscape composition fits both columns inside the available width")
    func horizontalCompositionFits() {
        let sizes: [CGSize] = [
            CGSize(width: 844, height: 390),
            CGSize(width: 667, height: 375),
            CGSize(width: 568, height: 320),
            CGSize(width: 932, height: 430),
            CGSize(width: 1024, height: 320),
            CGSize(width: 200, height: 100),
        ]
        for size in sizes {
            let layout = MarinerResponsiveLayout(viewport: MarinerViewport(size: size))
            #expect(layout.axis == .horizontal)
            #expect(layout.isHorizontal)
            #expect(layout.brandColumnWidth > 0)
            #expect(layout.contentColumnWidth > 0)
            #expect(layout.brandColumnWidth <= MarinerResponsiveLayout.brandColumnMaxWidth)
            #expect(layout.contentColumnWidth <= MarinerResponsiveLayout.contentMaxWidth)
            let total = layout.brandColumnWidth + layout.columnSpacing + layout.contentColumnWidth
            #expect(total <= layout.availableWidth + 0.001)
        }

        let phone = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 844, height: 390)))
        #expect(phone.brandColumnWidth == 240)
        #expect(phone.contentColumnWidth == 480)
        #expect(phone.brandColumnWidth + phone.columnSpacing + phone.contentColumnWidth == 748)

        let small = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 568, height: 320)))
        #expect(abs(small.brandColumnWidth - 166.4) < 0.001)
        #expect(abs(small.contentColumnWidth - 325.6) < 0.001)
        #expect(abs(small.brandColumnWidth + small.columnSpacing + small.contentColumnWidth - small.availableWidth) < 0.001)
    }

    @Test("brand mark scales with viewport geometry and never dominates short heights")
    func brandMarkSizing() {
        let phone = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 390, height: 844)))
        #expect(abs(phone.brandMarkSize(preferred: 126) - 87.75) < 0.001)

        let ipad = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 834, height: 1194)))
        #expect(ipad.brandMarkSize(preferred: 126) == 126)
        #expect(ipad.brandMarkSize(preferred: 96) == 96)

        let smallPhone = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 320, height: 568)))
        #expect(smallPhone.brandMarkSize(preferred: 126) == 72)

        let landscape = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 844, height: 390)))
        #expect(landscape.brandMarkSize(preferred: 126) == 78)
        #expect(landscape.brandMarkSize(preferred: 126) < phone.brandMarkSize(preferred: 126))

        let notched = MarinerResponsiveLayout(
            viewport: MarinerViewport(
                size: CGSize(width: 844, height: 390),
                safeAreaInsets: MarinerViewportInsets(leading: 47, bottom: 21, trailing: 47)
            )
        )
        #expect(abs(notched.brandMarkSize(preferred: 126) - 73.8) < 0.001)

        let tiny = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 200, height: 100)))
        #expect(tiny.brandMarkSize(preferred: 126) == 48)
        let tinyPortrait = MarinerResponsiveLayout(viewport: MarinerViewport(size: CGSize(width: 100, height: 100)))
        #expect(tinyPortrait.brandMarkSize(preferred: 126) == 56)

        let unmeasured = MarinerResponsiveLayout(viewport: .zero)
        #expect(unmeasured.brandMarkSize(preferred: 126) == 126)
        #expect(unmeasured.contentColumnWidth == MarinerResponsiveLayout.contentMaxWidth)
        #expect(unmeasured.brandColumnWidth == MarinerResponsiveLayout.brandColumnMaxWidth)
    }

    @Test("theme density and target roles flow into responsive metrics")
    func themeRoles() {
        let viewport = MarinerViewport(size: CGSize(width: 844, height: 390))
        let compact = MarinerResponsiveLayout(viewport: viewport, density: .compact, targets: .standard)
        #expect(compact.horizontalMargin == 20)
        #expect(compact.columnSpacing == 20)
        #expect(compact.sectionSpacing == 20)
        #expect(compact.minimumTargetHeight == 44)
        #expect(compact.availableWidth == 804)
        #expect(compact.brandColumnWidth == 240)
        #expect(compact.contentColumnWidth == 480)
        #expect(compact.brandColumnWidth + compact.columnSpacing + compact.contentColumnWidth <= compact.availableWidth)

        let spacious = MarinerResponsiveLayout(viewport: viewport, density: .spacious, targets: .large)
        #expect(spacious.horizontalMargin == 28)
        #expect(spacious.columnSpacing == 34)
        #expect(spacious.sectionSpacing == 34)
        #expect(spacious.minimumTargetHeight == 52)
        #expect(spacious.availableWidth == 788)
        #expect(spacious.brandColumnWidth == 240)
        #expect(spacious.contentColumnWidth == 480)
        #expect(spacious.brandColumnWidth + spacious.columnSpacing + spacious.contentColumnWidth <= spacious.availableWidth)

        let defaultLayout = MarinerResponsiveLayout(viewport: viewport)
        #expect(defaultLayout.density == .comfortable)
        #expect(defaultLayout.targets == .standard)
        #expect(defaultLayout.horizontalMargin == 24)
        #expect(defaultLayout.columnSpacing == 28)
        #expect(defaultLayout.minimumTargetHeight == 44)
    }

    @Test("environment viewport defaults to unmeasured")
    @MainActor
    func environmentDefault() {
        #expect(EnvironmentValues().marinerViewport == .zero)
        #expect(MarinerViewportInsets(EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 4)).trailing == 4)
        #expect(MarinerViewportInsets.zero == MarinerViewportInsets())
    }
}
