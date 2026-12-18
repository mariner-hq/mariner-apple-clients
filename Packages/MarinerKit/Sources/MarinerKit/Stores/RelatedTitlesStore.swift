import Foundation
import Observation

/// Loads the optional "More like this" row for item, show and season detail.
/// Mirrors the server WebUI rules without blocking primary detail content:
/// movies recommend same-genre movies, music recommends same-genre music,
/// episodes/shows/seasons recommend other shows in the same library, and the
/// current title never appears in its own row.
@MainActor
@Observable
public final class RelatedTitlesStore {
    public static let maxTitles = 20
    static let genreFetchLimit = 24
    static let showFetchLimit = maxTitles + 1

    public private(set) var items: [RelatedTitle] = []
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    private var activeKey: String?

    public init() {}

    public func load(item: MediaItem, client: MarinerClient, force: Bool = false) async {
        let key = "item:\(item.id)"
        if !force, activeKey == key, hasLoaded { return }
        await load(key: key) {
            try await Self.fetchRelated(item: item, client: client)
        }
    }

    public func load(show: Show, client: MarinerClient, force: Bool = false) async {
        let key = "show:\(show.id)"
        if !force, activeKey == key, hasLoaded { return }
        await load(key: key) {
            try await Self.fetchRelated(show: show, client: client)
        }
    }

    public func load(season: SeasonDetail, client: MarinerClient, force: Bool = false) async {
        let key = "season:\(season.season.id)"
        if !force, activeKey == key, hasLoaded { return }
        await load(key: key) {
            try await Self.fetchRelated(season: season, client: client)
        }
    }

    private func load(key: String, operation: () async throws -> [RelatedTitle]) async {
        guard let requestId = loadState.startRequest() else { return }
        if activeKey != key {
            activeKey = key
            items = []
            hasLoaded = false
        }
        let outcome = await StoreOperation.cancellable { try await operation() }
        guard loadState.finishRequest(requestId), activeKey == key else { return }
        guard let outcome else { return }
        if let value = outcome.applyPrimary(to: &loadState) {
            items = value
            hasLoaded = true
        }
    }

    private static func fetchRelated(item: MediaItem, client: MarinerClient) async throws -> [RelatedTitle] {
        if let seasonId = item.seasonId?.trimmedNonEmpty {
            let season = try await client.season(id: seasonId)
            return try await fetchShows(
                libraryId: item.libraryId,
                excludingShowId: season.show.id,
                client: client
            )
        }
        guard let genreId = item.genres?.first?.id.trimmedNonEmpty else { return [] }
        let page = try await client.browse(
            BrowseRequest(scope: .genre(id: genreId), limit: genreFetchLimit)
        )
        return relatedItems(
            from: page.items,
            currentItemId: item.id,
            isMusic: item.albumId != nil
        )
    }

    private static func fetchRelated(show: Show, client: MarinerClient) async throws -> [RelatedTitle] {
        try await fetchShows(libraryId: show.libraryId, excludingShowId: show.id, client: client)
    }

    private static func fetchRelated(season: SeasonDetail, client: MarinerClient) async throws -> [RelatedTitle] {
        let show = try await client.show(id: season.show.id)
        return try await fetchShows(
            libraryId: show.show.libraryId,
            excludingShowId: show.show.id,
            client: client
        )
    }

    private static func fetchShows(
        libraryId: String,
        excludingShowId: String,
        client: MarinerClient
    ) async throws -> [RelatedTitle] {
        guard let libraryId = libraryId.trimmedNonEmpty else { return [] }
        let shows = try await client.shows(libraryId: libraryId, limit: showFetchLimit)
        return shows
            .filter { $0.id != excludingShowId }
            .prefix(maxTitles)
            .map { show in
                RelatedTitle(
                    id: show.id,
                    kind: .show,
                    title: show.displayTitle,
                    year: show.year,
                    posterUrl: show.posterUrl
                )
            }
    }

    private static func relatedItems(
        from entries: [LibraryEntry],
        currentItemId: String,
        isMusic: Bool
    ) -> [RelatedTitle] {
        Array(entries
            .compactMap { entry -> RelatedTitle? in
                let item: MediaItem
                let kind: RelatedTitle.Kind
                switch (entry, isMusic) {
                case let (.movie(value), false):
                    item = value
                    kind = .movie
                case let (.music(value), true):
                    item = value
                    kind = .music
                default:
                    return nil
                }
                guard item.id != currentItemId else { return nil }
                return RelatedTitle(
                    id: item.id,
                    kind: kind,
                    title: item.displayTitle,
                    year: item.year,
                    posterUrl: item.posterUrl
                )
            }
            .prefix(maxTitles))
    }
}
