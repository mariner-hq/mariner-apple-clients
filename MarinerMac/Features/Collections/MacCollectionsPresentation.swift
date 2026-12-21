import Foundation
import MarinerKit
import SwiftUI

/// Local presentation-only route inside the Collections sidebar destination.
/// Media rows still call back into the shell to push `MacMediaTarget` values
/// onto the shared path.
enum MacCollectionsRoute: Equatable, Sendable {
    case overview
    case collection(id: String, name: String)
    case smartPlaylist(id: String, name: String)
}

/// Self-contained navigation state for Collections. Opening a collection or
/// smart playlist never mutates the shell's bound `[MacMediaTarget]` path.
struct MacCollectionsNavigationState: Equatable, Sendable {
    private(set) var route: MacCollectionsRoute = .overview

    mutating func open(_ item: CollectionOverviewItem) {
        switch item.kind {
        case .collection:
            route = .collection(id: item.rawId, name: item.name)
        case .smartPlaylist:
            route = .smartPlaylist(id: item.rawId, name: item.name)
        }
    }

    mutating func openCollection(_ collection: CollectionSummary) {
        route = .collection(id: collection.id, name: collection.name)
    }

    mutating func openSmartPlaylist(_ playlist: SmartPlaylist) {
        route = .smartPlaylist(id: playlist.id, name: playlist.name)
    }

    mutating func backToOverview() {
        route = .overview
    }
}

enum MacCollectionViewMode: String, Sendable, Hashable {
    case grid
    case list

    var toggled: MacCollectionViewMode {
        self == .grid ? .list : .grid
    }
}

enum MacCollectionsOverviewPresentation: Equatable, Sendable {
    case loading
    case failed(String)
    case empty
    case populated
}

/// Pure overview derivation mirroring the iOS combined Collections screen.
struct MacCollectionsOverviewModel: Equatable, Sendable {
    let cards: [CollectionOverviewItem]
    let orderedCards: [CollectionOverviewItem]
    let combinedError: String?
    let isInitialLoading: Bool
    let presentation: MacCollectionsOverviewPresentation

    init(
        collections: [CollectionSummary],
        playlists: [SmartPlaylist],
        collectionsLoaded: Bool,
        playlistsLoaded: Bool,
        collectionsLoading: Bool,
        playlistsLoading: Bool,
        collectionsError: String?,
        playlistsError: String?,
        collectionsMutationError: String?,
        playlistsMutationError: String?,
        sort: CollectionOverviewSort
    ) {
        let cards = CollectionOverview.items(collections: collections, playlists: playlists)
        let ordered = CollectionOverview.sorted(cards, by: sort)
        let combinedError: String?
        if collectionsMutationError != nil || playlistsMutationError != nil {
            combinedError = nil
        } else if collections.isEmpty, let error = collectionsError {
            combinedError = error
        } else if playlists.isEmpty, let error = playlistsError {
            combinedError = error
        } else {
            combinedError = collectionsError ?? playlistsError
        }
        let storesLoaded = collectionsLoaded && playlistsLoaded
        let storesLoading = collectionsLoading || playlistsLoading
        let isInitialLoading = cards.isEmpty
            && combinedError == nil
            && (!storesLoaded || storesLoading)
        let presentation: MacCollectionsOverviewPresentation
        if !cards.isEmpty {
            presentation = .populated
        } else if isInitialLoading {
            presentation = .loading
        } else if let combinedError {
            presentation = .failed(combinedError)
        } else {
            presentation = .empty
        }
        self.cards = cards
        self.orderedCards = ordered
        self.combinedError = combinedError
        self.isInitialLoading = isInitialLoading
        self.presentation = presentation
    }
}

extension Notification.Name {
    /// Posted after a collection membership or collection list mutation so
    /// mounted overview and detail surfaces refresh their shared stores.
    static let macCollectionsDidChange = Notification.Name("mariner.macCollectionsDidChange")
}

/// Item detail add-to-collection visibility: shared item eligibility plus the
/// shell's full-navigation policy. Collections stay hidden for simple and kid
/// navigation sets and for episodes that have no collection membership.
@MainActor
enum MacCollectionActionPolicy {
    static func navigationSet(
        theme: ThemeStore?,
        layout: MarinerThemeLayout,
        profileKind: String
    ) -> MarinerNavSet {
        if let theme {
            return theme.navigationSet(profileKind: profileKind)
        }
        if profileKind == "kid" { return .kid }
        if profileKind == "grandparent", layout.navSet == .full { return .simple }
        return layout.navSet
    }

    static func showsAddToCollection(item: MediaItem, navSet: MarinerNavSet) -> Bool {
        let fullNavigation = MacLibraryNavigationPolicy
            .primaryDestinations(for: navSet)
            .contains(.collections)
        return fullNavigation
            && MacDetailActionPolicy.itemEligibility(item: item).canAddToCollection
    }

