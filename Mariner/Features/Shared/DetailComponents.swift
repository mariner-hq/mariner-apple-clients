import MarinerKit
import SwiftUI

extension MediaFormatting {
    /// Keep a Latin rating or codec from changing the reading order of the
    /// following Arabic duration. Each field resolves its own base direction.
    static func metadataLine(_ fields: [String], locale: Locale) -> String {
        guard locale.language.characterDirection == .rightToLeft, fields.count > 1 else {
            return fields.joined(separator: " · ")
        }
        return "\u{200F}" + fields.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " · ")
    }
}

/// Shared detail header: backdrop with scrim, poster, title, metadata and
/// overview. Actions are supplied by the owning screen; omitted when absent.
struct DetailHeroView<Actions: View>: View {
    let title: String
    let eyebrow: String?
    let badge: String?
    let secondaryBadge: String?
    let metadata: [String]
    let overview: String?
    let backdropPath: String?
    let posterPath: String?
    let backLinkTitle: String?
    let backLinkDestination: AppRoute?
    let client: MarinerClient
    let actions: () -> Actions
    @Environment(\.locale) private var locale
    @Environment(\.marinerLayout) private var layout
    @Environment(\.marinerViewportSize) private var viewport

    init(
        title: String,
        eyebrow: String? = nil,
        badge: String? = nil,
        secondaryBadge: String? = nil,
        metadata: [String] = [],
        overview: String? = nil,
        backdropPath: String? = nil,
        posterPath: String? = nil,
        backLinkTitle: String? = nil,
        backLinkDestination: AppRoute? = nil,
        client: MarinerClient,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.title = title
        self.eyebrow = eyebrow
        self.badge = badge
        self.secondaryBadge = secondaryBadge
        self.metadata = metadata
        self.overview = overview
        self.backdropPath = backdropPath
        self.posterPath = posterPath
        self.backLinkTitle = backLinkTitle
        self.backLinkDestination = backLinkDestination
        self.client = client
        self.actions = actions
    }

