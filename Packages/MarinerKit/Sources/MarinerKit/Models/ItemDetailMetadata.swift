import Foundation

/// One localized label/value row in an item detail metadata card.
public struct DetailMetadataRow: Sendable, Hashable, Identifiable {
    public let id: String
    public let label: String
    public let value: String

    public init(id: String, label: String, value: String) {
        self.id = id
        self.label = label
        self.value = value
    }
}

/// Pure metadata row derivation for item detail. Only verified server fields
/// and a successful probe summary contribute rows; absent or older-server
/// fields stay hidden.
public enum ItemDetailMetadata {
    public static func rows(
        item: MediaItem,
        technicalSummary: TechnicalSummary?,
        strings: AppStrings,
        locale: Locale
    ) -> [DetailMetadataRow] {
        var rows: [DetailMetadataRow] = []
        if let tagline = item.tagline?.trimmedNonEmpty {
            rows.append(DetailMetadataRow(id: "tagline", label: strings.detail.tagline, value: tagline))
        }
        if let releaseDate = item.releaseDate?.trimmedNonEmpty {
            rows.append(DetailMetadataRow(id: "released", label: strings.detail.released, value: releaseDate))
        }
        if let minutes = MediaFormatting.probeRuntimeMinutes(seconds: technicalSummary?.durationSeconds),
           let runtime = MediaFormatting.runtimeText(minutes: minutes, locale: locale) {
            rows.append(DetailMetadataRow(
                id: "runtime",
                label: strings.detail.runtimeLabel,
                value: runtime
            ))
        }
        if let rating = MediaFormatting.ratingVotesText(
            rating: item.voteAverage,
            voteCount: item.voteCount,
            locale: locale
        ) {
            rows.append(DetailMetadataRow(id: "rating", label: strings.detail.rating, value: rating))
        }
        if let score = MediaFormatting.marinerScoreText(item.marinerScore, locale: locale) {
            rows.append(DetailMetadataRow(
                id: "marinerScore",
                label: strings.detail.marinerScore,
                value: score
            ))
        }
        if let status = item.status?.trimmedNonEmpty {
            rows.append(DetailMetadataRow(id: "status", label: strings.detail.status, value: status))
        }
        if let code = MediaFormatting.episodeCode(
            season: item.seasonNumber,
            episode: item.episodeNumber,
            locale: locale
        ) {
            rows.append(DetailMetadataRow(id: "episode", label: strings.detail.episode, value: code))
        }
        if technicalSummary != nil,
           let container = MediaFormatting.containerLabel(path: item.path) {
            rows.append(DetailMetadataRow(
                id: "container",
                label: strings.detail.container,
                value: container
            ))
        }
        if let summary = technicalSummary {
            var video: [String] = []
            if let codec = summary.videoCodec?.trimmedNonEmpty {
                video.append(codec.uppercased())
            }
            if let width = summary.resolutionWidth, let height = summary.resolutionHeight,
               width > 0, height > 0 {
                video.append("\(width) × \(height)")
            }
            if !video.isEmpty {
                rows.append(DetailMetadataRow(
                    id: "video", label: strings.detail.video, value: video.joined(separator: " · ")
                ))
            }
            if let codec = summary.audioCodec?.trimmedNonEmpty {
                rows.append(DetailMetadataRow(id: "audio", label: strings.player.audio, value: codec.uppercased()))
            }
        }
        if let budget = MediaFormatting.currencyText(item.budget, locale: locale) {
            rows.append(DetailMetadataRow(id: "budget", label: strings.detail.budget, value: budget))
        }
        if let revenue = MediaFormatting.currencyText(item.revenue, locale: locale) {
            rows.append(DetailMetadataRow(id: "revenue", label: strings.detail.revenue, value: revenue))
        }
        if let language = MediaFormatting.languageName(item.originalLanguage, locale: locale) {
            rows.append(DetailMetadataRow(
                id: "originalLanguage",
                label: strings.detail.originalLanguage,
                value: language
            ))
        }
        if let country = MediaFormatting.regionName(item.originalCountry, locale: locale) {
            rows.append(DetailMetadataRow(
                id: "originalCountry",
                label: strings.detail.originalCountry,
                value: country
            ))
        }
        if let companies = item.companies?.map(\.name), !companies.isEmpty {
            rows.append(DetailMetadataRow(
                id: "studio",
                label: strings.detail.studio,
                value: companies.joined(separator: ", ")
            ))
        }
        if let provider = MediaFormatting.providerName(item.provider) {
            rows.append(DetailMetadataRow(
                id: "metadataProvider",
                label: strings.detail.metadataProvider,
                value: provider
            ))
        }
        return rows
    }
}

/// Collapsed credit limits and toggle visibility shared by item, show and
/// season detail screens. Mirrors the WebUI limits: cast collapses beyond 8
/// and crew beyond 6.
public enum CreditSectionPolicy {
    public static let castCollapsedLimit = 8
    public static let crewCollapsedLimit = 6

    public static func visibleCast(_ cast: [CastSummary], expanded: Bool) -> [CastSummary] {
        expanded ? cast : Array(cast.prefix(castCollapsedLimit))
    }

    public static func visibleCrew(_ crew: [CrewSummary], expanded: Bool) -> [CrewSummary] {
        expanded ? crew : Array(crew.prefix(crewCollapsedLimit))
    }

    public static func showsCastToggle(count: Int) -> Bool {
        count > castCollapsedLimit
    }

    public static func showsCrewToggle(count: Int) -> Bool {
        count > crewCollapsedLimit
    }
}
