import Foundation
import MarinerKit
import Testing
@testable import MarinerMac

private func macCollectionPlaylist(
    id: String = "sp1",
    name: String = "Recent",
    rules: String = #"{"kind":"group","conjunction":"and","children":[]}"#,
    sorts: String = #"["added_desc"]"#
) throws -> SmartPlaylist {
    let json = """
    {"id":"\(id)","name":"\(name)","rules":\(rules),"sorts":\(sorts)}
    """
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(SmartPlaylist.self, from: Data(json.utf8))
}

@Suite("Mac collections local navigation and view mode")
struct MacCollectionsNavigationTests {
    @Test("local navigation opens collections and smart playlists and returns to the overview")
    func navigationRoutes() throws {
        var state = MacCollectionsNavigationState()
        #expect(state.route == .overview)

        let collection = CollectionSummary(id: "c1", name: "Favorites", itemCount: 3)
        state.openCollection(collection)
        #expect(state.route == .collection(id: "c1", name: "Favorites"))

        state.backToOverview()
        #expect(state.route == .overview)

        let playlist = try macCollectionPlaylist(id: "sp1", name: "Recent")
        state.openSmartPlaylist(playlist)
        #expect(state.route == .smartPlaylist(id: "sp1", name: "Recent"))

        state.backToOverview()
        let overviewItem = CollectionOverviewItem(
            rawId: "sp2",
            name: "Gems",
            itemCount: nil,
            kind: .smartPlaylist
        )
        state.open(overviewItem)
        #expect(state.route == .smartPlaylist(id: "sp2", name: "Gems"))

        state.backToOverview()
        let manualItem = CollectionOverviewItem(
            rawId: "c2",
            name: "Noir",
            itemCount: 2,
            kind: .collection
        )
        state.open(manualItem)
        #expect(state.route == .collection(id: "c2", name: "Noir"))
    }

    @Test("view mode toggles between grid and list")
    func viewModeToggle() {
        #expect(MacCollectionViewMode.grid.toggled == .list)
        #expect(MacCollectionViewMode.list.toggled == .grid)
        #expect(MacCollectionViewMode.grid.rawValue == "grid")
        #expect(MacCollectionViewMode.list.rawValue == "list")
    }
}

@Suite("Mac collections overview model")
struct MacCollectionsOverviewModelTests {
    private let collection = CollectionSummary(id: "c1", name: "Favorites", itemCount: 4)

    @Test("overview shows loading until both stores settle")
    func loadingStates() {
        let loading = MacCollectionsOverviewModel(
            collections: [],
            playlists: [],
            collectionsLoaded: false,
            playlistsLoaded: false,
            collectionsLoading: true,
            playlistsLoading: false,
            collectionsError: nil,
            playlistsError: nil,
            collectionsMutationError: nil,
            playlistsMutationError: nil,
            sort: .defaultSort
        )
        #expect(loading.presentation == .loading)
        #expect(loading.isInitialLoading)
        #expect(loading.combinedError == nil)

        let partial = MacCollectionsOverviewModel(
            collections: [],
            playlists: [],
            collectionsLoaded: true,
            playlistsLoaded: false,
            collectionsLoading: false,
            playlistsLoading: true,
            collectionsError: nil,
            playlistsError: nil,
            collectionsMutationError: nil,
            playlistsMutationError: nil,
            sort: .defaultSort
        )
        #expect(partial.presentation == .loading)
        #expect(partial.isInitialLoading)

        let empty = MacCollectionsOverviewModel(
            collections: [],
            playlists: [],
            collectionsLoaded: true,
            playlistsLoaded: true,
            collectionsLoading: false,
            playlistsLoading: false,
            collectionsError: nil,
            playlistsError: nil,
            collectionsMutationError: nil,
            playlistsMutationError: nil,
            sort: .defaultSort
        )
        #expect(empty.presentation == .empty)
        #expect(!empty.isInitialLoading)
        #expect(empty.combinedError == nil)
    }

