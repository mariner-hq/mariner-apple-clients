import CoreGraphics
import Testing
@testable import MarinerKit

@Suite("Responsive viewport layout")
struct ResponsiveLayoutTests {
    private func layout(
        width: CGFloat,
        height: CGFloat,
        density: MarinerDensity = .comfortable,
        usesLargeText: Bool = false
    ) -> MarinerResponsiveLayout {
        MarinerResponsiveLayout(
            size: CGSize(width: width, height: height),
            density: density,
            usesLargeText: usesLargeText
        )
    }

    @Test("short landscape compositions require two usable columns")
    func horizontalRequiresUsableColumns() {
        let landscape = layout(width: 844, height: 390)
        #expect(landscape.isHorizontal)
        #expect(landscape.contentColumnWidth >= MarinerResponsiveLayout.minimumContentColumnWidth)
        #expect(landscape.contentColumnWidth <= MarinerResponsiveLayout.contentMaxWidth)
        #expect(landscape.brandColumnWidth >= MarinerResponsiveLayout.brandColumnMinWidth)
        #expect(landscape.brandColumnWidth <= MarinerResponsiveLayout.brandColumnMaxWidth)
        let total = landscape.brandColumnWidth + landscape.sectionSpacing + landscape.contentColumnWidth
        #expect(total <= landscape.availableWidth + 0.001)

        let compactPhone = layout(width: 568, height: 320)
        #expect(compactPhone.isHorizontal)
        #expect(compactPhone.contentColumnWidth >= MarinerResponsiveLayout.minimumContentColumnWidth)
        let compactTotal = compactPhone.brandColumnWidth + compactPhone.sectionSpacing + compactPhone.contentColumnWidth
        #expect(compactTotal <= compactPhone.availableWidth + 0.001)

        let shortWide = layout(width: 1024, height: 320)
        #expect(shortWide.isHorizontal)
        #expect(shortWide.contentColumnWidth == MarinerResponsiveLayout.contentMaxWidth)
    }

    @Test("keyboard-reduced and narrow-split viewports stay in one usable column")
    func narrowAndShortPortraitsStayStacked() {
        let stackedSizes: [(CGFloat, CGFloat)] = [
            (390, 300),
            (320, 300),
            (500, 300),
            (520, 320),
            (390, 844),
        ]
        for (width, height) in stackedSizes {
            let layout = layout(width: width, height: height)
            #expect(!layout.isHorizontal)
            #expect(layout.contentColumnWidth <= MarinerResponsiveLayout.contentMaxWidth)
            #expect(layout.contentColumnWidth == min(MarinerResponsiveLayout.contentMaxWidth, layout.availableWidth))
            #expect(layout.contentColumnWidth > 0)
        }
        #expect(layout(width: 390, height: 300).contentColumnWidth >= MarinerResponsiveLayout.minimumContentColumnWidth)
        #expect(layout(width: 500, height: 300).contentColumnWidth >= MarinerResponsiveLayout.minimumContentColumnWidth)

        let square = layout(width: 500, height: 500)
        #expect(!square.isHorizontal)
        let unmeasured = MarinerResponsiveLayout()
        #expect(!unmeasured.isMeasured)
        #expect(!unmeasured.isHorizontal)
        #expect(unmeasured.contentColumnWidth == MarinerResponsiveLayout.contentMaxWidth)
        #expect(unmeasured.brandColumnWidth == MarinerResponsiveLayout.brandColumnMaxWidth)
    }

