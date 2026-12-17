import MarinerKit
import SwiftUI

/// Shared detail header: backdrop with scrim, poster, title, metadata and
/// overview. Actions are supplied by the owning screen; omitted when absent.
struct DetailHeroView<Actions: View>: View {
    let title: String
    let eyebrow: String?
    let metadata: [String]
    let overview: String?
    let backdropPath: String?
    let posterPath: String?
    let client: MarinerClient
    let actions: () -> Actions
    @Environment(\.marinerLayout) private var layout

    init(
        title: String,
        eyebrow: String? = nil,
        metadata: [String] = [],
        overview: String? = nil,
        backdropPath: String? = nil,
        posterPath: String? = nil,
        client: MarinerClient,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.title = title
        self.eyebrow = eyebrow
        self.metadata = metadata
        self.overview = overview
        self.backdropPath = backdropPath
        self.posterPath = posterPath
        self.client = client
        self.actions = actions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing + 8) {
            if layout.chrome.showsBackdropArtwork {
                cinemaHeader
            } else {
                flatHeader
            }

            if let overview = overview?.trimmedNonEmpty {
                Text(overview)
                    .font(.body)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, layout.density.screenMargin)
            }

            actions()
                .padding(.horizontal, layout.density.screenMargin)
        }
    }

    private var cinemaHeader: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(path: backdropPath ?? posterPath, client: client, contentMode: .fill)
                .frame(height: 280)
                .frame(maxWidth: .infinity)
                .clipped()

            LinearGradient(
                colors: [
                    MarinerPalette.background.opacity(0.15),
                    MarinerPalette.background.opacity(0.55),
                    MarinerPalette.background,
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            HStack(alignment: .bottom, spacing: 14) {
                posterImage
                titleBlock
                Spacer(minLength: 0)
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.bottom, MarinerSpacing.xs)
        }
        .frame(height: 280)
        .clipped()
    }

    private var flatHeader: some View {
        HStack(alignment: .bottom, spacing: 14) {
            posterImage
            titleBlock
            Spacer(minLength: 0)
        }
        .padding(layout.density.screenMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.65 : 0.4),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .padding(.horizontal, layout.density.screenMargin)
    }

    private var posterImage: some View {
        RemoteImage(path: posterPath ?? backdropPath, client: client)
            .frame(width: 96, height: 144)
            .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.45), lineWidth: 1)
            )
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let eyebrow = eyebrow?.trimmedNonEmpty {
                Text(eyebrow.uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(1.1)
                    .foregroundStyle(MarinerPalette.accent)
            }
            Text(title)
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if !metadata.isEmpty {
                Text(metadata.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension DetailHeroView where Actions == EmptyView {
    init(
        title: String,
        eyebrow: String? = nil,
        metadata: [String] = [],
        overview: String? = nil,
        backdropPath: String? = nil,
        posterPath: String? = nil,
        client: MarinerClient
    ) {
        self.init(
            title: title,
            eyebrow: eyebrow,
            metadata: metadata,
            overview: overview,
            backdropPath: backdropPath,
            posterPath: posterPath,
            client: client,
            actions: { EmptyView() }
        )
    }
}

/// Titled section with consistent horizontal gutters.
struct DetailSectionView<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            Text(title)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, layout.density.screenMargin)
    }
}

/// Recessed card used for lists inside a detail section.
struct DetailCardView<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        content()
            .padding(layout.density.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.65 : 0.35),
                        lineWidth: 1
                    )
            )
    }
}

/// Label/value row inside a `DetailCardView`.
struct DetailInfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Trailer links with a safe external URL check; empty sections are hidden.
struct TrailersSectionView: View {
    @MarinerStrings private var strings
    let trailers: [TrailerSummary]

    private var playable: [(url: URL, title: String)] {
        trailers.compactMap { trailer in
            guard let raw = trailer.url?.trimmedNonEmpty,
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else { return nil }
            let title = trailer.name?.trimmedNonEmpty
                ?? trailer.kind?.trimmedNonEmpty
                ?? strings.detail.trailers
            return (url, title)
        }
    }

    var body: some View {
        if !playable.isEmpty {
            DetailSectionView(title: strings.detail.trailers) {
                DetailCardView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(playable.enumerated()), id: \.offset) { index, item in
                            if index > 0 {
                                Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                            }
                            Link(destination: item.url) {
                                HStack(spacing: 10) {
                                    Image(systemName: "play.rectangle.fill")
                                        .foregroundStyle(MarinerPalette.accent)
                                    Text(item.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(MarinerPalette.textFoam)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 8)
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.caption)
                                        .foregroundStyle(MarinerPalette.textMuted)
                                }
                                .frame(minHeight: 44)
                            }
                            .accessibilityLabel(item.title)
                        }
                    }
                }
            }
        }
    }
}

struct GenreChipRow: View {
    @MarinerStrings private var strings
    let genres: [GenreSummary]

    var body: some View {
        if !genres.isEmpty {
            DetailSectionView(title: strings.detail.genres) {
                FlowLayout(spacing: 8) {
                    ForEach(genres) { genre in
                        TagChipView(text: genre.name)
                    }
                }
            }
        }
    }
}

