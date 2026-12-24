import MarinerKit
import SwiftUI

extension MarinerThemeLayout {
    func posterColumns(at size: DynamicTypeSize) -> [GridItem] {
        if size.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        let wide = cards.usesLandscapeAspect || density == .spacious
        let width: CGFloat = wide ? cards.gridMinimumWidth : (size > .large ? 144 : 100)
        return [GridItem(.adaptive(minimum: width), spacing: density.rowSpacing, alignment: .top)]
    }

    func personColumns(at size: DynamicTypeSize) -> [GridItem] {
        if size.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        let width: CGFloat = size > .large ? 160 : 136
        return [GridItem(.adaptive(minimum: width), spacing: density.gridSpacing, alignment: .top)]
    }
}

/// View model for a portrait (or square music) card. Derived from API models,
/// never stored in server state.
struct PosterCardData: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String?
    let artPath: String?
    let aspect: CGFloat
    let progress: Double?
}

extension MediaItem {
    var posterCardData: PosterCardData {
        posterCardData(locale: AppLanguage.locale.foundationLocale)
    }

    func posterCardData(locale: Locale) -> PosterCardData {
        PosterCardData(
            id: id,
            title: displayTitle,
            subtitle: contextLabel(locale: locale),
            artPath: posterUrl,
            aspect: 2.0 / 3.0,
            progress: progressFraction
        )
    }
}

extension LibraryEntry {
    func posterCardData(in strings: AppStrings) -> PosterCardData {
        switch self {
        case let .movie(item):
            PosterCardData(
                id: item.id,
                title: item.displayTitle,
                subtitle: item.year.map(String.init),
                artPath: item.posterUrl,
                aspect: 2.0 / 3.0,
                progress: nil
            )
        case let .music(item):
            PosterCardData(
                id: item.id,
                title: item.displayTitle,
                subtitle: item.year.map(String.init) ?? strings.common.music,
                artPath: item.posterUrl,
                aspect: 1,
                progress: nil
            )
        case let .tv(show, _):
            PosterCardData(
                id: show.id,
                title: show.displayTitle,
                subtitle: [strings.common.tv, show.year.map(String.init),
                           show.listingEpisodeCount.map(strings.episodesCount)]
                    .compactMap { $0 }.joined(separator: " · "),
                artPath: show.posterUrl,
                aspect: 2.0 / 3.0,
                progress: nil
            )
        }
    }
}

extension RelatedTitle {
    func posterCardData(in strings: AppStrings, locale: Locale) -> PosterCardData {
        let yearText = year?.formatted(.number.grouping(.never).locale(locale))
        let subtitle: String?
        switch kind {
        case .movie:
            subtitle = yearText
        case .show:
            subtitle = MediaFormatting.metadataLine(
                [strings.common.tv, yearText].compactMap { $0 },
                locale: locale
            )
        }
        return PosterCardData(
            id: id,
            title: title,
            subtitle: subtitle,
            artPath: posterUrl,
            aspect: 2.0 / 3.0,
            progress: nil
        )
    }
}

/// Poster-shaped card sized by its container: rails constrain width, grids
/// let columns decide. Aspect ratios come from the entry kind unless the
/// theme's `cards` role forces landscape art.
struct PosterCardView: View {
    let data: PosterCardData
    let client: MarinerClient
    var inRail = false
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            ZStack(alignment: .bottom) {
                RemoteImage(path: data.artPath, client: client)
                    .aspectRatio(layout.cards.aspectRatio(for: data.aspect), contentMode: .fit)
                    .fixedSize(horizontal: false, vertical: true)
                if let progress = data.progress {
                    ProgressLine(value: progress)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                }
            }
            .modifier(ArtworkFrame())
            .accessibilityHidden(true)

