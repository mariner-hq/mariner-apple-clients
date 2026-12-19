import Foundation
import Observation

/// The detail source that determines a related-titles row.
public enum RelatedTitlesSource: Sendable, Hashable {
    case item(MediaItem)
    case show(Show)
    case season(SeasonDetail)
}

/// Loads the optional "More like this" row for movie, show and season detail.
/// Mirrors the server WebUI rules without blocking primary detail content:
/// movies recommend same-genre movies, episodes/shows/seasons recommend other
/// shows in the same library, music is excluded, and the current title never
/// appears in its own row.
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

    private var activeKey: CacheKey?

    public init() {}

    /// True when the store's current row belongs to this client's namespace
    /// and query identity. Views use this to avoid showing a previous row
    /// while a replacement source task is starting.
    public func matches(_ source: RelatedTitlesSource, client: MarinerClient) -> Bool {
        activeKey == Self.cacheKey(for: source, client: client)
    }

    public func load(
        _ source: RelatedTitlesSource,
        client: MarinerClient,
        force: Bool = false
    ) async {
        let key = Self.cacheKey(for: source, client: client)
        if !force, activeKey == key, hasLoaded { return }
        guard let requestId = loadState.startRequest() else { return }
        if activeKey != key {
            activeKey = key
            items = []
            hasLoaded = false
        }
        let outcome = await StoreOperation.cancellable {
            try await self.fetch(source, client: client, requestId: requestId, key: key)
        }
        guard loadState.finishRequest(requestId), activeKey == key else { return }
        guard let outcome else { return }
        if let value = outcome.applyPrimary(to: &loadState) {
            items = value
            hasLoaded = true
        }
    }

    private func fetch(
        _ source: RelatedTitlesSource,
        client: MarinerClient,
        requestId: UUID,
        key: CacheKey
    ) async throws -> [RelatedTitle] {
        switch source {
        case let .item(item):
            // Music is explicitly excluded and never issues a related request.
            if item.albumId != nil { return [] }
            if let seasonId = item.seasonId?.trimmedNonEmpty {
                guard let libraryId = item.libraryId.trimmedNonEmpty else { return [] }
                try requireCurrent(requestId, key: key)
                let season = try await client.season(id: seasonId)
                try requireCurrent(requestId, key: key)
                let shows = try await client.shows(libraryId: libraryId, limit: Self.showFetchLimit)
                return Self.relatedShows(from: shows, excludingId: season.show.id)
            }
            guard let genreId = item.genres?.first?.id.trimmedNonEmpty else { return [] }
            try requireCurrent(requestId, key: key)
            let page = try await client.browse(
                BrowseRequest(scope: .genre(id: genreId), limit: Self.genreFetchLimit)
            )
            return Self.relatedMovies(from: page.items, currentItemId: item.id)

        case let .show(show):
            guard let libraryId = show.libraryId.trimmedNonEmpty else { return [] }
            try requireCurrent(requestId, key: key)
            let shows = try await client.shows(libraryId: libraryId, limit: Self.showFetchLimit)
            return Self.relatedShows(from: shows, excludingId: show.id)

        case let .season(season):
            guard let showId = season.show.id.trimmedNonEmpty else { return [] }
            try requireCurrent(requestId, key: key)
            let show = try await client.show(id: showId)
            guard let libraryId = show.show.libraryId.trimmedNonEmpty else { return [] }
            try requireCurrent(requestId, key: key)
            let shows = try await client.shows(libraryId: libraryId, limit: Self.showFetchLimit)
            return Self.relatedShows(from: shows, excludingId: show.show.id)
        }
    }

    /// Stops a multi-step fetch before it issues another request after task
    /// cancellation or a newer load that owns the store.
    private func requireCurrent(_ requestId: UUID, key: CacheKey) throws {
        guard !Task.isCancelled, loadState.owns(requestId), activeKey == key else {
            throw CancellationError()
        }
    }

    private static func cacheKey(
        for source: RelatedTitlesSource,
        client: MarinerClient
    ) -> CacheKey {
        let identity: CacheKey.Identity
        switch source {
        case let .item(item):
            identity = .item(
                id: item.id,
                libraryId: item.libraryId.trimmedNonEmpty ?? "",
                seasonId: item.seasonId?.trimmedNonEmpty,
                albumId: item.albumId,
                genreId: item.genres?.first?.id.trimmedNonEmpty
            )
        case let .show(show):
            identity = .show(
                id: show.id,
                libraryId: show.libraryId.trimmedNonEmpty ?? ""
            )
        case let .season(season):
            identity = .season(
                id: season.season.id,
                showId: season.show.id.trimmedNonEmpty ?? ""
            )
        }
        return CacheKey(namespace: client.cacheNamespace, identity: identity)
    }

    private static func relatedShows(
        from shows: [Show],
        excludingId: String
    ) -> [RelatedTitle] {
        var seen = Set<String>()
        var result: [RelatedTitle] = []
        result.reserveCapacity(min(maxTitles, shows.count))
        for show in shows {
            guard show.id.trimmedNonEmpty != nil, show.id != excludingId,
                  seen.insert(show.id).inserted else { continue }
            result.append(
                RelatedTitle(
                    id: show.id,
                    kind: .show,
                    title: show.displayTitle,
                    year: show.year,
                    posterUrl: show.posterUrl
                )
            )
            if result.count == maxTitles { break }
        }
        return result
    }

    private static func relatedMovies(
        from entries: [LibraryEntry],
        currentItemId: String
    ) -> [RelatedTitle] {
        var seen = Set<String>()
        var result: [RelatedTitle] = []
        result.reserveCapacity(min(maxTitles, entries.count))
        for entry in entries {
            guard case let .movie(item) = entry, item.id.trimmedNonEmpty != nil,
                  item.albumId == nil, item.seasonId == nil else { continue }
            guard item.id != currentItemId, seen.insert(item.id).inserted else { continue }
            result.append(
                RelatedTitle(
                    id: item.id,
                    kind: .movie,
                    title: item.displayTitle,
                    year: item.year,
                    posterUrl: item.posterUrl
                )
            )
            if result.count == maxTitles { break }
        }
        return result
    }

    private struct CacheKey: Equatable, Sendable {
        enum Identity: Equatable, Sendable {
            case item(
                id: String,
                libraryId: String,
                seasonId: String?,
                albumId: String?,
                genreId: String?
            )
            case show(id: String, libraryId: String)
            case season(id: String, showId: String)
        }

        let namespace: UUID
        let identity: Identity
    }
}
