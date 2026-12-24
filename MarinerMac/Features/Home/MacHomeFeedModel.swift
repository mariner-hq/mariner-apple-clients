import Foundation
import MarinerKit

struct MacHomeSpotlightPresentation: Equatable {
    enum Kind: Equatable {
        case resume
        case next
        case featured
    }

    let kind: Kind
    let id: String
    let label: String
    let title: String
    let metadata: String?
    let overview: String?
    let artPath: String?
    let progress: Double?
    let duration: Double?
    let target: MacMediaTarget
    let mediaItem: MediaItem?
    let localDownloadID: String?
    let requiresServerPlayback: Bool

    init(
        kind: Kind,
        id: String,
        label: String,
        title: String,
        metadata: String?,
        overview: String?,
        artPath: String?,
        progress: Double?,
        duration: Double?,
        target: MacMediaTarget,
        mediaItem: MediaItem? = nil,
        localDownloadID: String? = nil,
        requiresServerPlayback: Bool = false
    ) {
        self.kind = kind
        self.id = id
        self.label = label
        self.title = title
        self.metadata = metadata
        self.overview = overview
        self.artPath = artPath
        self.progress = progress
        self.duration = duration
        self.target = target
        self.mediaItem = mediaItem
        self.localDownloadID = localDownloadID
        self.requiresServerPlayback = requiresServerPlayback
    }

    /// The backing item when the spotlight can start playback directly. Shows
    /// have no single playable file and missing sources stay ineligible unless
    /// a validated local resume supplies the offline route.
    var playableItem: MediaItem? {
        guard let mediaItem else { return nil }
        if localDownloadID != nil { return mediaItem }
        guard ItemActionEligibility(item: mediaItem).canPlay else { return nil }
        return mediaItem
    }

    var serverPlayableItem: MediaItem? {
        localDownloadID == nil ? playableItem : nil
    }
}

struct MacHomeWideCardData: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String?
    let artPath: String?
    let progress: Double?
    let duration: Double?
    let target: MacMediaTarget
    let mediaItem: MediaItem?
    let localDownloadID: String?
    let opensDetails: Bool
    let requiresServerPlayback: Bool
    let isLocalOnly: Bool

    init(
        id: String,
        title: String,
        subtitle: String?,
        artPath: String?,
        progress: Double?,
        duration: Double?,
        target: MacMediaTarget,
        mediaItem: MediaItem? = nil,
        localDownloadID: String? = nil,
        opensDetails: Bool = true,
        requiresServerPlayback: Bool = false,
        isLocalOnly: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.artPath = artPath
        self.progress = progress
        self.duration = duration
        self.target = target
        self.mediaItem = mediaItem
        self.localDownloadID = localDownloadID
        self.opensDetails = opensDetails
        self.requiresServerPlayback = requiresServerPlayback
        self.isLocalOnly = isLocalOnly
    }

    var playableItem: MediaItem? {
        guard let mediaItem else { return nil }
        if localDownloadID != nil { return mediaItem }
        guard ItemActionEligibility(item: mediaItem).canPlay else { return nil }
        return mediaItem
    }

    var serverPlayableItem: MediaItem? {
        localDownloadID == nil ? playableItem : nil
    }

    var usesLocalPlayback: Bool {
        localDownloadID != nil
    }
}

struct MacHomePosterCardData: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String?
    let artPath: String?
    let progress: Double?
    let target: MacMediaTarget
}

struct MacHomeLibraryRow: Identifiable, Equatable {
    let id: String
    let title: String
    let items: [MacHomePosterCardData]
}

/// Pure Home presentation derived from the shared Kit video feed and spotlight
/// selection. Only Up Next and Featured remove their promoted item.
/// Continue Watching always retains its independent resume action.
struct MacHomeFeedSnapshot: Equatable {
    let spotlight: MacHomeSpotlightPresentation?
    let selection: HomeSpotlight
    let continueWatching: [MacHomeWideCardData]
    let upNext: [MacHomeWideCardData]
    let featured: [MacHomePosterCardData]
    let favorites: [MacHomePosterCardData]
    let recentlyAdded: [MacHomeLibraryRow]
    let emptyState: HomeEmptyState?

