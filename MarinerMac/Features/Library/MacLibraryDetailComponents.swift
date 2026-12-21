import MarinerKit
import SwiftUI

/// Backdrop, poster, title, badge, metadata, overview and optional action
/// header shared by item, show and season detail pages.
struct MacLibraryDetailHeroView<Actions: View>: View {
    let title: String
    var eyebrow: String?
    var warningBadge: String?
    var secondaryBadge: String?
    let metadata: [String]
    let overview: String?
    let backdropPath: String?
    let posterPath: String?
    let client: MarinerClient
    let actions: () -> Actions
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    init(
        title: String,
        eyebrow: String? = nil,
        warningBadge: String? = nil,
        secondaryBadge: String? = nil,
        metadata: [String],
        overview: String?,
        backdropPath: String?,
        posterPath: String?,
        client: MarinerClient,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.title = title
        self.eyebrow = eyebrow
        self.warningBadge = warningBadge
        self.secondaryBadge = secondaryBadge
        self.metadata = metadata
        self.overview = overview
        self.backdropPath = backdropPath
        self.posterPath = posterPath
        self.client = client
        self.actions = actions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            Rectangle()
                .fill(MarinerPalette.surfaceContainer)
                .frame(maxWidth: .infinity)
                .frame(height: 220)
                .overlay {
                    MacArtwork(client: client, path: backdropPath ?? posterPath)
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous))
                .overlay {
                    LinearGradient(
                        colors: [.clear, MarinerPalette.overlayScrim],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous))
                    .allowsHitTesting(false)
                }
                .accessibilityHidden(true)

            let identity = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: layout.density.rowSpacing))
                : AnyLayout(HStackLayout(alignment: .top, spacing: layout.density.rowSpacing))
            identity {
                poster
                VStack(alignment: .leading, spacing: 6) {
                    if let eyebrow = eyebrow?.trimmedNonEmpty {
                        Text(eyebrow.uppercased())
                            .font(MarinerTypography.captionSemibold)
                            .tracking(1.1)
                            .foregroundStyle(MarinerPalette.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(title)
                        .font(typeSize.isAccessibilitySize ? MarinerTypography.screenTitle : MarinerTypography.hero)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    badges
                    if !metadata.isEmpty {
                        Text(MacMediaFormatting.metadataLine(metadata, locale: locale))
                            .font(MarinerTypography.subheadline)
                            .foregroundStyle(MarinerPalette.onSurfaceVariant)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let overview = overview?.trimmedNonEmpty {
                Text(overview)
                    .font(MarinerTypography.body)
                    .lineSpacing(3)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 720, alignment: .leading)
            }

            if Actions.self != EmptyView.self {
                actions()
                    .frame(maxWidth: 720, alignment: .leading)
            }
        }
    }

    private var poster: some View {
        Rectangle()
            .fill(MarinerPalette.surfaceContainer)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .frame(width: typeSize.isAccessibilitySize ? 120 : 132)
            .overlay {
                MacArtwork(client: client, path: posterPath)
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        MarinerPalette.outlineVariant.opacity(0.35),
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .shadow(color: MarinerPalette.overlayScrim.opacity(0.35), radius: 10, y: 5)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var badges: some View {
        if let warningBadge = warningBadge?.trimmedNonEmpty,
           let secondaryBadge = secondaryBadge?.trimmedNonEmpty {
            VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                MacLibraryTagChip(text: warningBadge, emphasized: true)
                MacLibraryTagChip(text: secondaryBadge)
            }
        } else if let warningBadge = warningBadge?.trimmedNonEmpty {
            MacLibraryTagChip(text: warningBadge, emphasized: true)
        } else if let secondaryBadge = secondaryBadge?.trimmedNonEmpty {
            MacLibraryTagChip(text: secondaryBadge)
        }
    }
}

extension MacLibraryDetailHeroView where Actions == EmptyView {
    init(
        title: String,
        eyebrow: String? = nil,
        warningBadge: String? = nil,
        secondaryBadge: String? = nil,
        metadata: [String],
        overview: String?,
        backdropPath: String?,
        posterPath: String?,
        client: MarinerClient
    ) {
        self.init(
            title: title,
            eyebrow: eyebrow,
            warningBadge: warningBadge,
            secondaryBadge: secondaryBadge,
            metadata: metadata,
            overview: overview,
            backdropPath: backdropPath,
            posterPath: posterPath,
            client: client,
            actions: { EmptyView() }
        )
    }
}

/// Titled detail section with the active density rhythm.
struct MacLibraryDetailSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            Text(title)
                .font(MarinerTypography.itemTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Recessed card used for read-only metadata and credits.
struct MacLibraryDetailCard<Content: View>: View {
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
                        MarinerPalette.outlineVariant.opacity(
                            layout.chrome.usesSolidChrome ? 0.65 : 0.35
                        ),
                        lineWidth: layout.focus.borderWidth
                    )
            )
    }
}