    @Test("overview failure combines store errors until a mutation owns the error")
    func failureAndMutationErrors() {
        let failed = MacCollectionsOverviewModel(
            collections: [],
            playlists: [],
            collectionsLoaded: true,
            playlistsLoaded: true,
            collectionsLoading: false,
            playlistsLoading: false,
            collectionsError: "Collections offline",
            playlistsError: "Playlists offline",
            collectionsMutationError: nil,
            playlistsMutationError: nil,
            sort: .defaultSort
        )
        #expect(failed.presentation == .failed("Collections offline"))
        #expect(failed.combinedError == "Collections offline")

        let playlistFailure = MacCollectionsOverviewModel(
            collections: [collection],
            playlists: [],
            collectionsLoaded: true,
            playlistsLoaded: true,
            collectionsLoading: false,
            playlistsLoading: false,
            collectionsError: nil,
            playlistsError: "Playlists offline",
            collectionsMutationError: nil,
            playlistsMutationError: nil,
            sort: .defaultSort
        )
        #expect(playlistFailure.presentation == .populated)
        #expect(playlistFailure.combinedError == "Playlists offline")

        let mutationOnly = MacCollectionsOverviewModel(
            collections: [],
            playlists: [],
            collectionsLoaded: true,
            playlistsLoaded: true,
            collectionsLoading: false,
            playlistsLoading: false,
            collectionsError: "Old load error",
            playlistsError: nil,
            collectionsMutationError: "Rename failed",
            playlistsMutationError: nil,
            sort: .defaultSort
        )
        #expect(mutationOnly.combinedError == nil)
        #expect(mutationOnly.presentation == .empty)
    }

    @Test("overview merges and sorts manual collections and smart playlists")
    func ordering() throws {
        let secondCollection = CollectionSummary(id: "c2", name: "Alpha", itemCount: 1)
        let playlists = [
            try macCollectionPlaylist(id: "sp1", name: "Zeta"),
            try macCollectionPlaylist(id: "sp2", name: "Beta"),
        ]
        let nameSort = MacCollectionsOverviewModel(
            collections: [collection, secondCollection],
            playlists: playlists,
            collectionsLoaded: true,
            playlistsLoaded: true,
            collectionsLoading: false,
            playlistsLoading: false,
            collectionsError: nil,
            playlistsError: nil,
            collectionsMutationError: nil,
            playlistsMutationError: nil,
            sort: CollectionOverviewSort(field: .name, direction: .asc)
        )
        #expect(nameSort.orderedCards.map(\.name) == ["Alpha", "Beta", "Favorites", "Zeta"])
        #expect(nameSort.orderedCards.map(\.kind) == [.collection, .smartPlaylist, .collection, .smartPlaylist])

        let countDescending = MacCollectionsOverviewModel(
            collections: [collection, secondCollection],
            playlists: playlists,
            collectionsLoaded: true,
            playlistsLoaded: true,
            collectionsLoading: false,
            playlistsLoading: false,
            collectionsError: nil,
            playlistsError: nil,
            collectionsMutationError: nil,
            playlistsMutationError: nil,
            sort: CollectionOverviewSort(field: .count, direction: .desc)
        )
        #expect(countDescending.orderedCards.first?.rawId == "c1")

        let countAscending = MacCollectionsOverviewModel(
            collections: [collection],
            playlists: playlists,
            collectionsLoaded: true,
            playlistsLoaded: true,
            collectionsLoading: false,
            playlistsLoading: false,
            collectionsError: nil,
            playlistsError: nil,
            collectionsMutationError: nil,
            playlistsMutationError: nil,
            sort: CollectionOverviewSort(field: .count, direction: .asc)
        )
        #expect(countAscending.orderedCards.first?.kind == .smartPlaylist)
        #expect(countAscending.orderedCards.last?.rawId == "c1")
    }
}

@Suite("Mac collection action policy")
@MainActor
struct MacCollectionActionPolicyTests {
    private func movie(
        _ id: String = "m1",
        missing: Int? = nil,
        albumId: String? = nil,
        seasonId: String? = nil
    ) -> MediaItem {
        MediaItem(
            id: id,
            libraryId: albumId == nil ? "movies" : "music",
            title: "Arrival",
            seasonId: seasonId,
            albumId: albumId,
            missingSince: missing
        )
    }

