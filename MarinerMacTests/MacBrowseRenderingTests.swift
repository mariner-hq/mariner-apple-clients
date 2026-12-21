import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private struct MacBrowseAccentEdgeProfile {
    let leftRows: Int
    let rightRows: Int
}

private func macBrowseAccentEdgeProfile(_ image: CGImage) throws -> MacBrowseAccentEdgeProfile {
    let width = image.width
    let height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let context = try #require(CGContext(
        data: &data,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    func isAccent(_ x: Int, _ y: Int) -> Bool {
        let offset = (y * width + x) * 4
        let red = Int(data[offset])
        let green = Int(data[offset + 1])
        let blue = Int(data[offset + 2])
        return green > 140 && blue > 120 && red < 80
    }
    var minX = width
    var maxX = 0
    var minY = height
    var maxY = 0
    for y in 0..<height {
        for x in 0..<width where isAccent(x, y) {
            minX = min(minX, x)
            maxX = max(maxX, x)
            minY = min(minY, y)
            maxY = max(maxY, y)
        }
    }
    guard minX <= maxX, minY <= maxY else {
        return MacBrowseAccentEdgeProfile(leftRows: 0, rightRows: 0)
    }
    var leftRows = 0
    var rightRows = 0
    for y in minY...maxY {
        if isAccent(minX, y) { leftRows += 1 }
        if isAccent(maxX, y) { rightRows += 1 }
    }
    return MacBrowseAccentEdgeProfile(leftRows: leftRows, rightRows: rightRows)
}

@Suite("Mac browse rendering smoke", .serialized)
@MainActor
struct MacBrowseRenderingTests {
    private func sampleRows() -> [MacBrowseRowModel] {
        [
            MacBrowseRowModel(
                id: "film-1",
                data: MacLibraryPosterData(
                    id: "film-1",
                    title: "Arrival",
                    subtitle: "2016",
                    artPath: nil,
                    aspect: 2.0 / 3.0,
                    progress: 0.4
                ),
                target: .item("film-1")
            ),
            MacBrowseRowModel(
                id: "show-1",
                data: MacLibraryPosterData(
                    id: "show-1",
                    title: "Harbor Lights",
                    subtitle: "TV · 2020 · 8 episodes",
                    artPath: nil,
                    aspect: 2.0 / 3.0,
                    progress: nil
                ),
                target: .show("show-1")
            ),
        ]
    }

    private func sampleDraft() throws -> MacBrowseFilterDraft {
        var draft = MacBrowseFilterDraft()
        let root = draft.root.id
        let genreCandidate = draft.addClause(toGroup: root, field: .genre)
        let genre = try #require(genreCandidate)
        draft.updateClause(id: genre) { $0.list = ["g1"] }
        let nestedCandidate = draft.addGroup(toGroup: root)
        let nested = try #require(nestedCandidate)
        draft.setConjunction(groupID: nested, conjunction: .or)
        let title = try #require(draft.group(id: nested)?.children.first?.id)
        draft.updateClause(id: title) { $0.text = "Harbor" }
        let yearCandidate = draft.addClause(toGroup: nested, field: .year)
        let year = try #require(yearCandidate)
        draft.updateClause(id: year) { $0.text = "2020" }
        return draft
    }