            // Lazy rails measure their first cell. Reserve two lines so
            // later, longer titles keep their year on the same baseline.
            Group {
                if inRail {
                    Text(data.title).lineLimit(2, reservesSpace: true)
                } else {
                    Text(data.title)
                }
            }
            .font(MarinerTypography.subheadlineSemibold)
            .foregroundStyle(MarinerPalette.textFoam)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .padding(.top, 2)
            if let subtitle = data.subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Landscape 16:9 card for in-progress and up-next items.
struct WideCardView: View {
    let item: MediaItem
    let client: MarinerClient
    var width: CGFloat = 212
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            RemoteImage(path: item.backdropUrl ?? item.posterUrl, client: client)
                .frame(width: width, height: width * 9.0 / 16.0)
                .overlay(alignment: .bottom) {
                    if let progress = item.progressFraction {
                        ProgressLine(value: progress)
                            .padding(MarinerSpacing.ten)
                            .background(LinearGradient(colors: [.clear, MarinerPalette.overlayScrim],
                                                        startPoint: .top, endPoint: .bottom))
                    }
                }
                .modifier(ArtworkFrame())
            Text(item.displayTitle)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
            if let subtitle = item.contextLabel(locale: locale) {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(1)
            }
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([item.displayTitle, item.contextLabel(locale: locale)].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Full-width Hearth spotlight card. Cinema themes put the lead artwork
/// behind a scrim; simple themes use a solid surface with the same content.
struct SpotlightCardView: View {
    @MarinerStrings private var strings
    let label: String
    let title: String
    let subtitle: String?
    let overview: String?
    let artPath: String?
    let progress: Double?
    let client: MarinerClient
    let destination: AppRoute
    let playableID: String?
    var playRoute: AppRoute? = nil
    var playAction: HomePlayAction = .play
    var duration: Double?
    @Namespace private var stage
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            switch layout.hero {
            case .none:
                EmptyView()
            case .cinema where layout.chrome.showsBackdropArtwork:
                CinemaStage(path: artPath, client: client,
                            spotlight: ArtworkDestination(route: destination, source: stage)) {
                    spotlightText
                }
            case .simple, .cinema:
                simpleCard
            }
        }
        .matchedTransitionSource(id: destination, in: stage)
    }

    private var simpleCard: some View {
        spotlightText
            .padding(layout.density.screenMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                    .stroke(
                        MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.65 : 0.45),
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .padding(.horizontal, layout.density.screenMargin)
    }

    private var spotlightText: some View {
        VStack(spacing: layout.density.textSpacing + 2) {
            HStack(spacing: MarinerSpacing.ten) {
                Capsule().frame(width: 20, height: 1).accessibilityHidden(true)
                Text(label.uppercased())
                    .font(.caption.weight(.bold))
                    .tracking(1.35)
                Capsule().frame(width: 20, height: 1).accessibilityHidden(true)
            }
            .foregroundStyle(MarinerPalette.accent)
            ArtworkLink(value: destination, enclosingSource: stage) {
                Text(title)
                    .font(MarinerTypography.hero.weight(.heavy))
                    .fontWidth(.expanded)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
            }
            if progress == nil, let overview = overview?.trimmedNonEmpty {
                Text(overview)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let progress {
                WatchTimeline(fraction: progress, duration: duration, label: label)
                    .frame(maxWidth: 460)
                    .padding(.top, MarinerSpacing.xs)
            }
            let actions = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: MarinerSpacing.sm))
                : AnyLayout(HStackLayout(spacing: MarinerSpacing.md))
            let resolvedPlayRoute = playRoute ?? playableID.map { AppRoute.player($0) }
            actions {
                if let resolvedPlayRoute {
                    NavigationLink(value: resolvedPlayRoute) {
                        MediaActionLabel(title: playAction.title(in: strings), symbol: "play.fill")
                    }
                    .accessibilityLabel(playAction.label(for: title, in: strings))
                    .accessibilityIdentifier("home.spotlight.play")
                }
                ArtworkLink(value: destination, enclosingSource: stage) {
                    MediaActionLabel(
                        title: strings.detail.details,
                        symbol: "info.circle",
                        primary: resolvedPlayRoute == nil
                    )
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 460)
            .padding(.top, MarinerSpacing.sm)
        }
        .multilineTextAlignment(.center)
    }
}

/// List companion to `PosterCardView`, shared by credits and compact browse
/// rows. Keeps the poster thumbnail, wrapped title and optional role label.
struct PosterListRowView: View {
    let data: PosterCardData
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.md) {
            RemoteImage(path: data.artPath, client: client)
                .frame(width: 56, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(data.title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = data.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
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
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .combine)
    }
}

/// Shared circular headshot with initials fallback, used by both the people
/// directory rows/grid cards and search people hits.
struct PersonAvatarView: View {
    let person: Person
    let client: MarinerClient
    var size: CGFloat = 56

    var body: some View {
        RemoteImage(
            path: person.headshotUrl,
            client: client,
            placeholder: .initials(MediaFormatting.initials(for: person.name))
        )
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// Adaptive people grid cell with a large headshot, wrapped name and credit
/// count. Accessibility text sizes switch to a leading horizontal layout.
struct PersonGridCardView: View {
    @MarinerStrings private var strings
    let person: Person
    let client: MarinerClient
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                horizontal
            } else {
                vertical
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.65 : 0.35),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(person.name), \(strings.creditCount(person.creditCount))")
    }