    static func showsAddToCollection(
        item: MediaItem,
        theme: ThemeStore?,
        layout: MarinerThemeLayout,
        profileKind: String
    ) -> Bool {
        showsAddToCollection(
            item: item,
            navSet: navigationSet(theme: theme, layout: layout, profileKind: profileKind)
        )
    }
}

/// Pure gate for the item-detail add-to-collection action. Eligibility comes
/// from the shared `ItemActionEligibility` rules while visibility follows the
/// shell's full-navigation destination policy.
enum MacCollectionAddPolicy {
    static func showsAction(
        eligibility: ItemActionEligibility,
        navigationSet: MarinerNavSet
    ) -> Bool {
        guard eligibility.canAddToCollection else { return false }
        return MacLibraryNavigationPolicy.allowedDestinations(for: navigationSet)
            .contains(.collections)
    }

    static func showsAction(
        item: MediaItem,
        libraryType: String? = nil,
        navigationSet: MarinerNavSet
    ) -> Bool {
        showsAction(
            eligibility: ItemActionEligibility(
                item: item,
                libraryType: libraryType,
                hasLocalCopy: false
            ),
            navigationSet: navigationSet
        )
    }
}

/// Pure label and formatting helpers shared by the macOS Collections views.
enum MacCollectionsPresentation {
    static func overviewAccessibilityLabel(
        _ item: CollectionOverviewItem,
        strings: AppStrings
    ) -> String {
        let detail: String
        switch item.kind {
        case .smartPlaylist:
            detail = strings.collections.smart
        case .collection:
            detail = item.itemCount.map(strings.itemCount) ?? ""
        }
        if detail.isEmpty {
            return item.name
        }
        return "\(item.name), \(detail)"
    }

    static func sortFieldTitle(
        _ field: CollectionOverviewSortField,
        strings: AppStrings
    ) -> String {
        switch field {
        case .name: strings.collections.sortName
        case .count: strings.collections.sortItemCount
        }
    }

    static func sortDirectionTitle(
        _ direction: CollectionOverviewSortDirection,
        strings: AppStrings
    ) -> String {
        switch direction {
        case .asc: strings.collections.sortAscending
        case .desc: strings.collections.sortDescending
        }
    }

    static func sortAccessibilityValue(
        _ sort: CollectionOverviewSort,
        strings: AppStrings
    ) -> String {
        "\(sortFieldTitle(sort.field, strings: strings)), \(sortDirectionTitle(sort.direction, strings: strings))"
    }

    static func smartPlaylistPreviewLabel(
        isLoading: Bool,
        total: Int?,
        errorMessage: String?,
        strings: AppStrings
    ) -> String {
        if errorMessage != nil { return strings.collections.previewFailed }
        if isLoading || total == nil { return strings.collections.previewLoading }
        return strings.smartPlaylistPreviewCount(total ?? 0)
    }

    static func addToCollectionAccessibilityLabel(
        collectionName: String,
        containsTarget: Bool?,
        strings: AppStrings
    ) -> String {
        if containsTarget == true {
            return strings.removeItemLabel(collectionName)
        }
        return strings.collections.addTo + " " + collectionName
    }

    static func smartPlaylistLookups(
        genres: [Genre],
        libraries: [MediaLibrary],
        personNames: [String: String],
        strings: AppStrings
    ) -> SmartPlaylistLookupNames {
        var genreNames: [String: String] = [:]
        for genre in genres {
            genreNames[genre.id] = strings.genreName(genre)
        }
        var libraryNames: [String: String] = [:]
        for library in libraries {
            libraryNames[library.id] = library.name
        }
        return SmartPlaylistLookupNames(
            genreNames: genreNames,
            libraryNames: libraryNames,
            personNames: personNames
        )
    }

    static func formatRuleNumber(_ number: Double) -> String {
        if number.isFinite, number == number.rounded(), abs(number) < Double(Int.max) {
            return String(Int(number))
        }
        return String(number)
    }
}

/// Session-fenced entry points used by every Collections task and action so
/// retired clients never load, mutate, refresh or expire a newer session.
@MainActor
enum MacCollectionSessionGate {
    static func isCurrent(
        _ session: SessionStore.Session,
        in sessionStore: SessionStore
    ) -> Bool {
        sessionStore.isCurrent(session.client)
    }

    static func ifCurrent(
        _ session: SessionStore.Session,
        in sessionStore: SessionStore,
        perform operation: @MainActor () async -> Void
    ) async {
        guard isCurrent(session, in: sessionStore) else { return }
        await operation()
    }

    static func handleExpiry(
        for session: SessionStore.Session,
        in sessionStore: SessionStore
    ) {
        guard isCurrent(session, in: sessionStore) else { return }
        sessionStore.handleUnauthorized(for: session.client)
    }
}
