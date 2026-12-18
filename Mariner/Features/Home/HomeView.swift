import MarinerKit
import SwiftUI

struct HomeView: View {
    @MarinerStrings private var strings
    let store: HomeStore
    let client: MarinerClient
    let displayName: String

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .marinerContentWidth()
                    .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .cinemaScrollSurface()
            .marinerScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .marinerDestinations(client: client)
            .refreshable {
                await store.refresh(client: client)
            }
            .task {
                await store.load(client: client)
            }
            .onReceive(NotificationCenter.default.publisher(for: .homeFeedDidChange)) { _ in
                Task { await store.refresh(client: client) }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            HomeLoadingView()
        case let .failed(message):
            MarinerMessageView(
                title: strings.home.couldNotLoad,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: {
                    Task { await store.refresh(client: client) }
                }
            )
            .padding(.top, 48)
        case let .loaded(feed):
            HomeFeedView(feed: feed, client: client, displayName: displayName)
        }
    }
}

private struct HomeLoadingView: View {
    @MarinerStrings private var strings
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if layout.hero.showsSpotlight {
                LinearGradient(colors: [MarinerPalette.surfaceContainerHigh, MarinerPalette.background],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: layout.hero.spotlightHeight ?? 168)
                    .overlay {
                        ProgressView().tint(MarinerPalette.accent)
                    }
            }
            Capsule()
                .fill(MarinerPalette.surfaceContainerHigh)
                .frame(width: 156, height: 22)
                .padding(.horizontal, layout.density.screenMargin)

            HStack(spacing: layout.density.rowSpacing) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer.opacity(0.6))
                        .frame(
                            width: layout.cards.railCardWidth,
                            height: layout.cards.railCardWidth * (layout.cards.usesLandscapeAspect ? 9.0 / 16.0 : 1.5)
                        )
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()

        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strings.home.loadingAccessibility)
    }
}