/// Label/value row inside a detail card; stacks at accessibility sizes.
struct MacLibraryInfoRow: View {
    let label: String
    let value: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(label)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }
            Text(value)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Static cast or crew card on read-only detail pages.
struct MacLibraryCreditCard: View {
    let name: String
    let role: String?
    let headshotPath: String?
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.md) {
            Circle()
                .fill(MarinerPalette.surfaceContainerHigh)
                .frame(width: 44, height: 44)
                .overlay {
                    MacArtwork(client: client, path: headshotPath)
                }
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let role = role?.trimmedNonEmpty {
                    Text(role)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel([name, role?.trimmedNonEmpty].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Season summary card on show detail, wrapped by a focusable link that
/// pushes the local season destination.
struct MacLibrarySeasonCard: View {
    let season: Season
    let client: MarinerClient
    @Environment(\.locale) private var locale
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.md) {
            Rectangle()
                .fill(MarinerPalette.surfaceContainerHigh)
                .frame(width: 56, height: 84)
                .overlay {
                    MacArtwork(client: client, path: season.posterUrl ?? season.backdropUrl)
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(season.displayTitle)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                let metadata = season.detailMetadata(episodeCount: nil, locale: locale)
                if !metadata.isEmpty {
                    Text(MacMediaFormatting.metadataLine(metadata, locale: locale))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let overview = season.overview?.trimmedNonEmpty {
                    Text(overview)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize {
                Image(systemName: "chevron.forward")
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityHidden(true)
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

/// Localized genre line inside a read-only detail card.
struct MacLibraryGenresSection: View {
    @MarinerStrings private var strings
    let genres: [GenreSummary]
    @Environment(\.locale) private var locale

    var body: some View {
        let names = genres.compactMap { strings.genreName($0).trimmedNonEmpty }
        if !names.isEmpty {
            MacLibraryDetailSection(title: strings.detail.genres) {
                MacLibraryDetailCard {
                    Text(MacMediaFormatting.metadataLine(names, locale: locale))
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Read-only cast and crew cards reused by item and show detail.
struct MacLibraryCreditsSection: View {
    @MarinerStrings private var strings
    let cast: [CastSummary]
    let crew: [CrewSummary]
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 220), spacing: layout.density.rowSpacing, alignment: .top)]
    }

    var body: some View {
        if !cast.isEmpty || !crew.isEmpty {
            VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                if !cast.isEmpty {
                    MacLibraryDetailSection(title: strings.detail.cast) {
                        LazyVGrid(columns: columns, spacing: layout.density.rowSpacing) {
                            ForEach(cast) { member in
                                MacLibraryCreditCard(
                                    name: member.name,
                                    role: member.characterName,
                                    headshotPath: member.headshotUrl,
                                    client: client
                                )
                            }
                        }
                    }
                }
                if !crew.isEmpty {
                    MacLibraryDetailSection(title: strings.detail.crew) {
                        LazyVGrid(columns: columns, spacing: layout.density.rowSpacing) {
                            ForEach(crew) { member in
                                MacLibraryCreditCard(
                                    name: member.name,
                                    role: member.job,
                                    headshotPath: member.headshotUrl,
                                    client: client
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Wraps read-only detail content in the standard macOS scroll surface.
struct MacLibraryDetailScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        ScrollView {
            content()
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .macLibraryContentWidth()
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
    }
}
