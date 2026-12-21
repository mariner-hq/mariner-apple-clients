import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private struct MacCollectionRuleRenderProbe: View {
    @State private var draft: SmartPlaylistDraft
    @State private var personQuery = ""
    let options: MacRuleEditorOptions

    init(playlist: SmartPlaylist?, options: MacRuleEditorOptions) {
        self.options = options
        _draft = State(initialValue: SmartPlaylistDraft(playlist))
    }

    var body: some View {
        if case let .group(group) = draft.root.kind {
            MacRuleGroupEditorView(
                group: group,
                depth: 0,
                isRoot: true,
                groupNumber: nil,
                options: options,
                draft: $draft,
                personQuery: $personQuery
            )
        }
    }
}

@Suite("Mac collections rendering smoke")
@MainActor
struct MacCollectionRenderingTests {
    private let richRules = """
    {
      "kind": "group",
      "conjunction": "and",
      "children": [
        {
          "kind": "clause",
          "field": "title",
          "operator": "contains",
          "value": {"type": "text", "value": "Harbor"}
        },
        {
          "kind": "clause",
          "field": "kind",
          "operator": "in",
          "value": {"type": "text_list", "value": ["movie", "tv"]}
        },
        {
          "kind": "clause",
          "field": "person",
          "operator": "in",
          "value": {"type": "text_list", "value": ["p1"]}
        },
        {
          "kind": "clause",
          "field": "provider_score",
          "operator": "gte",
          "value": {
            "type": "provider_score",
            "value": {"provider": "tmdb", "metric": "user_rating", "threshold": 80}
          }
        },
        {
          "kind": "group",
          "conjunction": "or",
          "children": [
            {
              "kind": "clause",
              "field": "mariner_score",
              "operator": "gte",
              "value": {"type": "float", "value": 90}
            }
          ]
        },
        {
          "kind": "future_rule",
          "payload": {"x": 1}
        }
      ]
    }
    """