private struct HomeFeedView: View {
    @MarinerStrings private var strings
    let feed: HomeResponse
    let client: MarinerClient
    let displayName: String
    @Environment(\.viewerNavigation) private var navigation
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.marinerLayout) private var layout
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.locale) private var locale

    private var railWidth: CGFloat {
        sizeClass == .regular && !layout.cards.usesLandscapeAspect ? 156 : layout.cards.railCardWidth
    }

    private func hasRows(in feed: HomeResponse) -> Bool {
        !feed.continueWatching.isEmpty
            || !feed.upNext.isEmpty
            || !feed.featured.isEmpty
            || !feed.favorites.isEmpty
            || !feed.recentlyAdded.isEmpty
    }

    var body: some View {
        let feed = feed.videoFeed
        let selection = feed.spotlight(at: Date())
        let lead = layout.hero.showsSpotlight && feed.hasLibraries && feed.hasItems
            ? spotlight(selection)
            : nil
        let showsRows = hasRows(in: feed)
        let cinematic = lead != nil && layout.hero == .cinema && layout.chrome.showsBackdropArtwork
        VStack(alignment: .leading, spacing: layout.density.sectionSpacing) {
            if !cinematic {
                masthead(overArt: false)
            }

            if !feed.hasLibraries {
                MarinerMessageView(
                    title: strings.home.noLibrariesTitle,
                    message: strings.home.noLibrariesMessage
                )
            } else if !feed.hasItems {
                MarinerMessageView(
                    title: strings.home.gettingReadyTitle,
                    message: strings.home.gettingReadyMessage
                )
            } else if lead == nil && !showsRows {
                MarinerMessageView(
                    title: strings.home.nothingTitle,
                    message: strings.home.nothingMessage
                )
            } else {
                if let lead {
                    SpotlightCardView(
                        label: lead.label, title: lead.title, subtitle: lead.subtitle,
                        overview: lead.overview, artPath: lead.artPath,
                        progress: lead.progress, client: client,
                        destination: lead.route, playableID: lead.playableID, duration: lead.duration
                    )
                    .overlay(alignment: .top) {
                        if cinematic { masthead(overArt: true) }
                    }
                }

                rows(feed, selection)
            }
        }
    }

    private func masthead(overArt: Bool) -> some View {
        HStack(spacing: MarinerSpacing.sm) {
            Image("PortLight").resizable().scaledToFit()
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)
            if overArt {
                Text("Mariner")
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .shadow(color: MarinerPalette.overlayScrim, radius: 5)
            } else {
                Text(strings.welcome(displayName))
                    .font(MarinerTypography.itemTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
            }
            Spacer(minLength: 0)
            if navigation == .full {
                NavigationLink(value: AppRoute.search) {
                    Image(systemName: "magnifyingglass")
                        .font(MarinerTypography.iconHeadline)
                        .foregroundStyle(overArt ? MarinerPalette.onMedia : MarinerPalette.textFoam)
                        .frame(width: 44, height: 44)
                        .background(overArt ? MarinerPalette.overlayScrim : MarinerPalette.surfaceContainer, in: Circle())
                }
                .accessibilityLabel(strings.more.search)
            }
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.vertical, MarinerSpacing.sm)
    }

    private func metadata(_ item: MediaItem) -> String? {
        if item.episodeNumber != nil { return item.contextLabel(locale: locale) }
        let fields = item.detailMetadata(showingRating: showsRating, locale: locale)
        return MediaFormatting.metadataLine(fields, locale: locale).trimmedNonEmpty
    }

    private func spotlight(_ selection: HomeSpotlight) -> SpotlightData? {
        switch selection {
        case let .resume(item):
            return SpotlightData(
                label: strings.home.continueWatching,
                title: item.displayTitle,
                subtitle: metadata(item),
                overview: item.overview,
                artPath: item.backdropUrl ?? item.posterUrl,
                progress: item.progressFraction,
                route: AppRoute(item: item),
                playableID: item.missingSince == nil && item.albumId == nil ? item.id : nil,
                duration: item.durationSeconds
            )
        case let .next(item):
            return SpotlightData(
                label: strings.home.upNext,
                title: item.displayTitle,
                subtitle: metadata(item),
                overview: item.overview,
                artPath: item.backdropUrl ?? item.posterUrl,
                progress: nil,
                route: AppRoute(item: item),
                playableID: item.missingSince == nil && item.albumId == nil ? item.id : nil
            )
        case let .featured(featured):
            switch featured {
            case let .tv(show, _):
                let fields = [
                    strings.common.tv,
                    show.year.map { $0.formatted(.number.grouping(.never).locale(locale)) },
                ].compactMap { $0 }
                return SpotlightData(
                    label: strings.home.featured,
                    title: show.displayTitle,
                    subtitle: MediaFormatting.metadataLine(fields, locale: locale).trimmedNonEmpty,
                    overview: show.overview,
                    artPath: show.backdropUrl ?? show.posterUrl,
                    progress: nil,
                    route: AppRoute(show: show)
                )
            case let .movie(movie):
                return SpotlightData(
                    label: strings.home.featured,
                    title: movie.displayTitle,
                    subtitle: metadata(movie),
                    overview: movie.overview,
                    artPath: movie.backdropUrl ?? movie.posterUrl,
                    progress: nil,
                    route: AppRoute(item: movie),
                    playableID: movie.missingSince == nil ? movie.id : nil
                )
            case .music:
                return nil
            }
        case .empty:
            return nil
        }
    }

    private func promotedResumeID(_ selection: HomeSpotlight) -> String? {
        guard layout.hero.showsSpotlight, case let .resume(item) = selection else { return nil }
        return item.id
    }

    private func promotedNextID(_ selection: HomeSpotlight) -> String? {
        guard layout.hero.showsSpotlight, case let .next(item) = selection else { return nil }
        return item.id
    }

    private func promotedFeaturedID(_ selection: HomeSpotlight) -> String? {
        guard layout.hero.showsSpotlight, case let .featured(entry) = selection else { return nil }
        return entry.id
    }

    @ViewBuilder
    private func rows(_ feed: HomeResponse, _ selection: HomeSpotlight) -> some View {
        let resumeID = promotedResumeID(selection)
        let continueWatching = feed.continueWatching.filter { $0.id != resumeID }
        if !continueWatching.isEmpty {
            MediaRowView(title: strings.home.continueWatching, items: continueWatching) { item in
                ArtworkLink(value: AppRoute(item: item)) {
                    WideCardView(item: item, client: client)
                }
                .buttonStyle(.plain)
            }
        }

        let nextID = promotedNextID(selection)
        let upNext = feed.upNext.filter { $0.id != nextID }
        if !upNext.isEmpty {
            MediaRowView(title: strings.home.upNext, items: upNext) { item in
                ArtworkLink(value: AppRoute(item: item)) {
                    WideCardView(item: item, client: client)
                }
                .buttonStyle(.plain)
            }
        }

        let featuredID = promotedFeaturedID(selection)
        let featured = feed.featured.filter { $0.id != featuredID }
        if !featured.isEmpty {
            MediaRowView(title: strings.home.featured, items: featured) { entry in
                ArtworkLink(value: AppRoute(entry: entry)) {
                    PosterCardView(data: entry.posterCardData(in: strings), client: client, inRail: true)
                        .frame(width: railWidth, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }

        if !feed.favorites.isEmpty {
            MediaRowView(title: strings.home.myFavorites, items: feed.favorites) { item in
                ArtworkLink(value: AppRoute(item: item)) {
                    PosterCardView(data: item.posterCardData(locale: locale), client: client, inRail: true)
                        .frame(width: railWidth, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }

        ForEach(feed.recentlyAdded) { row in
            if !row.recentlyAdded.isEmpty {
                MediaRowView(title: row.library.name, items: row.recentlyAdded) { entry in
                    ArtworkLink(value: AppRoute(entry: entry)) {
                        PosterCardView(data: entry.posterCardData(in: strings), client: client, inRail: true)
                            .frame(width: railWidth, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct SpotlightData {
    let label: String
    let title: String
    let subtitle: String?
    let overview: String?
    let artPath: String?
    let progress: Double?
    let route: AppRoute
    var playableID: String?
    var duration: Double?
}