    @Test("add to collection requires shared item eligibility and full navigation")
    func addToCollectionVisibility() {
        let film = movie()
        #expect(MacCollectionActionPolicy.showsAddToCollection(item: film, navSet: .full))
        #expect(MacCollectionActionPolicy.showsAddToCollection(item: film, navSet: .simple) == false)
        #expect(MacCollectionActionPolicy.showsAddToCollection(item: film, navSet: .kid) == false)

        let episode = movie("e1", seasonId: "sea1")
        #expect(episode.seasonId == "sea1")
        #expect(
            MacCollectionActionPolicy.showsAddToCollection(item: episode, navSet: .full) == false
        )
        let music = movie("song", albumId: "album")
        #expect(MacCollectionActionPolicy.showsAddToCollection(item: music, navSet: .full))
        let missing = movie("gone", missing: 1_700_000_000)
        #expect(MacCollectionActionPolicy.showsAddToCollection(item: missing, navSet: .full))
    }

    @Test("navigation set falls back to layout and profile restrictions without a theme store")
    func navigationSetFallback() {
        let full = MarinerThemeLayout(navSet: .full)
        let simple = MarinerThemeLayout(navSet: .simple)
        let kid = MarinerThemeLayout(navSet: .kid)

        #expect(
            MacCollectionActionPolicy.navigationSet(
                theme: nil,
                layout: full,
                profileKind: "standard"
            ) == .full
        )
        #expect(
            MacCollectionActionPolicy.navigationSet(
                theme: nil,
                layout: full,
                profileKind: "grandparent"
            ) == .simple
        )
        #expect(
            MacCollectionActionPolicy.navigationSet(
                theme: nil,
                layout: full,
                profileKind: "kid"
            ) == .kid
        )
        #expect(
            MacCollectionActionPolicy.navigationSet(
                theme: nil,
                layout: simple,
                profileKind: "standard"
            ) == .simple
        )
        #expect(
            MacCollectionActionPolicy.navigationSet(
                theme: nil,
                layout: kid,
                profileKind: "standard"
            ) == .kid
        )
        #expect(
            MacCollectionActionPolicy.showsAddToCollection(
                item: movie(),
                theme: nil,
                layout: simple,
                profileKind: "standard"
            ) == false
        )
        #expect(
            MacCollectionActionPolicy.showsAddToCollection(
                item: movie(),
                theme: nil,
                layout: full,
                profileKind: "standard"
            )
        )
    }

    @Test("collection change notification uses a dedicated name")
    func notificationName() {
        #expect(
            Notification.Name.macCollectionsDidChange.rawValue
                == "mariner.macCollectionsDidChange"
        )
    }
}