    private func decodedPlaylist() throws -> SmartPlaylist {
        let json = """
        {"id":"sp1","name":"Recent","rules":\(richRules),"sorts":"added_desc,custom_sort"}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SmartPlaylist.self, from: Data(json.utf8))
    }

    private func options() -> MacRuleEditorOptions {
        MacRuleEditorOptions(
            genres: [
                MacCollectionChoice(
                    id: "g1",
                    label: AppStrings.english.genres.scienceFiction
                ),
            ],
            libraries: [MacCollectionChoice(id: "lib1", label: "Films")],
            personNames: ["p1": "Ada"],
            peopleResults: [Person(id: "p2", name: "Grace", creditCount: 2)]
        )
    }

    private func render<V: View>(
        _ view: V,
        locale: AppLocale,
        size: DynamicTypeSize,
        width: CGFloat
    ) throws -> CGImage {
        let styled = view
            .environment(\.locale, Locale(identifier: locale.rawValue))
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, size)
            .marinerThemeContext(.marinerDark)
            .frame(width: width)
            .background(MarinerPalette.background)
        let renderer = ImageRenderer(content: styled)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    @Test("overview cards render in left-to-right, right-to-left and accessibility sizes")
    func overviewCardsRender() throws {
        let manual = CollectionOverviewItem(
            rawId: "c1",
            name: "Noir",
            itemCount: 3,
            kind: .collection
        )
        let smart = CollectionOverviewItem(
            rawId: "sp1",
            name: "Recent",
            itemCount: nil,
            kind: .smartPlaylist
        )
        let manualView = MacCollectionOverviewCard(item: manual, strings: .english)
        let smartView = MacCollectionOverviewCard(item: smart, strings: .english)
        let standard = try render(manualView, locale: .en, size: .large, width: 240)
        let rtl = try render(
            MacCollectionOverviewCard(item: smart, strings: .arabic),
            locale: .ar,
            size: .large,
            width: 240
        )
        let accessible = try render(manualView, locale: .en, size: .accessibility3, width: 240)
        let smartAccessible = try render(smartView, locale: .fr, size: .large, width: 240)

        #expect(standard.width == 240)
        #expect(rtl.width == 240)
        #expect(accessible.width == 240)
        #expect(smartAccessible.width == 240)
        #expect(standard.height >= 156)
        #expect(rtl.height >= 156)
        #expect(accessible.height >= standard.height)
    }

    @Test("entry rows and rule editors render across locales and accessibility sizes")
    func entryRowAndRuleEditorRender() throws {
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797"))
        )
        let rowData = MacLibraryPosterData(
            id: "m1",
            title: "Arrival",
            subtitle: "2016",
            artPath: nil,
            aspect: 2.0 / 3.0,
            progress: nil
        )
        let row = MacCollectionEntryRow(data: rowData, client: client, onOpen: {})
        let rowStandard = try render(row, locale: .en, size: .large, width: 520)
        let rowRTL = try render(row, locale: .ar, size: .large, width: 520)
        let rowAccessible = try render(row, locale: .en, size: .accessibility3, width: 520)
        #expect(rowStandard.width == 520)
        #expect(rowRTL.width == 520)
        #expect(rowAccessible.width == 520)
        #expect(rowStandard.height >= 84)
        #expect(rowAccessible.height >= rowStandard.height)

        let playlist = try decodedPlaylist()
        let probe = MacCollectionRuleRenderProbe(playlist: playlist, options: options())
        let standard = try render(probe, locale: .en, size: .large, width: 460)
        let rtl = try render(probe, locale: .ar, size: .large, width: 460)
        let accessible = try render(probe, locale: .en, size: .accessibility2, width: 460)
        #expect(standard.width == 460)
        #expect(rtl.width == 460)
        #expect(accessible.width == 460)
        #expect(standard.height > 200)
        #expect(rtl.height > 200)
        #expect(accessible.height > 200)
    }

    @Test("item detail actions wrap onto new lines at narrow widths and accessibility sizes")
    func itemDetailActionsWrap() throws {
        let item = MediaItem(
            id: "long-film",
            libraryId: "movies",
            title: "The Extraordinarily Long Voyage of the Harbor",
            year: 2021
        )
        let actions = MacItemDetailActionButtons(
            item: item,
            isFavorite: false,
            isUpdatingFavorite: false,
            showsPlay: true,
            showsDownload: true,
            showsAddToCollection: true,
            onPlay: {},
            onFavorite: {},
            onDownload: {},
            onAddToCollection: {}
        )
        let wide = try render(actions, locale: .en, size: .large, width: 820)
        let narrow = try render(actions, locale: .en, size: .large, width: 260)
        let arabicNarrow = try render(actions, locale: .ar, size: .large, width: 260)
        let accessible = try render(actions, locale: .de, size: .accessibility3, width: 260)
        #expect(wide.width == 820)
        #expect(narrow.width == 260)
        #expect(arabicNarrow.width == 260)
        #expect(accessible.width == 260)
        #expect(wide.height < narrow.height)
        #expect(accessible.height >= narrow.height)
        #expect(accessible.height > wide.height)
        #expect(arabicNarrow.height > 0)
    }

    @Test("collection action buttons wrap long localized labels at narrow widths")
    func collectionActionLabelWrapping() throws {
        let strings = AppStrings.german
        let title = strings.collections.addToCollection
        let button = MacCollectionActionButton(
            title: title,
            symbol: "rectangle.stack.badge.plus",
            primary: false,
            accessibilityLabel: title,
            action: {}
        )
        let wide = try render(button, locale: .de, size: .large, width: 420)
        let narrow = try render(button, locale: .de, size: .large, width: 140)
        let accessible = try render(button, locale: .de, size: .accessibility3, width: 140)
        #expect(wide.width == 420)
        #expect(narrow.width == 140)
        #expect(accessible.width == 140)
        #expect(narrow.height > wide.height)
        #expect(accessible.height >= narrow.height)
    }

    @Test("all six locales resolve localized collection screen copy")
    func sixLocaleCopy() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let values = [
                strings.collections.title,
                strings.collections.new,
                strings.collections.newPlaylist,
                strings.collections.addToCollection,
                strings.collections.deleteConfirm,
                strings.collections.autoUpdating,
                strings.smartPlaylists.title,
                strings.smartPlaylists.edit,
                strings.smartPlaylists.deleteConfirm,
                strings.collections.previewFailed,
                strings.collections.ruleFieldProviderScore,
                strings.smartPlaylistSortFieldLabel(.marinerScore),
            ]
            for value in values {
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