/// Aggregated cast and crew sections, reusable across item, show and season detail.
struct CastCrewSectionView: View {
    @MarinerStrings private var strings
    let cast: [CastSummary]
    let crew: [CrewSummary]
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        if cast.isEmpty && crew.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: layout.density.detailSpacing - 2) {
                if !cast.isEmpty {
                    VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                        Text(strings.detail.cast)
                            .font(MarinerTypography.sectionTitle)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .padding(.horizontal, layout.density.screenMargin)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: layout.density.rowSpacing) {
                                ForEach(Array(cast.prefix(16))) { member in
                                    CastCardView(member: member, client: client)
                                }
                            }
                            .padding(.horizontal, layout.density.screenMargin)
                        }
                    }
                }

                if !crew.isEmpty {
                    DetailSectionView(title: strings.detail.crew) {
                        DetailCardView {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(crew.prefix(8).enumerated()), id: \.element.id) { index, member in
                                    if index > 0 {
                                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                                    }
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(member.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(MarinerPalette.textFoam)
                                            .lineLimit(1)
                                        Spacer(minLength: 8)
                                        Text(member.job)
                                            .font(.caption)
                                            .foregroundStyle(MarinerPalette.textMuted)
                                            .multilineTextAlignment(.trailing)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct CastCardView: View {
    let member: CastSummary
    let client: MarinerClient

    var body: some View {
        VStack(spacing: 6) {
            RemoteImage(
                path: member.headshotUrl,
                client: client,
                placeholder: .initials(MediaFormatting.initials(for: member.name))
            )
            .frame(width: 64, height: 64)
            .clipShape(Circle())
            .overlay(Circle().stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1))

            Text(member.name)
                .font(.caption.weight(.medium))
                .foregroundStyle(MarinerPalette.textFoam)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            if let character = member.characterName?.trimmedNonEmpty {
                Text(character)
                    .font(.caption2)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(width: 92)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        if let character = member.characterName?.trimmedNonEmpty {
            return "\(member.name), \(character)"
        }
        return member.name
    }
}

/// One episode row for season pages. Playback controls arrive with the player.
struct EpisodeRowView: View {
    @MarinerStrings private var strings
    let item: MediaItem
    let client: MarinerClient
    var showsRating: Bool?
    @Environment(\.marinerShowsRatingText) private var showsRatingByDefault

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottom) {
                RemoteImage(path: item.posterUrl ?? item.backdropUrl, client: client)
                    .frame(width: 118, height: 66)
                    .clipped()
                if let progress = item.progressFraction {
                    ProgressLine(value: progress)
                        .padding(.horizontal, MarinerSpacing.xs)
                        .padding(.bottom, MarinerSpacing.xs)
                }
            }
            .frame(width: 118, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let episode = item.episodeNumber {
                        Text(strings.episodeNumber(episode))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MarinerPalette.accent)
                    }
                    Text(item.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.textFoam)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                if let meta = metadataLine {
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
                if let overview = item.overview?.trimmedNonEmpty {
                    Text(overview)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "play.circle.fill")
                .font(MarinerTypography.iconTitle2Regular)
                .foregroundStyle(MarinerPalette.accent)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var metadataLine: String? {
        var parts: [String] = []
        if let runtime = MediaFormatting.runtimeText(minutes: item.runtime) { parts.append(runtime) }
        if showsRating ?? showsRatingByDefault, let rating = item.contentRating?.trimmedNonEmpty {
            parts.append(rating)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var accessibilityLabel: String {
        var parts = [item.contextLabel, item.displayTitle].compactMap { $0 }
        if let metadataLine { parts.append(metadataLine) }
        return parts.joined(separator: ", ")
    }
}

/// One season row on a show detail page.
struct SeasonRowView: View {
    let season: Season
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(path: season.posterUrl ?? season.backdropUrl, client: client)
                .frame(width: 64, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 4) {
                Text(season.displayTitle)
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(2)
                if let year = season.year {
                    Text(String(year))
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
                if let overview = season.overview?.trimmedNonEmpty {
                    Text(overview)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(layout.density.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.65 : 0.35),
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .combine)
    }
}

/// Accent pill used for a primary navigation action (for example Play).
struct AccentActionLabel: View {
    let title: String
    let systemImage: String
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(MarinerTypography.subheadlineSemibold)
            .foregroundStyle(MarinerPalette.onPrimary)
            .padding(.horizontal, layout.density.rowSpacing + 4)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.accent)
            )
    }
}

/// Watchlist toggle with pending and error-safe behavior owned by the caller.
struct FavoriteButton: View {
    @MarinerStrings private var strings
    let isFavorite: Bool
    let isUpdating: Bool
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isUpdating {
                    ProgressView()
                        .controlSize(.small)
                        .tint(isFavorite ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                } else {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .font(MarinerTypography.footnoteSemibold)
                }
                Text(isFavorite ? strings.common.favorited : strings.common.favorite)
                    .font(MarinerTypography.subheadlineSemibold)
            }
            .foregroundStyle(isFavorite ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
            .padding(.horizontal, layout.density.rowSpacing + 4)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(isFavorite ? MarinerPalette.accent : MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        isFavorite ? MarinerPalette.accent.opacity(0) : MarinerPalette.outlineVariant.opacity(0.8),
                        lineWidth: layout.focus.borderWidth
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(isUpdating)
        .accessibilityLabel(isFavorite ? strings.common.removeFavorite : strings.common.addFavorite)
    }
}
