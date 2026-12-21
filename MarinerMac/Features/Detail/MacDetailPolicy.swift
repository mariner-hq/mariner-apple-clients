import CoreGraphics
import Foundation
import MarinerKit

/// Pure action, rating and metadata rules shared by the macOS detail surfaces.
/// Views render these decisions; shared MarinerKit stores own async work.
enum MacDetailActionPolicy {
    static func showsRating(themeAllows: Bool, profileKind: String) -> Bool {
        themeAllows && profileKind != "kid"
    }

    static func itemEligibility(
        item: MediaItem,
        libraryType: String? = nil
    ) -> ItemActionEligibility {
        ItemActionEligibility(item: item, libraryType: libraryType, hasLocalCopy: false)
    }

    static func canPlay(
        item: MediaItem,
        libraryType: String? = nil,
        hasPlayHandler: Bool
    ) -> Bool {
        hasPlayHandler && itemEligibility(item: item, libraryType: libraryType).canPlay
    }

    static func canDownload(
        item: MediaItem,
        libraryType: String? = nil,
        hasDownloadHandler: Bool
    ) -> Bool {
        hasDownloadHandler && itemEligibility(item: item, libraryType: libraryType).canDownload
    }

    /// Subtitle management is limited to movie and TV libraries. When the
    /// library type is not loaded yet, fall back to the same item eligibility
    /// rule used by the shared action model: music tracks have no video
    /// subtitle tracks.
    static func canHaveSubtitles(item: MediaItem, libraryType: String? = nil) -> Bool {
        if let libraryType {
            return libraryType == "movie" || libraryType == "tv"
        }
        return !itemEligibility(item: item).isMusic
    }

    /// Show and season Play actions require a resolved first present episode
    /// plus an installed playback handler.
    static func playableEpisode(
        _ episode: MediaItem?,
        hasPlayHandler: Bool
    ) -> MediaItem? {
        guard hasPlayHandler, let episode, episode.missingSince == nil else { return nil }
        return episode
    }

    static func episodeCanPlay(_ episode: MediaItem, hasPlayHandler: Bool) -> Bool {
        hasPlayHandler && itemEligibility(item: episode).canPlay
    }

    /// Localized genre names for the item detail hero in source order, with
    /// blank catalogue entries omitted.
    static func heroGenres(
        _ genres: [GenreSummary],
        strings: AppStrings
    ) -> [String] {
        genres.compactMap { strings.genreName($0).trimmedNonEmpty }
    }

    /// Trimmed hero backdrop with fallback to the poster when the server omits
    /// or blanks the backdrop path.
    static func heroArtworkPath(backdrop: String?, poster: String?) -> String? {
        backdrop?.trimmedNonEmpty ?? poster?.trimmedNonEmpty
    }

    /// Minimum inner width for the side-by-side episode row. Views express
    /// this through proposal-driven `ViewThatFits` minimum frames instead of
    /// geometry state so resizing cannot feed back into window constraints.
    static let episodeRowSideBySideMinimumWidth: CGFloat = 320

    /// Playback or transcode mode shown beside the item hero metadata. It is
    /// only reported when Play is offered, the technical probe succeeded and
    /// the shared planner recognizes a verified mode; loading, failed or
    /// incomplete probes never predict the player's fallback.
    static func itemPlaybackMode(
        technicalInfo: TechnicalInfo?,
        technicalError: String?,
        showsPlay: Bool,
        strings: AppStrings
    ) -> String? {
        guard showsPlay, technicalError == nil, let technicalInfo else { return nil }
        return strings.playbackModeLabel(for: technicalInfo)?.trimmedNonEmpty
    }

    static func episodeMetadata(
        _ episode: MediaItem,
        showsRating: Bool,
        locale: Locale
    ) -> String? {
        var fields: [String] = []
        if let runtime = MediaFormatting.runtimeText(minutes: episode.runtime, locale: locale) {
            fields.append(runtime)
        }
        if showsRating, let rating = episode.contentRating?.trimmedNonEmpty {
            fields.append(rating)
        }
        guard !fields.isEmpty else { return nil }
        return MacMediaFormatting.metadataLine(fields, locale: locale).trimmedNonEmpty
    }

    static func episodeAccessibilityLabel(
        _ episode: MediaItem,
        showsRating: Bool,
        strings: AppStrings,
        locale: Locale
    ) -> String {
        var parts: [String] = []
        if let number = episode.episodeNumber {
            parts.append(strings.episodeNumber(number, locale: locale))
        }
        parts.append(episode.displayTitle)
        if let metadata = episodeMetadata(episode, showsRating: showsRating, locale: locale) {
            parts.append(metadata)
        }
        if episode.missingSince != nil {
            parts.append(strings.detail.sourceUnavailable)
        }
        return parts.joined(separator: ", ")
    }

    /// Action-named detail link label: localized episode number and title,
    /// rating-aware metadata and the missing-source status when unavailable.
    static func episodeDetailAccessibilityLabel(
        _ episode: MediaItem,
        showsRating: Bool,
        strings: AppStrings,
        locale: Locale
    ) -> String {
        var titleParts: [String] = []
        if let number = episode.episodeNumber {
            titleParts.append(strings.episodeNumber(number, locale: locale))
        }
        titleParts.append(episode.displayTitle)
        var label = strings.openDetails(titleParts.joined(separator: " "))
        if let metadata = episodeMetadata(episode, showsRating: showsRating, locale: locale) {
            label += ", " + metadata
        }
        if episode.missingSince != nil {
            label += ", " + strings.detail.sourceUnavailable
        }
        return label
    }
}
