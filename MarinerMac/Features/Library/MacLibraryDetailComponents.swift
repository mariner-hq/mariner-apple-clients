import MarinerKit
import SwiftUI

/// Responsive composition rules for the detail hero. Wide, non-accessibility
/// layouts place the identity and actions over a scrim on a contained 16:9
/// stage; narrow and accessibility layouts stack the complete artwork above
/// the identity so text never relies on the artwork for contrast.
enum MacLibraryDetailHeroLayout {
    static let backdropAspectRatio: CGFloat = 16.0 / 9.0
    static let backdropContentMode: MacArtworkContentMode = .fit
    static let overlayMinimumWidth: CGFloat = 820
    static let identityStackMinimumWidth: CGFloat = 420
    static let maximumStackedBackdropWidth: CGFloat = 720
}

/// Backdrop, poster, title, badges, metadata, overview, item summary and
/// optional actions header shared by item, show and season detail pages. The
/// wide backdrop renders its complete source image centered with fit scaling
/// on a matched surface, overlaid by readable on-media text with a scrim in
/// wide layouts and stacked beneath the artwork at narrow or accessibility
/// sizes.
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
    let genres: [String]
    let playbackMode: String?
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
        genres: [String] = [],
        playbackMode: String? = nil,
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
        self.genres = genres
        self.playbackMode = playbackMode
        self.actions = actions
    }

    private var heroShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
    }

    private var artworkPath: String? {
        MacDetailActionPolicy.heroArtworkPath(
            backdrop: backdropPath,
            poster: posterPath
        )
    }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                stackedHero
            } else {
                ViewThatFits(in: .horizontal) {
                    overlayHero
                        .frame(
                            minWidth: MacLibraryDetailHeroLayout.overlayMinimumWidth,
                            alignment: .leading
                        )
                    stackedHero
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var overlayHero: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .aspectRatio(MacLibraryDetailHeroLayout.backdropAspectRatio, contentMode: .fit)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                identity(overArt: true)
                overviewText(overArt: true)
                summary(overArt: true)
                actionsSection
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(layout.density.cardPadding + MarinerSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
        }
        .background {
            backdropSurface
        }
        .clipShape(heroShape)
        .overlay(
            heroShape.strokeBorder(
                MarinerPalette.outlineVariant.opacity(
                    layout.chrome.usesSolidChrome ? 0.65 : 0.35
                ),
                lineWidth: layout.focus.borderWidth
            )
        )
    }

    private var stackedHero: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            stackedBackdrop
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                identity(overArt: false)
                overviewText(overArt: false)
                summary(overArt: false)
                actionsSection
            }
            .frame(maxWidth: 820, alignment: .leading)
        }
    }

    private var stackedBackdrop: some View {
        Color.clear
            .aspectRatio(MacLibraryDetailHeroLayout.backdropAspectRatio, contentMode: .fit)
            .frame(maxWidth: MacLibraryDetailHeroLayout.maximumStackedBackdropWidth)
            .background {
                ZStack {
                    MarinerPalette.surfaceContainerLowest
                    MacArtwork(
                        client: client,
                        path: artworkPath,
                        rendition: .backdrop,
                        contentMode: MacLibraryDetailHeroLayout.backdropContentMode
                    )
                }
            }
            .clipShape(heroShape)
            .overlay(
                heroShape.strokeBorder(
                    MarinerPalette.outlineVariant.opacity(
                        layout.chrome.usesSolidChrome ? 0.65 : 0.35
                    ),
                    lineWidth: layout.focus.borderWidth
                )
            )
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity)
    }

    private var backdropSurface: some View {
        ZStack {
            MarinerPalette.surfaceContainerLowest
            MacArtwork(
                client: client,
                path: artworkPath,
                rendition: .backdrop,
                contentMode: MacLibraryDetailHeroLayout.backdropContentMode
            )
            MacLibraryHeroScrim()
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func identity(overArt: Bool) -> some View {
        if typeSize.isAccessibilitySize {
            stackedIdentity(overArt: overArt)
        } else {
            ViewThatFits(in: .horizontal) {
                sideBySideIdentity(overArt: overArt)
                    .frame(
                        minWidth: MacLibraryDetailHeroLayout.identityStackMinimumWidth,
                        alignment: .leading
                    )
                stackedIdentity(overArt: overArt)
            }
        }
    }

    private func sideBySideIdentity(overArt: Bool) -> some View {
        HStack(alignment: .top, spacing: layout.density.rowSpacing) {
            poster
            identityText(overArt: overArt)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func stackedIdentity(overArt: Bool) -> some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            poster
            identityText(overArt: overArt)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func identityText(overArt: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let eyebrow = eyebrow?.trimmedNonEmpty {
                Text(eyebrow.uppercased())
                    .font(MarinerTypography.captionSemibold)
                    .tracking(1.1)
                    .foregroundStyle(overArt ? MarinerPalette.onMedia : MarinerPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(title)
                .font(typeSize.isAccessibilitySize ? MarinerTypography.screenTitle : MarinerTypography.hero)
                .foregroundStyle(overArt ? MarinerPalette.onMedia : MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            badges
            if !metadata.isEmpty {
                Text(MacMediaFormatting.metadataLine(metadata, locale: locale))
                    .font(MarinerTypography.subheadline)
                    .foregroundStyle(
                        overArt
                            ? MarinerPalette.onMedia.opacity(0.88)
                            : MarinerPalette.onSurfaceVariant
                    )
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func overviewText(overArt: Bool) -> some View {
        if let overview = overview?.trimmedNonEmpty {
            Text(overview)
                .font(MarinerTypography.body)
                .lineSpacing(3)
                .foregroundStyle(
                    overArt ? MarinerPalette.onMedia.opacity(0.9) : MarinerPalette.onSurfaceVariant
                )
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 720, alignment: .leading)
        }
    }

    @ViewBuilder
    private func summary(overArt: Bool) -> some View {
        let genreNames = genres.compactMap(\.trimmedNonEmpty)
        let mode = playbackMode?.trimmedNonEmpty
        if !genreNames.isEmpty || mode != nil {
            VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                if !genreNames.isEmpty {
                    Text(MacMediaFormatting.metadataLine(genreNames, locale: locale))
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(
                            overArt
                                ? MarinerPalette.onMedia.opacity(0.86)
                                : MarinerPalette.onSurfaceVariant
                        )
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let mode {
                    Text(mode)
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(overArt ? MarinerPalette.onMedia : MarinerPalette.accent)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var actionsSection: some View {
        if Actions.self != EmptyView.self {
            actions()
                .frame(maxWidth: 720, alignment: .leading)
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

/// Scrim over the wide backdrop behind on-media hero text. It darkens the
/// lower portion with the theme's overlay token so on-media text stays
/// readable in dark and light themes alike.
private struct MacLibraryHeroScrim: View {
    var body: some View {
        ZStack {
            MarinerPalette.overlayScrim.opacity(0.18)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: MarinerPalette.overlayScrim.opacity(0.35), location: 0.22),
                    .init(color: MarinerPalette.overlayScrim.opacity(0.78), location: 0.52),
                    .init(color: MarinerPalette.overlayScrim.opacity(0.95), location: 0.82),
                    .init(color: MarinerPalette.overlayScrim, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
        client: MarinerClient,
        genres: [String] = [],
        playbackMode: String? = nil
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
            genres: genres,
            playbackMode: playbackMode,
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

/// A separate disclosure per grid keeps the control in reach even when
/// expanding a long list. Changing the title resets both disclosures.
struct MacLibraryCreditsSection: View {
    @MarinerStrings private var strings
    let itemID: String
    let cast: [CastSummary]
    let crew: [CrewSummary]
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout
    @ScaledMetric(relativeTo: .subheadline) private var cardWidth: CGFloat = 220
    @State private var singleColumn = false

    private var columns: [GridItem] {
        let size: GridItem.Size = singleColumn ? .flexible(minimum: 0) : .adaptive(minimum: cardWidth)
        return [GridItem(size, spacing: layout.density.rowSpacing, alignment: .top)]
    }

    var body: some View {
        if !cast.isEmpty || !crew.isEmpty {
            VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                if !cast.isEmpty {
                    MacCreditDisclosure(
                        identifier: "cast",
                        title: strings.detail.cast,
                        canExpand: CreditSectionPolicy.showsCastToggle(count: cast.count)
                    ) { expanded in
                        LazyVGrid(columns: columns, spacing: layout.density.rowSpacing) {
                            ForEach(CreditSectionPolicy.visibleCast(cast, expanded: expanded)) { member in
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
                    MacCreditDisclosure(
                        identifier: "crew",
                        title: strings.detail.crew,
                        canExpand: CreditSectionPolicy.showsCrewToggle(count: crew.count)
                    ) { expanded in
                        LazyVGrid(columns: columns, spacing: layout.density.rowSpacing) {
                            ForEach(CreditSectionPolicy.visibleCrew(crew, expanded: expanded)) { member in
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
            .id(itemID)
            .padding(.horizontal, singleColumn ? MarinerSpacing.xs : 0)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) { [cardWidth] proxy in
                proxy.size.width < cardWidth
            } action: { narrow in
                singleColumn = narrow
            }
        }
    }
}

private struct MacCreditDisclosure<Content: View>: View {
    @MarinerStrings private var strings
    let identifier: String
    let title: String
    let canExpand: Bool
    @ViewBuilder let content: (Bool) -> Content
    @State private var expanded = false
    @FocusState private var headerFocused: Bool
    @AccessibilityFocusState private var headerAccessibilityFocused: Bool

    var body: some View {
        MacLibraryDetailSection(title: title) {
            if canExpand {
                disclosureButton(atEnd: false)
                    .focused($headerFocused)
                    .accessibilityFocused($headerAccessibilityFocused)
            }
            content(expanded && canExpand)
            if canExpand && expanded {
                disclosureButton(atEnd: true)
            }
        }
    }

    private func disclosureButton(atEnd: Bool) -> some View {
        let action = expanded ? strings.detail.showLess : strings.detail.showMore
        return Button {
            if atEnd {
                headerFocused = true
                headerAccessibilityFocused = true
            }
            expanded.toggle()
        } label: {
            Label(action, systemImage: expanded ? "chevron.up" : "chevron.down")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(MacLibrarySecondaryButtonStyle())
        .accessibilityLabel(Text(verbatim: action))
        .accessibilityValue(Text(verbatim: title))
        .accessibilityIdentifier("credits.\(identifier).\(atEnd ? "footer" : "header")")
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