    private var vertical: some View {
        VStack(spacing: MarinerSpacing.md) {
            PersonAvatarView(person: person, client: client, size: 88)
            Text(person.name)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(strings.creditCount(person.creditCount))
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var horizontal: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.md) {
            PersonAvatarView(person: person, client: client, size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.creditCount(person.creditCount))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Compact people directory row shared by list mode and accessible layouts.
struct PersonListRowView: View {
    @MarinerStrings private var strings
    let person: Person
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(spacing: MarinerSpacing.md) {
            PersonAvatarView(person: person, client: client, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.creditCount(person.creditCount))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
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
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(person.name), \(strings.creditCount(person.creditCount))")
    }
}

/// Horizontal rail with a title. Ordering is preserved from the server feed.
struct MediaRowView<Item: Identifiable, Content: View>: View {
    let title: String
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            Text(title)
                .font(MarinerTypography.itemTitle)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.horizontal, layout.density.screenMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: layout.density.rowSpacing) {
                    ForEach(items) { item in
                        content(item)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, layout.density.screenMargin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Native equivalent of the WebUI item action menu. Every offered action is
/// gated by `MediaCardActionEligibility`, which reuses the detail screen's
/// missing/music/episode rules; unavailable remote play is never shown.
struct ItemActionMenu: View {
    enum Subject: Hashable {
        case item(MediaItem)
        case show(Show)

        var id: String {
            switch self {
            case let .item(item): item.id
            case let .show(show): show.id
            }
        }

        var title: String {
            switch self {
            case let .item(item): item.displayTitle
            case let .show(show): show.displayTitle
            }
        }
    }

    private struct DownloadRequest: Identifiable {
        let id: String
        let title: String
        let item: MediaItem?
    }

    @MarinerStrings private var strings
    let subject: Subject
    let eligibility: MediaCardActionEligibility
    let localDownloadID: String?
    let client: MarinerClient
    @State private var collectionTarget: CollectionTarget?
    @State private var downloadRequest: DownloadRequest?

    var body: some View {
        if eligibility.hasActions {
            menu
                .sheet(isPresented: collectionPresented) {
                    if let collectionTarget {
                        AddToCollectionView(target: collectionTarget, client: client)
                    }
                }
                .sheet(item: $downloadRequest) { request in
                    DownloadOptionsView(
                        itemId: request.id,
                        title: request.title,
                        client: client,
                        item: request.item
                    )
                }
        }
    }

    private var collectionPresented: Binding<Bool> {
        Binding(
            get: { collectionTarget != nil },
            set: { presented in
                if !presented { collectionTarget = nil }
            }
        )
    }

    private var menu: some View {
        Menu {
            menuContent
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(MarinerTypography.iconTitle2)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
                .background(Circle().fill(MarinerPalette.overlayScrim.opacity(0.55)))
        }
        .accessibilityLabel(strings.moreActions(subject.title))
    }

    @ViewBuilder
    private var menuContent: some View {
        switch subject {
        case let .item(item):
            if eligibility.canPlay {
                if eligibility.playsOfflineCopyOnly {
                    if let localDownloadID {
                        NavigationLink(value: AppRoute.offlinePlayer(itemId: item.id, downloadID: localDownloadID)) {
                            Label(strings.downloads.playOffline, systemImage: "play.fill")
                        }
                        .accessibilityLabel(strings.playOfflineNamed(item.displayTitle))
                    }
                } else {
                    NavigationLink(value: AppRoute.player(item.id)) {
                        Label(strings.common.play, systemImage: "play.fill")
                    }
                    .accessibilityLabel(strings.playNamed(item.displayTitle))
                }
            }
            if eligibility.canAddToCollection {
                Button {
                    collectionTarget = .item(item.id)
                } label: {
                    Label(strings.collections.addToCollection, systemImage: "rectangle.stack.badge.plus")
                }
                .accessibilityLabel(strings.addToCollectionNamed(item.displayTitle))
            }
            if eligibility.canDownload {
                Button {
                    downloadRequest = DownloadRequest(
                        id: item.id,
                        title: item.displayTitle,
                        item: item
                    )
                } label: {
                    Label(strings.downloads.download, systemImage: "arrow.down.circle")
                }
                .accessibilityLabel(strings.downloadNamed(item.displayTitle))
            }
        case let .show(show):
            if eligibility.canAddToCollection {
                Button {
                    collectionTarget = .show(show.id)
                } label: {
                    Label(strings.collections.addToCollection, systemImage: "rectangle.stack.badge.plus")
                }
                .accessibilityLabel(strings.addToCollectionNamed(show.displayTitle))
            }
        }
    }
}

extension LibraryEntry {
    var actionMenuSubject: ItemActionMenu.Subject {
        switch self {
        case let .movie(item), let .music(item):
            .item(item)
        case let .tv(show, _):
            .show(show)
        }
    }

    var mediaItem: MediaItem? {
        switch self {
        case let .movie(item), let .music(item): item
        case .tv: nil
        }
    }
}