    var body: some View {
        let sideBySide = Actions.self != EmptyView.self && viewport.width >= 620
            && viewport.width > viewport.height && viewport.height < 500 && typeSize <= .xLarge
        let composition = sideBySide
            ? AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.lg))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: layout.density.textSpacing + 8))
        VStack(alignment: .leading, spacing: layout.density.textSpacing + 8) {
            composition {
                if !sideBySide, layout.chrome.showsBackdropArtwork, layout.hero == .cinema,
                   let path = backdropPath?.trimmedNonEmpty {
                    CinemaStage(path: path, client: client) { identity }
                } else {
                    flatHeader
                        .frame(width: sideBySide ? viewport.width * 0.46 : nil)
                }

                actions()
                    .padding(.horizontal, sideBySide ? 0 : layout.density.screenMargin)
                    .padding(.trailing, sideBySide ? layout.density.screenMargin : 0)
            }

            if let overview = overview?.trimmedNonEmpty {
                Text(overview)
                    .font(.body)
                    .lineSpacing(3)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 680, alignment: .leading)
                    .padding(.horizontal, layout.density.screenMargin)
            }

        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var identity: some View {
        let stack = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: MarinerSpacing.lg))
        return stack {
            posterImage
            titleBlock
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var flatHeader: some View {
        identity
            .padding(layout.density.screenMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if layout.chrome.showsBackdropArtwork, layout.hero == .cinema,
                   let art = backdropPath?.trimmedNonEmpty ?? posterPath {
                    RemoteImage(path: art, client: client)
                        .blur(radius: 28, opaque: true)
                        .opacity(0.19)
                        .accessibilityHidden(true)
                }
            }
            .modifier(ArtworkFrame())
            .padding(.horizontal, layout.density.screenMargin)
    }

    private var posterImage: some View {
        RemoteImage(path: posterPath, client: client)
            .frame(width: sizeClass == .regular ? 136 : 96, height: sizeClass == .regular ? 204 : 144)
            .modifier(ArtworkFrame())
            .shadow(color: MarinerPalette.overlayScrim.opacity(0.35), radius: 10, y: 5)
            .accessibilityHidden(true)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let backLinkTitle, let backLinkDestination {
                NavigationLink(value: backLinkDestination) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.backward")
                            .font(MarinerTypography.captionSemibold)
                            .flipsForRightToLeftLayoutDirection(true)
                            .accessibilityHidden(true)
                        Text(backLinkTitle)
                            .font(MarinerTypography.footnoteSemibold)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(backLinkTitle)
            }
            if let eyebrow = eyebrow?.trimmedNonEmpty {
                Text(eyebrow.uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(1.1)
                    .foregroundStyle(MarinerPalette.accent)
            }
            Text(title)
                .font(sizeClass == .regular ? MarinerTypography.hero : MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            if let badge = badge?.trimmedNonEmpty,
               let secondary = secondaryBadge?.trimmedNonEmpty {
                FlowLayout(spacing: 8) {
                    badgePill(badge, emphasized: true)
                    badgePill(secondary, emphasized: false)
                }
            } else if let badge = badge?.trimmedNonEmpty {
                badgePill(badge, emphasized: true)
            } else if let secondary = secondaryBadge?.trimmedNonEmpty {
                badgePill(secondary, emphasized: false)
            }
            if !metadata.isEmpty {
                Text(MediaFormatting.metadataLine(metadata, locale: locale))
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func badgePill(_ text: String, emphasized: Bool) -> some View {
        Text(text)
            .font(MarinerTypography.footnoteSemibold)
            .foregroundStyle(emphasized ? MarinerPalette.warning : MarinerPalette.onSurfaceVariant)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, MarinerSpacing.sm)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(
                    emphasized
                        ? MarinerPalette.warning.opacity(0.14)
                        : MarinerPalette.surfaceContainerHigh
                )
            )
            .overlay(
                Capsule().stroke(
                    emphasized
                        ? MarinerPalette.warning.opacity(0.45)
                        : MarinerPalette.outlineVariant.opacity(0.8),
                    lineWidth: 1
                )
            )
            .accessibilityLabel(text)
    }
}

extension DetailHeroView where Actions == EmptyView {
    init(
        title: String,
        eyebrow: String? = nil,
        badge: String? = nil,
        secondaryBadge: String? = nil,
        metadata: [String] = [],
        overview: String? = nil,
        backdropPath: String? = nil,
        posterPath: String? = nil,
        backLinkTitle: String? = nil,
        backLinkDestination: AppRoute? = nil,
        client: MarinerClient
    ) {
        self.init(
            title: title,
            eyebrow: eyebrow,
            badge: badge,
            secondaryBadge: secondaryBadge,
            metadata: metadata,
            overview: overview,
            backdropPath: backdropPath,
            posterPath: posterPath,
            backLinkTitle: backLinkTitle,
            backLinkDestination: backLinkDestination,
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
                .font(MarinerTypography.itemTitle)
                .accessibilityAddTraits(.isHeader)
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

/// Tappable genre chip navigating to the existing genre browse route.
struct GenreChipLink: View {
    @MarinerStrings private var strings
    let genre: GenreSummary

    var body: some View {
        let name = strings.genreName(genre)
        NavigationLink(value: AppRoute.genre(id: genre.id, name: name)) {
            TagChipView(text: name)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.openGenre(name))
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
                        GenreChipLink(genre: genre)
                    }
                }
            }
        }
    }
}

/// Related titles rail for detail pages. The section owns its store, reloads
/// when the typed source changes, hides empty rows, keeps failures retryable
/// inline and routes session expiry through the shared session handler.
struct RelatedTitlesSectionView: View {
    @MarinerStrings private var strings
    let source: RelatedTitlesSource
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @State private var store = RelatedTitlesStore()

    var body: some View {
        // Keep the task mounted even when the optional row starts empty.
        VStack(spacing: 0) { content }
            .task(id: LoadID(namespace: client.cacheNamespace, source: source)) {
                await store.load(source, client: client)
            }
            .onChange(of: store.authExpired) { _, expired in
                if expired, store.matches(source, client: client) {
                    session.handleUnauthorized(for: client)
                }
            }
    }

    private struct LoadID: Equatable {
        let namespace: UUID
        let source: RelatedTitlesSource
    }

    @ViewBuilder
    private var content: some View {
        if store.matches(source, client: client) {
            if store.items.isEmpty {
                if let error = store.errorMessage {
                    errorSection(error)
                }
            } else {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    if let error = store.errorMessage {
                        MarinerInlineErrorView(message: error, retry: retry)
                            .padding(.horizontal, layout.density.screenMargin)
                    }
                    MediaRowView(title: strings.detail.related, items: store.items) { title in
                        ArtworkLink(value: AppRoute(related: title)) {
                            PosterCardView(
                                data: title.posterCardData(in: strings, locale: locale),
                                client: client,
                                inRail: true
                            )
                            .frame(width: layout.cards.railCardWidth, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func errorSection(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            Text(strings.detail.related)
                .font(MarinerTypography.itemTitle)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(MarinerPalette.textFoam)
            MarinerInlineErrorView(message: error, retry: retry)
        }
        .padding(.horizontal, layout.density.screenMargin)
    }

    private func retry() {
        Task { await store.load(source, client: client, force: true) }
    }
}

/// Aggregated cast and crew sections, reusable across item, show and season detail.
struct CastCrewSectionView: View {
    @MarinerStrings private var strings
    let cast: [CastSummary]
    let crew: [CrewSummary]
    let client: MarinerClient
    @Environment(\.viewerNavigation) private var navigation
    @Environment(\.marinerLayout) private var layout
    @State private var castExpanded: Bool
    @State private var crewExpanded: Bool

    init(
        cast: [CastSummary],
        crew: [CrewSummary],
        client: MarinerClient,
        castInitiallyExpanded: Bool = false,
        crewInitiallyExpanded: Bool = false
    ) {
        self.cast = cast
        self.crew = crew
        self.client = client
        _castExpanded = State(initialValue: castInitiallyExpanded)
        _crewExpanded = State(initialValue: crewInitiallyExpanded)
    }

    var body: some View {
        if cast.isEmpty && crew.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: layout.density.detailSpacing - 2) {
                if !cast.isEmpty {
                    MediaRowView(
                        title: strings.detail.cast,
                        items: CreditSectionPolicy.visibleCast(cast, expanded: castExpanded)
                    ) { member in
                        credit(personId: member.personId, name: member.name,
                               role: member.characterName, headshot: member.headshotUrl)
                    }
                    if CreditSectionPolicy.showsCastToggle(count: cast.count) {
                        ExpandToggleButton(expanded: castExpanded) {
                            castExpanded.toggle()
                        }
                        .padding(.horizontal, layout.density.screenMargin)
                    }
                }

                if !crew.isEmpty {
                    MediaRowView(
                        title: strings.detail.crew,
                        items: CreditSectionPolicy.visibleCrew(crew, expanded: crewExpanded)
                    ) { member in
                        credit(personId: member.personId, name: member.name,
                               role: member.job, headshot: member.headshotUrl)
                    }
                    if CreditSectionPolicy.showsCrewToggle(count: crew.count) {
                        ExpandToggleButton(expanded: crewExpanded) {
                            crewExpanded.toggle()
                        }
                        .padding(.horizontal, layout.density.screenMargin)
                    }
                }
            }
            .onChange(of: cast) { _, _ in castExpanded = false }
            .onChange(of: crew) { _, _ in crewExpanded = false }
        }
    }

    @ViewBuilder
    private func credit(personId: String, name: String, role: String?, headshot: String?) -> some View {
        let card = CreditCardView(name: name, role: role?.trimmedNonEmpty, headshot: headshot, client: client)
        if navigation == .full, let id = personId.trimmedNonEmpty {
            ArtworkLink(value: .person(id: id, name: name)) {
                card
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                [strings.openPerson(name), role?.trimmedNonEmpty]
                    .compactMap { $0 }
                    .joined(separator: ", ")
            )
        } else {
            card
        }
    }
}

private struct ExpandToggleButton: View {
    @MarinerStrings private var strings
    let expanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(expanded ? strings.detail.showLess : strings.detail.showMore)
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityLabel(expanded ? strings.detail.showLess : strings.detail.showMore)
    }
}

private struct CreditCardView: View {
    let name: String
    let role: String?
    let headshot: String?
    let client: MarinerClient
    @ScaledMetric(relativeTo: .footnote) private var cardWidth = 108.0

    var body: some View {
        VStack(spacing: 6) {
            RemoteImage(
                path: headshot,
                client: client,
                placeholder: .initials(MediaFormatting.initials(for: name))
            )
            .accessibilityHidden(true)
            .frame(width: 82, height: 82)
            .clipShape(Circle())
            .overlay(Circle().stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1))

            Text(name)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
            if let role {
                Text(role)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(width: max(108, cardWidth))
        .accessibilityElement(children: .combine)
        .accessibilityLabel([name, role].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A direct playback destination on season pages.
struct EpisodeRowView: View {
    @MarinerStrings private var strings
    let item: MediaItem
    let client: MarinerClient
    var showsRating: Bool?
    @Environment(\.marinerShowsRatingText) private var showsRatingByDefault
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    var body: some View {
        let stack = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
            : AnyLayout(HStackLayout(alignment: .top, spacing: MarinerSpacing.md))
        stack {
            ZStack(alignment: .bottom) {
                RemoteImage(path: item.backdropUrl ?? item.posterUrl, client: client)
                    .aspectRatio(16.0 / 9, contentMode: .fit)
                    .overlay {
                        if item.missingSince == nil {
                            Image(systemName: "play.fill")
                                .font(MarinerTypography.iconBody)
                                .foregroundStyle(MarinerPalette.onMedia)
                                .padding(MarinerSpacing.ten)
                                .background(MarinerPalette.overlayScrim, in: Circle())
                                .accessibilityHidden(true)
                        }
                    }
                if let progress = item.progressFraction {
                    ProgressLine(value: progress)
                        .padding(.horizontal, MarinerSpacing.xs)
                        .padding(.bottom, MarinerSpacing.xs)
                }
            }
            .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 146)
            .modifier(ArtworkFrame())

            VStack(alignment: .leading, spacing: 3) {
                VStack(alignment: .leading, spacing: 4) {
                    if let episode = item.episodeNumber {
                        Text(strings.episodeNumber(episode, locale: locale))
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var metadataLine: String? {
        var parts: [String] = []
        if let runtime = MediaFormatting.runtimeText(minutes: item.runtime, locale: locale) { parts.append(runtime) }
        if showsRating ?? showsRatingByDefault, let rating = item.contentRating?.trimmedNonEmpty {
            parts.append(rating)
        }
        return parts.isEmpty ? nil : MediaFormatting.metadataLine(parts, locale: locale)
    }

    private var accessibilityLabel: String {
        var parts = [item.contextLabel(locale: locale), item.displayTitle].compactMap { $0 }
        if let metadataLine { parts.append(metadataLine) }
        return parts.joined(separator: ", ")
    }
}

/// One season row on a show detail page.
struct SeasonRowView: View {
    let season: Season
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stack = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
            : AnyLayout(HStackLayout(spacing: MarinerSpacing.md))
        stack {
            RemoteImage(path: season.posterUrl ?? season.backdropUrl, client: client)
                .frame(width: 76, height: 114)
                .modifier(ArtworkFrame())

            VStack(alignment: .leading, spacing: 4) {
                Text(season.displayTitle)
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                if let year = season.year {
                    Text(String(year))
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
                if let overview = season.overview?.trimmedNonEmpty {
                    Text(overview)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                        .multilineTextAlignment(.leading)
                }
            }
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityHidden(true)
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if layout.chrome.showsBackdropArtwork, let path = season.backdropUrl {
                RemoteImage(path: path, client: client)
                    .opacity(0.14)
                    .accessibilityHidden(true)
            }
        }
        .modifier(ArtworkFrame())
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct DetailActionButton: View {
    let title: String
    let icon: String
    var busy = false
    let perform: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Button(action: perform) {
            VStack(spacing: MarinerSpacing.xs) {
                Group {
                    if busy { ProgressView() } else { Image(systemName: icon) }
                }
                .font(MarinerTypography.iconTitle2Regular)
                .frame(minHeight: 32)
                Text(title)
                    .font(MarinerTypography.captionSemibold)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(MarinerPalette.textFoam)
            .frame(maxWidth: .infinity, minHeight: max(52, layout.targets.minimumTargetHeight))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(title)
    }
}

struct FavoriteButton: View {
    @MarinerStrings private var strings
    let isFavorite: Bool
    let isUpdating: Bool
    let action: () -> Void

    var body: some View {
        DetailActionButton(
            title: isFavorite ? strings.common.favorited : strings.common.favorite,
            icon: isFavorite ? "heart.fill" : "heart",
            busy: isUpdating,
            perform: action
        )
        .accessibilityLabel(isFavorite ? strings.common.removeFavorite : strings.common.addFavorite)
    }
}
