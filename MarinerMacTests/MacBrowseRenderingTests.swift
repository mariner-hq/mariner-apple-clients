import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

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
}