    init(
        feed: HomeResponse,
        date: Date,
        strings: AppStrings,
        locale: Locale,
        showsRating: Bool,
        showsSpotlight: Bool,
        localContinueWatching: HomeLocalContinueWatchingResolution = .empty,
        localLibraryItems: [String: LocalItemMetadata] = [:],
        unavailableLocalItemIDs: Set<String> = []
    ) {
        let video = feed.videoFeed
        let selection = video.spotlight(at: date)
        self.selection = selection
        var resolvedLibraryItems = localLibraryItems
        for local in localContinueWatching.inProgress
            where resolvedLibraryItems[local.itemID] == nil
                && !unavailableLocalItemIDs.contains(local.itemID) {
            if let item = video.mediaItem(id: local.itemID) {
                resolvedLibraryItems[local.itemID] = LocalItemMetadata(item: item)
            }
        }
        let mergedContinueWatching = HomeContinueWatching.resolve(
            server: video.continueWatching.map { HomeServerContinueWatchingEvent(item: $0) },
            local: localContinueWatching,
            libraryItems: resolvedLibraryItems
        )
        let spotlight = showsSpotlight && video.hasLibraries && video.hasItems
            ? MacHomeFormatting.spotlight(
                selection: selection,
                continueWatching: mergedContinueWatching,
                strings: strings,
                locale: locale,
                showsRating: showsRating
            )
            : nil
        self.spotlight = spotlight

        let promotedNextID = spotlight?.kind == .next ? spotlight?.id : nil
        let promotedFeaturedID = spotlight?.kind == .featured ? spotlight?.id : nil

        continueWatching = mergedContinueWatching.map { entry in
            MacHomeFormatting.continueWatchingCard(
                entry: entry,
                strings: strings,
                locale: locale,
                showsRating: showsRating
            )
        }

        upNext = video.upNext
            .filter { $0.id != promotedNextID }
            .map { item in
                MacHomeWideCardData(
                    id: item.id,
                    title: item.displayTitle,
                    subtitle: MacHomeFormatting.subtitle(
                        for: item,
                        strings: strings,
                        locale: locale,
                        showsRating: showsRating
                    ),
                    artPath: MacHomeFormatting.artPath(
                        backdrop: item.backdropUrl,
                        poster: item.posterUrl
                    ),
                    progress: item.progressFraction,
                    duration: item.durationSeconds,
                    target: .item(item.id),
                    mediaItem: item
                )
            }

        featured = video.featured
            .filter { entry in
                if case .music = entry { return false }
                return entry.id != promotedFeaturedID
            }
            .compactMap { entry in
                MacHomeFormatting.posterCard(
                    for: entry,
                    strings: strings,
                    locale: locale,
                    showsRating: showsRating
                )
            }

        favorites = video.favorites.map { item in
            MacHomeFormatting.posterCard(
                for: item,
                strings: strings,
                locale: locale,
                showsRating: showsRating
            )
        }

        recentlyAdded = video.recentlyAdded.compactMap { row in
            let items = row.recentlyAdded.compactMap { entry in
                MacHomeFormatting.posterCard(
                    for: entry,
                    strings: strings,
                    locale: locale,
                    showsRating: showsRating
                )
            }
            guard !items.isEmpty else { return nil }
            return MacHomeLibraryRow(id: row.id, title: row.library.name, items: items)
        }

        emptyState = continueWatching.isEmpty ? video.viewerEmptyState : nil
    }

    var hasRows: Bool {
        !continueWatching.isEmpty
            || !upNext.isEmpty
            || !featured.isEmpty
            || !favorites.isEmpty
            || !recentlyAdded.isEmpty
    }
}