    @Test("large accessibility text keeps one full-width column on landscape viewports")
    func largeTextStaysStacked() {
        let landscape = layout(width: 844, height: 390)
        let accessible = layout(width: 844, height: 390, usesLargeText: true)
        #expect(landscape.isHorizontal)
        #expect(!accessible.isHorizontal)
        #expect(accessible.contentColumnWidth >= MarinerResponsiveLayout.minimumContentColumnWidth)
        #expect(accessible.contentColumnWidth == min(MarinerResponsiveLayout.contentMaxWidth, accessible.availableWidth))

        let compactLandscape = layout(width: 667, height: 375)
        let accessibleCompact = layout(width: 667, height: 375, usesLargeText: true)
        #expect(compactLandscape.isHorizontal)
        #expect(!accessibleCompact.isHorizontal)
        #expect(accessibleCompact.contentColumnWidth > compactLandscape.contentColumnWidth)

        let smallLandscape = layout(width: 568, height: 320, usesLargeText: true)
        #expect(!smallLandscape.isHorizontal)
        #expect(smallLandscape.contentColumnWidth >= MarinerResponsiveLayout.minimumContentColumnWidth)
    }

    @Test("wide iPad and split-view widths keep a bounded reading column")
    func boundedContentColumn() {
        for width in [CGFloat(678), 834, 1024, 1194, 1366] {
            let layout = layout(width: width, height: 900)
            #expect(!layout.isHorizontal)
            #expect(layout.contentColumnWidth <= MarinerResponsiveLayout.contentMaxWidth)
            #expect(layout.contentColumnWidth <= layout.availableWidth)
            #expect(layout.contentColumnWidth > 0)
        }
        let wide = layout(width: 1194, height: 834)
        #expect(wide.contentColumnWidth == MarinerResponsiveLayout.contentMaxWidth)
        #expect(wide.brandColumnWidth == wide.availableWidth)

        let narrow = layout(width: 320, height: 568)
        #expect(narrow.contentColumnWidth < MarinerResponsiveLayout.contentMaxWidth)
        #expect(narrow.contentColumnWidth == narrow.availableWidth)
    }

    @Test("theme density scales gutters and spacing while preserving column fit")
    func densityRoles() {
        let compact = layout(width: 844, height: 390, density: .compact)
        let comfortable = layout(width: 844, height: 390, density: .comfortable)
        let spacious = layout(width: 844, height: 390, density: .spacious)
        #expect(compact.horizontalMargin < comfortable.horizontalMargin)
        #expect(comfortable.horizontalMargin < spacious.horizontalMargin)
        #expect(compact.sectionSpacing < comfortable.sectionSpacing)
        #expect(comfortable.sectionSpacing < spacious.sectionSpacing)
        for layout in [compact, comfortable, spacious] {
            #expect(layout.isHorizontal)
            #expect(layout.contentColumnWidth >= MarinerResponsiveLayout.minimumContentColumnWidth)
            let total = layout.brandColumnWidth + layout.sectionSpacing + layout.contentColumnWidth
            #expect(total <= layout.availableWidth + 0.001)
        }
        #expect(!layout(width: 540, height: 320, density: .spacious).isHorizontal)
        #expect(layout(width: 568, height: 320, density: .spacious).isHorizontal)
        #expect(layout(width: 568, height: 320, density: .compact).isHorizontal)
    }

    @Test("brand mark scales down on short and narrow viewports without vanishing")
    func brandMarkSizing() {
        let phone = layout(width: 390, height: 844)
        let ipad = layout(width: 834, height: 1194)
        let smallPhone = layout(width: 320, height: 568)
        let landscape = layout(width: 844, height: 390)
        let tiny = layout(width: 200, height: 100)

        let phoneMark = phone.brandMarkSize(preferred: 126)
        #expect(phoneMark > 0 && phoneMark <= 126)
        #expect(ipad.brandMarkSize(preferred: 126) == 126)
        #expect(smallPhone.brandMarkSize(preferred: 126) <= phoneMark)
        let landscapeMark = landscape.brandMarkSize(preferred: 126)
        #expect(landscapeMark > 0 && landscapeMark < phoneMark)
        #expect(tiny.brandMarkSize(preferred: 126) >= 48)
        #expect(tiny.brandMarkSize(preferred: 126) <= 126)
        #expect(MarinerResponsiveLayout().brandMarkSize(preferred: 126) == 126)
        #expect(phone.brandMarkSize(preferred: 96) <= 96)
    }
}