    @Test("grid and list results render in LTR, Arabic RTL and accessibility sizes")
    func resultsRendering() throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "http://mariner.test:7797")))
        let rows = sampleRows()

        func render(
            isList: Bool,
            locale: AppLocale,
            size: DynamicTypeSize
        ) throws -> CGImage {
            let view = MacBrowseResultsView(
                rows: rows,
                isListView: isList,
                client: client,
                onOpen: { _ in }
            )
            .environment(\.locale, Locale(identifier: locale.rawValue))
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, size)
            .marinerThemeContext(.marinerDark)
            .frame(width: 520)
            .background(MarinerPalette.background)
            return try macTestRenderImage(view)
        }

        let grid = try render(isList: false, locale: .en, size: .large)
        let gridRTL = try render(isList: false, locale: .ar, size: .large)
        let gridAccessible = try render(isList: false, locale: .en, size: .accessibility3)
        let list = try render(isList: true, locale: .en, size: .large)
        let listRTL = try render(isList: true, locale: .ar, size: .large)

        #expect(grid.width == 520)
        #expect(gridRTL.width == 520)
        #expect(gridAccessible.width == 520)
        #expect(list.width == 520)
        #expect(listRTL.width == 520)
        #expect(grid.height > 120)
        #expect(gridAccessible.height >= grid.height)
        #expect(list.height > 80)
        #expect(listRTL.height >= list.height)
    }

    @Test("active chips and recursive filter sheet render in RTL and accessibility sizes")
    func controlsRendering() throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "http://mariner.test:7797")))
        let draft = try sampleDraft()

        func renderChips(locale: AppLocale, size: DynamicTypeSize) throws -> CGImage {
            let view = MacBrowseActiveFilterChips(
                draft: draft,
                lookups: SmartPlaylistLookupNames(genreNames: ["g1": "Drama"]),
                onRemove: { _ in },
                onClear: {}
            )
            .environment(\.locale, Locale(identifier: locale.rawValue))
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, size)
            .marinerThemeContext(.marinerDark)
            .frame(width: 480, alignment: .leading)
            .background(MarinerPalette.background)
            return try macTestRenderImage(view)
        }

        let chips = try renderChips(locale: .en, size: .large)
        let chipsRTL = try renderChips(locale: .ar, size: .large)
        let chipsAccessible = try renderChips(locale: .en, size: .accessibility3)
        #expect(chips.width == 480)
        #expect(chipsRTL.width == 480)
        #expect(chips.height >= 40)
        #expect(chipsAccessible.height >= chips.height)

        let sheet = MacBrowseFilterSheet(
            draft: draft,
            client: client,
            libraries: [MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 2)],
            onApply: { _ in }
        )
        .environment(\.locale, Locale(identifier: "ar"))
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.dynamicTypeSize, .accessibility2)
        .marinerThemeContext(.marinerDark)
        .frame(width: 820, height: 700)
        let sheetImage = try macTestRenderImage(sheet)
        #expect(sheetImage.width == 820)
        #expect(sheetImage.height == 700)
    }

    @Test("pinned filter sheet validates the composed base filter, shows the localized error and retains the draft")
    func filterSheetComposedValidation() async throws {
        let base = LibrarySection.movie.filterNode
        var draft = MacBrowseFilterDraft()
        let titleCandidate = draft.addClause(toGroup: draft.root.id, field: .title)
        let titleID = try #require(titleCandidate)
        draft.updateClause(id: titleID) { $0.text = "Draft remains" }
        var parent = draft.root.id
        for _ in 0..<SmartPlaylistDraft.maximumGroupDepth {
            let nextCandidate = draft.addGroup(toGroup: parent)
            parent = try #require(nextCandidate)
        }
        for row in draft.displayRows() {
            guard case let .clause(clause, _, _) = row.kind, clause.text.isEmpty else { continue }
            draft.updateClause(id: clause.id) { $0.text = "Nested value" }
        }
        #expect(draft.validationIssue() == nil)
        #expect(draft.validationIssue(including: base) == .groupTooDeep)

        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797"))
        )
        let strings = AppStrings.forLocale(.en)
        let sheet = MacBrowseFilterSheet(
            draft: draft,
            section: .movie,
            baseFilter: base,
            client: client,
            onApply: { _ in
                Issue.record("Invalid composed filter must not apply")
            }
        )
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.dynamicTypeSize, .large)
        .marinerThemeContext(.marinerDark)
        .frame(width: 900, height: 800)
        let host = MacPartyHost(
            root: sheet,
            size: CGSize(width: 900, height: 800)
        )
        defer { host.tearDown() }

        try await macPartyWait("composed filter validation banner and retained draft") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.browse.validationGeneric)
                && snapshot.contains("Draft remains")
        }
        try await host.settle()
        #expect(host.isEnabled(label: strings.browse.apply) == false)
        #expect(host.accessibilitySnapshot().contains("Draft remains"))
    }

    @Test("shared filter and sort controls stay labeled, 44pt and mirrored in both directions")
    func filterSortControlGeometry() async throws {
        for locale in [AppLocale.en, .ar] {
            let strings = AppStrings.forLocale(locale)
            let store = BrowseStore(scope: .genre(id: "g1"), sort: .titleAsc)
            let state = MacBrowseFilterSortState(defaultSort: .titleAsc)
            let content = HStack(spacing: MarinerSpacing.sm) {
                MacBrowseFilterSortToolbarButtons(state: state, store: store)
            }
            .environment(\.locale, locale.foundationLocale)
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, .large)
            .marinerThemeContext(.marinerDark)
            .frame(width: 220, height: 100)
            .background(MarinerPalette.background)
            let host = MacHostedAXHost(
                root: AnyView(content),
                size: CGSize(width: 220, height: 100)
            )
            defer { host.tearDown() }
            try await macHostedAXWait("filter and sort controls \(locale.rawValue)") {
                host.frame(label: strings.browse.filters) != nil
                    && host.frame(label: strings.browse.sortTitles) != nil
            }
            try await host.settle()
            let window = try #require(host.windowFrame())
            let filter = try #require(host.frame(label: strings.browse.filters))
            let sort = try #require(host.frame(label: strings.browse.sortTitles))
            #expect(filter.width >= 44 && filter.height >= 44)
            #expect(sort.width >= 44 && sort.height >= 44)
            #expect(filter.minX >= window.minX - 1 && filter.maxX <= window.maxX + 1)
            #expect(sort.minX >= window.minX - 1 && sort.maxX <= window.maxX + 1)
            #expect(!filter.intersects(sort))
            if locale == .en {
                #expect(filter.midX < sort.midX)
            } else {
                #expect(filter.midX > sort.midX)
            }
        }
    }

    @Test("filter sheet fits a 760pt Easy Reading host in both directions")
    func filterSheetEasyReadingGeometry() async throws {
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797"))
        )
        let draft = try sampleDraft()
        let sheetSize = CGSize(width: 760, height: 620)
        for locale in [AppLocale.en, .ar] {
            let strings = AppStrings.forLocale(locale)
            let root = MacBrowseFilterSheet(
                draft: draft,
                client: client,
                libraries: [MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 2)],
                onApply: { _ in }
            )
            .environment(\.locale, locale.foundationLocale)
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, .large)
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: true))
            .marinerThemeContext(.marinerDark)
            .frame(width: sheetSize.width, height: sheetSize.height)
            .background(MarinerPalette.background)
            let host = MacHostedAXHost(root: AnyView(root), size: sheetSize)
            defer { host.tearDown() }
            let labels = [
                strings.browse.apply,
                strings.browse.clearAll,
                strings.collections.cancel,
                strings.common.close,
            ]
            try await macHostedAXWait("filter sheet controls \(locale.rawValue)") {
                labels.allSatisfy { host.frame(label: $0) != nil }
            }
            try await host.settle()
            let window = try #require(host.windowFrame())
            #expect(abs(window.width - sheetSize.width) <= 1)
            #expect(abs(window.height - sheetSize.height) <= 1)
            for label in labels {
                let frame = try #require(host.frame(label: label))
                #expect(frame.width >= 44, "\(locale.rawValue) \(label) \(frame)")
                #expect(frame.height >= 44, "\(locale.rawValue) \(label) \(frame)")
                #expect(
                    frame.minX >= window.minX - 1 && frame.maxX <= window.maxX + 1,
                    "\(locale.rawValue) \(label) \(frame) window \(window)"
                )
                #expect(
                    frame.minY >= window.minY - 1 && frame.maxY <= window.maxY + 1,
                    "\(locale.rawValue) \(label) \(frame) window \(window)"
                )
            }
        }
    }

    @Test("selected pill edges stay smooth without stroke protrusions")
    func pillEdgeProtrusions() throws {
        let pill = MacPillChoiceChip(title: "People", selected: true, action: {})
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.dynamicTypeSize, .large)
            .marinerThemeContext(.marinerDark)
            .padding(20)
            .background(MarinerPalette.background)
        let image = try macTestRenderImage(pill)
        let profile = try macBrowseAccentEdgeProfile(image)
        #expect(profile.leftRows > 0 && profile.rightRows > 0)
        #expect(profile.leftRows <= 16, "\(profile)")
        #expect(profile.rightRows <= 16, "\(profile)")
    }
}