enum MacHomeFormatting {
    static func metadataLine(_ fields: [String], locale: Locale) -> String {
        let cleaned = fields.compactMap { $0.trimmedNonEmpty }
        guard !cleaned.isEmpty else { return "" }
        guard locale.language.characterDirection == .rightToLeft, cleaned.count > 1 else {
            return cleaned.joined(separator: " · ")
        }
        // Keep each field and the separator direction-isolated so Latin
        // ratings or codes do not reorder an Arabic duration.
        return "\u{200F}" + cleaned.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " · ")
    }

    static func metadata(
        for item: MediaItem,
        showsRating: Bool,
        locale: Locale
    ) -> String? {
        if item.episodeNumber != nil {
            return item.contextLabel(locale: locale)?.trimmedNonEmpty
        }
        let fields = item.detailMetadata(showingRating: showsRating, locale: locale)
        return metadataLine(fields, locale: locale).trimmedNonEmpty
    }

    static func resumeSubtitle(
        for item: MediaItem,
        remainingMinutes: Int? = nil,
        strings: AppStrings,
        locale: Locale,
        showsRating: Bool
    ) -> String? {
        let metadata = metadata(for: item, showsRating: showsRating, locale: locale)
        let minutes = remainingMinutes ?? item.remainingMinutesRoundedUp
        let minutesLeft = strings.homeMinutesLeft(minutes: minutes)
        let parts = [metadata, minutesLeft].compactMap { $0?.trimmedNonEmpty }
        guard !parts.isEmpty else { return nil }
        return metadataLine(parts, locale: locale).trimmedNonEmpty
    }

    static func continueWatchingCard(
        entry: HomeContinueWatchingEntry,
        strings: AppStrings,
        locale: Locale,
        showsRating: Bool
    ) -> MacHomeWideCardData {
        let metadata: String?
        if entry.serverItem != nil || entry.libraryItem != nil {
            let details = metadataLine(
                entry.detailMetadata(showingRating: showsRating, locale: locale),
                locale: locale
            ).trimmedNonEmpty
            if entry.hasEpisodeContext {
                metadata = entry.contextLabel(locale: locale)?.trimmedNonEmpty ?? details
            } else {
                metadata = details
            }
        } else {
            metadata = nil
        }
        let minutesLeft = strings.homeMinutesLeft(minutes: entry.remainingMinutesRoundedUp)
        let parts = [metadata, minutesLeft].compactMap { $0?.trimmedNonEmpty }
        let subtitle = metadataLine(parts, locale: locale).trimmedNonEmpty
        return MacHomeWideCardData(
            id: entry.id,
            title: entry.displayTitle,
            subtitle: subtitle,
            artPath: entry.artworkPath,
            progress: entry.progressFraction,
            duration: entry.durationSeconds,
            target: .item(entry.id),
            mediaItem: entry.serverItem,
            localDownloadID: entry.localResume?.downloadID,
            opensDetails: entry.canOpenDetails,
            requiresServerPlayback: entry.requiresServerPlayback,
            isLocalOnly: entry.isLocalOnly
        )
    }

    static func subtitle(
        for item: MediaItem,
        strings: AppStrings,
        locale: Locale,
        showsRating: Bool
    ) -> String? {
        if item.progressFraction != nil {
            return resumeSubtitle(
                for: item,
                strings: strings,
                locale: locale,
                showsRating: showsRating
            )
        }
        return metadata(for: item, showsRating: showsRating, locale: locale)
    }

    static func showMetadata(
        for show: Show,
        strings: AppStrings,
        locale: Locale,
        showsRating: Bool
    ) -> String? {
        let year = show.year.map { $0.formatted(.number.grouping(.never).locale(locale)) }
        let rating = showsRating ? show.contentRating?.trimmedNonEmpty : nil
        let fields = [
            strings.common.tv,
            year,
            rating,
            show.listingEpisodeCount.map(strings.episodesCount),
        ].compactMap { $0 }
        return metadataLine(fields, locale: locale).trimmedNonEmpty
    }

    static func artPath(backdrop: String?, poster: String?) -> String? {
        backdrop?.trimmedNonEmpty ?? poster?.trimmedNonEmpty
    }

    static func percentText(_ fraction: Double, locale: Locale) -> String {
        let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        return clamped.formatted(
            .percent
                .precision(.fractionLength(0))
                .locale(locale)
        )
    }

    static func spotlight(
        selection: HomeSpotlight,
        continueWatching: [HomeContinueWatchingEntry] = [],
        strings: AppStrings,
        locale: Locale,
        showsRating: Bool
    ) -> MacHomeSpotlightPresentation? {
        switch selection {
        case let .resume(item):
            let entry = continueWatching.first { $0.id == item.id }
            return MacHomeSpotlightPresentation(
                kind: .resume,
                id: item.id,
                label: strings.home.continueWatching,
                title: entry?.displayTitle ?? item.displayTitle,
                metadata: resumeSubtitle(
                    for: item,
                    remainingMinutes: entry?.remainingMinutesRoundedUp,
                    strings: strings,
                    locale: locale,
                    showsRating: showsRating
                ),
                overview: item.overview?.trimmedNonEmpty,
                artPath: entry?.artworkPath
                    ?? artPath(backdrop: item.backdropUrl, poster: item.posterUrl),
                progress: entry?.progressFraction ?? item.progressFraction,
                duration: entry?.durationSeconds ?? item.durationSeconds,
                target: .item(item.id),
                mediaItem: item,
                localDownloadID: entry?.localResume?.downloadID,
                requiresServerPlayback: entry?.requiresServerPlayback ?? false
            )
        case let .next(item):
            return MacHomeSpotlightPresentation(
                kind: .next,
                id: item.id,
                label: strings.home.upNext,
                title: item.displayTitle,
                metadata: metadata(for: item, showsRating: showsRating, locale: locale),
                overview: item.overview?.trimmedNonEmpty,
                artPath: artPath(backdrop: item.backdropUrl, poster: item.posterUrl),
                progress: nil,
                duration: nil,
                target: .item(item.id),
                mediaItem: item
            )
        case let .featured(entry):
            switch entry {
            case let .tv(show, _):
                return MacHomeSpotlightPresentation(
                    kind: .featured,
                    id: show.id,
                    label: strings.home.featured,
                    title: show.displayTitle,
                    metadata: showMetadata(
                        for: show,
                        strings: strings,
                        locale: locale,
                        showsRating: showsRating
                    ),
                    overview: show.overview?.trimmedNonEmpty,
                    artPath: artPath(backdrop: show.backdropUrl, poster: show.posterUrl),
                    progress: nil,
                    duration: nil,
                    target: .show(show.id)
                )
            case let .movie(item):
                return MacHomeSpotlightPresentation(
                    kind: .featured,
                    id: item.id,
                    label: strings.home.featured,
                    title: item.displayTitle,
                    metadata: metadata(for: item, showsRating: showsRating, locale: locale),
                    overview: item.overview?.trimmedNonEmpty,
                    artPath: artPath(backdrop: item.backdropUrl, poster: item.posterUrl),
                    progress: nil,
                    duration: nil,
                    target: .item(item.id),
                    mediaItem: item
                )
            case .music:
                return nil
            }
        case .empty:
            return nil
        }
    }

    static func posterCard(
        for item: MediaItem,
        strings: AppStrings,
        locale: Locale,
        showsRating: Bool
    ) -> MacHomePosterCardData {
        MacHomePosterCardData(
            id: item.id,
            title: item.displayTitle,
            subtitle: subtitle(
                for: item,
                strings: strings,
                locale: locale,
                showsRating: showsRating
            ),
            artPath: item.posterUrl?.trimmedNonEmpty,
            progress: item.progressFraction,
            target: .item(item.id)
        )
    }

    static func posterCard(
        for entry: LibraryEntry,
        strings: AppStrings,
        locale: Locale,
        showsRating: Bool
    ) -> MacHomePosterCardData? {
        switch entry {
        case let .movie(item):
            return posterCard(
                for: item,
                strings: strings,
                locale: locale,
                showsRating: showsRating
            )
        case let .tv(show, _):
            return MacHomePosterCardData(
                id: show.id,
                title: show.displayTitle,
                subtitle: showMetadata(
                    for: show,
                    strings: strings,
                    locale: locale,
                    showsRating: showsRating
                ),
                artPath: show.posterUrl?.trimmedNonEmpty,
                progress: nil,
                target: .show(show.id)
            )
        case .music:
            return nil
        }
    }
}