@Suite("Mac collections presentation labels")
struct MacCollectionsPresentationTests {
    @Test("overview and add-to-collection labels localize in all six locales")
    func localizedLabels() {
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
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let manualLabel = MacCollectionsPresentation.overviewAccessibilityLabel(
                manual,
                strings: strings
            )
            #expect(manualLabel.contains("Noir"))
            #expect(manualLabel.contains(strings.itemCount(3)))

            let smartLabel = MacCollectionsPresentation.overviewAccessibilityLabel(
                smart,
                strings: strings
            )
            #expect(smartLabel.contains("Recent"))
            #expect(smartLabel.contains(strings.collections.smart))

            #expect(
                MacCollectionsPresentation.addToCollectionAccessibilityLabel(
                    collectionName: "Noir",
                    containsTarget: false,
                    strings: strings
                ) == strings.collections.addTo + " Noir"
            )
            #expect(
                MacCollectionsPresentation.addToCollectionAccessibilityLabel(
                    collectionName: "Noir",
                    containsTarget: true,
                    strings: strings
                ) == strings.removeItemLabel("Noir")
            )
            #expect(
                MacCollectionsPresentation.addToCollectionAccessibilityLabel(
                    collectionName: "Noir",
                    containsTarget: nil,
                    strings: strings
                ) == strings.collections.addTo + " Noir"
            )

            for field in CollectionOverviewSortField.allCases {
                let title = MacCollectionsPresentation.sortFieldTitle(field, strings: strings)
                #expect(!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            for direction in CollectionOverviewSortDirection.allCases {
                let title = MacCollectionsPresentation.sortDirectionTitle(
                    direction,
                    strings: strings
                )
                #expect(!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            let sort = CollectionOverviewSort(field: .count, direction: .desc)
            let value = MacCollectionsPresentation.sortAccessibilityValue(sort, strings: strings)
            #expect(value.contains(strings.collections.sortItemCount))
            #expect(value.contains(strings.collections.sortDescending))
            #expect(MacCollectionsPresentation.sortFieldTitle(.name, strings: strings) == strings.collections.sortName)
        }
    }

    @Test("preview labels cover error, loading, empty, one and many matches")
    func previewLabels() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(
                MacCollectionsPresentation.smartPlaylistPreviewLabel(
                    isLoading: false,
                    total: 4,
                    errorMessage: "Nope",
                    strings: strings
                ) == strings.collections.previewFailed
            )
            #expect(
                MacCollectionsPresentation.smartPlaylistPreviewLabel(
                    isLoading: true,
                    total: 4,
                    errorMessage: nil,
                    strings: strings
                ) == strings.collections.previewLoading
            )
            #expect(
                MacCollectionsPresentation.smartPlaylistPreviewLabel(
                    isLoading: false,
                    total: nil,
                    errorMessage: nil,
                    strings: strings
                ) == strings.collections.previewLoading
            )
            #expect(
                MacCollectionsPresentation.smartPlaylistPreviewLabel(
                    isLoading: false,
                    total: 0,
                    errorMessage: nil,
                    strings: strings
                ) == strings.smartPlaylistPreviewCount(0)
            )
            #expect(
                MacCollectionsPresentation.smartPlaylistPreviewLabel(
                    isLoading: false,
                    total: 1,
                    errorMessage: nil,
                    strings: strings
                ) == strings.collections.previewOne
            )
            #expect(
                MacCollectionsPresentation.smartPlaylistPreviewLabel(
                    isLoading: false,
                    total: 7,
                    errorMessage: nil,
                    strings: strings
                ) == strings.smartPlaylistPreviewCount(7)
            )
        }
    }

    @Test("summary lookup names resolve genres, libraries and people")
    func summaryLookups() {
        let genre = Genre(id: "g1", name: "Fallback Name", itemCount: 2, key: "science_fiction")
        let library = MediaLibrary(id: "lib1", name: "Films", type: "movie", itemCount: 2)
        let lookups = MacCollectionsPresentation.smartPlaylistLookups(
            genres: [genre],
            libraries: [library],
            personNames: ["p1": "Ada"],
            strings: .english
        )
        #expect(lookups.genreNames["g1"] == AppStrings.english.genres.scienceFiction)
        #expect(lookups.libraryNames["lib1"] == "Films")
        #expect(lookups.personNames["p1"] == "Ada")

        let summary = SmartPlaylistRuleSummary.summary(
            rules: .object([
                "kind": .string("group"),
                "conjunction": .string("and"),
                "children": .array([
                    .object([
                        "kind": .string("clause"),
                        "field": .string("genre"),
                        "operator": .string("in"),
                        "value": .object([
                            "type": .string("text_list"),
                            "value": .array([.string("g1")]),
                        ]),
                    ]),
                    .object([
                        "kind": .string("clause"),
                        "field": .string("person"),
                        "operator": .string("in"),
                        "value": .object([
                            "type": .string("text_list"),
                            "value": .array([.string("p1")]),
                        ]),
                    ]),
                ]),
            ]),
            strings: .english,
            lookups: lookups
        )
        #expect(summary.contains(AppStrings.english.genres.scienceFiction))
        #expect(summary.contains("Ada"))
    }

    @Test("rule number formatting keeps integers compact and decimals literal")
    func ruleNumberFormatting() {
        #expect(MacCollectionsPresentation.formatRuleNumber(90) == "90")
        #expect(MacCollectionsPresentation.formatRuleNumber(9.5) == "9.5")
        #expect(MacCollectionsPresentation.formatRuleNumber(0) == "0")
        #expect(MacCollectionsPresentation.formatRuleNumber(100) == "100")
    }
}
