import MarinerKit
import SwiftUI

/// Player-triggered Home refreshes carry the originating account namespace so
/// a late completion cannot refresh a different signed-in account. Generic
/// mutations such as favorites post without an object and stay unscoped.
enum HomeFeedRefreshScope {
    static func matches(_ object: Any?, client: MarinerClient) -> Bool {
        guard let scope = object as? String else { return object == nil }
        return scope == client.cacheNamespace.uuidString
    }
}

enum HomeOfflineDownloadsRoutePolicy {
    static func showsRoute(
        navigation: MarinerNavSet,
        isCurrentViewer: Bool,
        hasValidatedLocalCopies: Bool
    ) -> Bool {
        guard isCurrentViewer, hasValidatedLocalCopies else { return false }
        return OfflineDownloadsNavigationPolicy.allowsDownloads(
            for: navigation,
            hasLocalCopies: hasValidatedLocalCopies
        )
    }
}

private struct HomeOfflineDownloadsTrigger: Equatable {
    let namespace: UUID
    let snapshotGeneration: UInt64
    let currentViewer: Bool
    let requested: Bool
}

private struct HomeLocalContinueWatchingTrigger: Equatable {
    let namespace: UUID
    let snapshotGeneration: UInt64
    let resumeRevision: UInt64
    let currentViewer: Bool
    let requested: Bool
}

struct HomeView: View {
    @MarinerStrings private var strings
    let store: HomeStore
    let client: MarinerClient
    let displayName: String
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var downloads: DownloadsStore?
    @Environment(ThemeStore.self) private var theme: ThemeStore?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.viewerNavigation) private var navigation
    @Environment(\.marinerLayout) private var layout
    @Environment(PartyDiscoveryStore.self) private var partyDiscovery
    @State private var partyStore = PartiesStore()
    @State private var isVisible = false
    @State private var partyDestination: HomePartyDestination?
    @State private var offlineDownloads = OfflinePlaybackAvailability()
    @State private var localContinueWatching = HomeLocalContinueWatchingStore()
    @AppStorage("mariner.selectedTab") private var selectedTab = 0

    private var pollsPartyDiscovery: Bool {
        PartyDiscoveryPolicy.homePolling(
            isVisible: isVisible,
            selectedTab: selectedTab,
            sceneActive: scenePhase == .active,
            fullNavigation: navigation == .full,
            showsSpotlight: layout.hero.showsSpotlight,
            authExpired: partyDiscovery.authExpired,
            sheetPresented: partyDestination != nil,
            layoutReady: theme?.isBootSettled ?? true
        )
    }

    private var isHomeFailed: Bool { if case .failed = store.state { true } else { false } }

    private var isCurrentViewer: Bool {
        session.isCurrent(client) && !store.authExpired
            && downloads.map { !$0.isInvalidated && !$0.authExpired } == true
    }

    private var offlineDownloadsTrigger: HomeOfflineDownloadsTrigger {
        let snapshot = downloads?.localCopiesSnapshot ?? .empty
        let currentViewer = isCurrentViewer
        return HomeOfflineDownloadsTrigger(
            namespace: client.cacheNamespace,
            snapshotGeneration: snapshot.generation,
            currentViewer: currentViewer,
            requested: isHomeFailed && isVisible && scenePhase == .active && currentViewer
        )
    }

    private var showsDownloadsRoute: Bool {
        HomeOfflineDownloadsRoutePolicy.showsRoute(
            navigation: navigation,
            isCurrentViewer: isCurrentViewer,
            hasValidatedLocalCopies: offlineDownloads.hasValidatedPlayableCopies
        )
    }

    private var localContinueWatchingTrigger: HomeLocalContinueWatchingTrigger {
        let snapshot = downloads?.localCopiesSnapshot ?? .empty
        let currentViewer = isCurrentViewer
        return HomeLocalContinueWatchingTrigger(
            namespace: client.cacheNamespace,
            snapshotGeneration: snapshot.generation,
            resumeRevision: downloads?.localResumeRevision ?? 0,
            currentViewer: currentViewer,
            requested: isVisible && scenePhase == .active && currentViewer
        )
    }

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
                if isCurrentViewer { session.itemEnrichment?.refresh(client: client) }
                if pollsPartyDiscovery {
                    async let feed: Void = store.refresh(client: client)
                    async let parties: Void = partyDiscovery.refresh(client: client)
                    _ = await (feed, parties)
                } else {
                    await store.refresh(client: client)
                }
            }
            .task {
                await store.load(client: client)
            }
            .task(id: offlineDownloadsTrigger) {
                guard offlineDownloadsTrigger.requested else {
                    offlineDownloads.reset()
                    return
                }
                await offlineDownloads.refresh(downloads: downloads) {
                    isCurrentViewer
                }
            }
            .task(id: localContinueWatchingTrigger) {
                guard localContinueWatchingTrigger.requested, let downloads else {
                    localContinueWatching.reset()
                    return
                }
                await localContinueWatching.refresh(downloads: downloads) {
                    isCurrentViewer
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .homeFeedDidChange)) { notification in
                guard session.isCurrent(client),
                      HomeFeedRefreshScope.matches(notification.object, client: client)
                else { return }
                Task { await store.refresh(client: client) }
            }
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .task(id: pollsPartyDiscovery) {
                guard pollsPartyDiscovery else { return }
                await partyDiscovery.monitor(client: client)
            }
            .onChange(of: partyStore.authExpired) { _, expired in
                if expired { session.handleUnauthorized(for: client) }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, isCurrentViewer else { return }
                session.itemEnrichment?.refresh(client: client)
            }
            .onChange(of: store.feedRevision) { previous, _ in
                guard previous > 0, isCurrentViewer else { return }
                session.itemEnrichment?.refresh(client: client)
            }
            .onChange(of: session.itemEnrichment?.authExpired) { _, expired in
                if expired == true { session.handleUnauthorized(for: client) }
            }
            .sheet(item: $partyDestination) { destination in
                NavigationStack {
                    PartyLobbyView(partyId: destination.id, client: client)
                        .marinerDestinations(client: client)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            let entries = resolvedContinueWatching(server: [])
            if entries.isEmpty {
                HomeLoadingView()
            } else {
                VStack(spacing: layout.density.sectionSpacing) {
                    HomeContinueWatchingRail(entries: entries, client: client)
                    ProgressView(strings.home.loadingAccessibility)
                        .tint(MarinerPalette.accent)
                }
                .padding(.top, layout.density.screenMargin)
            }
        case let .failed(message):
            failedContent(message)
        case let .loaded(feed):
            VStack(alignment: .leading, spacing: layout.density.sectionSpacing) {
                if let refreshError = store.refreshError {
                    MarinerInlineErrorView(message: refreshError) {
                        Task { await store.refresh(client: client) }
                    }
                    .padding(.horizontal, layout.density.screenMargin)
                }
                HomeFeedView(
                    feed: feed,
                    continueWatching: resolvedContinueWatching(server: feed.videoFeed.continueWatching),
                    client: client,
                    displayName: displayName,
                    discovery: partyDiscovery,
                    partyStore: partyStore,
                    partyDestination: $partyDestination
                )
            }
        }
    }

    @ViewBuilder
    private func failedContent(_ message: String) -> some View {
        let entries = resolvedContinueWatching(server: [])
        VStack(spacing: MarinerSpacing.sm) {
            MarinerMessageView(
                title: strings.home.couldNotLoad,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: {
                    Task { await store.refresh(client: client) }
                }
            )
            if showsDownloadsRoute {
                NavigationLink(value: AppRoute.downloads) {
                    Label(strings.downloads.title, systemImage: "arrow.down.circle")
                        .frame(minHeight: 44)
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityLabel(strings.downloads.title)
                .accessibilityIdentifier("home.downloads.route")
                .padding(.bottom, 32)
            }
            if !entries.isEmpty {
                HomeContinueWatchingRail(entries: entries, client: client)
                    .padding(.top, MarinerSpacing.sm)
            }
        }
        .padding(.top, 48)
    }

    private func resolvedContinueWatching(
        server items: [MediaItem]
    ) -> [HomeContinueWatchingEntry] {
        guard isCurrentViewer else { return [] }
        var libraryItems = session.itemEnrichment?.items ?? [:]
        if let enrichment = session.itemEnrichment,
           case let .loaded(feed) = store.state {
            let video = feed.videoFeed
            for local in localContinueWatching.resolution.inProgress
                where libraryItems[local.itemID] == nil
                    && !enrichment.isMetadataUnavailable(for: local.itemID) {
                if let item = video.mediaItem(id: local.itemID) {
                    libraryItems[local.itemID] = LocalItemMetadata(item: item)
                }
            }
        }
        let events = items.map { HomeServerContinueWatchingEvent(item: $0) }
        return HomeContinueWatching.resolve(
            server: events,
            local: localContinueWatching.resolution,
            libraryItems: libraryItems
        )
    }
}

private struct HomeLoadingView: View {
    @MarinerStrings private var strings
    @Environment(\.marinerLayout) private var layout
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.cinemaViewportHeight) private var viewportHeight

    private var spotlightHeight: CGFloat {
        if layout.hero == .cinema && layout.chrome.showsBackdropArtwork {
            return HomeCinemaStageMetrics.artHeight(
                viewportHeight: viewportHeight,
                isCompactHeight: verticalSizeClass == .compact,
                usesRegularWidth: sizeClass == .regular
            )
        }
        return layout.hero.spotlightHeight ?? 168
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if layout.hero.showsSpotlight {
                LinearGradient(colors: [MarinerPalette.surfaceContainerHigh, MarinerPalette.background],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: spotlightHeight)
                    .overlay {
                        ProgressView()
                            .tint(MarinerPalette.accent)
                            .accessibilityHidden(true)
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.home.loadingAccessibility)
    }
}

private struct HomeFeedView: View {
    @MarinerStrings private var strings
    @Environment(HomeStore.self) private var home: HomeStore?
    let feed: HomeResponse
    let continueWatching: [HomeContinueWatchingEntry]
    let client: MarinerClient
    let displayName: String
    let discovery: PartyDiscoveryStore
    let partyStore: PartiesStore
    @Binding var partyDestination: HomePartyDestination?
    @Environment(\.viewerNavigation) private var navigation
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.marinerLayout) private var layout
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.locale) private var locale

    private var railWidth: CGFloat {
        sizeClass == .regular && !layout.cards.usesLandscapeAspect ? 156 : layout.cards.railCardWidth
    }

    var body: some View {
        let feed = feed.videoFeed
        let selection = feed.spotlight(at: Date())
        let lead = layout.hero.showsSpotlight && feed.hasLibraries && feed.hasItems
            ? spotlight(selection, continueWatching: continueWatching)
            : nil
        let together = HomeTogether.spotlight(
            selection: selection,
            parties: discovery.summaries,
            partiesAvailable: discovery.isAvailable,
            showsSpotlight: layout.hero.showsSpotlight,
            fullNavigation: navigation == .full
        )
        let showsTogether = together != .hidden
        let emptyState = continueWatching.isEmpty ? feed.viewerEmptyState : nil
        let cinematic = lead != nil && layout.hero == .cinema && layout.chrome.showsBackdropArtwork
        VStack(alignment: .leading, spacing: layout.density.sectionSpacing) {
            if !cinematic {
                masthead(overArt: false)
            }

            if let lead {
                SpotlightCardView(
                    label: lead.label, title: lead.title, subtitle: lead.subtitle,
                    overview: lead.overview, artPath: lead.artPath,
                    progress: lead.progress, client: client,
                    destination: lead.route, playableID: lead.playableID,
                    playRoute: lead.playRoute,
                    playAction: lead.playAction, duration: lead.duration
                )
                .overlay(alignment: .top) {
                    if cinematic { masthead(overArt: true) }
                }
            }

            if showsTogether {
                togetherSpotlight(together)
                    .padding(.horizontal, layout.density.screenMargin)
            }

            if let emptyState {
                MarinerMessageView(
                    title: emptyState.title(in: strings),
                    message: emptyState.message(in: strings)
                )
            } else {
                rows(feed, continueWatching: continueWatching, selection)
            }
        }
    }

    @ViewBuilder
    private func togetherSpotlight(_ presentation: HomeTogetherSpotlight) -> some View {
        switch presentation {
        case .hidden:
            EmptyView()
        case let .room(room):
            TogetherRoomSpotlightView(room: room, client: client)
        case let .invite(itemId, title, posterUrl):
            TogetherInviteSpotlightView(
                title: title,
                posterUrl: posterUrl,
                client: client,
                isCreating: partyStore.isActing,
                errorMessage: partyStore.actionError,
                onCreate: { startParty(itemId: itemId) }
            )
        }
    }

    private func startParty(itemId: String) {
        Task {
            guard let detail = await partyStore.create(itemId: itemId, client: client) else { return }
            discovery.apply(detail, client: client)
            partyDestination = HomePartyDestination(id: detail.id)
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
            HStack(spacing: MarinerSpacing.xs) {
                PartyIndicatorView(client: client, showsSurface: true)
                ShellMenuView(showsSurface: true)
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

    private func spotlight(
        _ selection: HomeSpotlight,
        continueWatching: [HomeContinueWatchingEntry]
    ) -> SpotlightData? {
        switch selection {
        case let .resume(item):
            let entry = continueWatching.first { $0.id == item.id }
                ?? HomeContinueWatchingEntry(serverItem: item)
            return SpotlightData(
                label: strings.home.continueWatching,
                title: item.displayTitle,
                subtitle: HomeContinueWatchingCopy.subtitle(
                    for: entry, strings: strings, locale: locale, showsRating: showsRating
                ),
                overview: item.overview,
                artPath: item.backdropUrl ?? item.posterUrl,
                progress: entry.progressFraction,
                route: AppRoute(item: item),
                playRoute: entry.homePlayRoute,
                playAction: entry.homePlayAction(serverAllowsResume: home?.serverAllowsResume(for: client) == true),
                duration: entry.durationSeconds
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
                    show.listingEpisodeCount.map(strings.episodesCount),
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

    private func promotedNextID(_ selection: HomeSpotlight) -> String? {
        guard layout.hero.showsSpotlight, case let .next(item) = selection else { return nil }
        return item.id
    }

    private func promotedFeaturedID(_ selection: HomeSpotlight) -> String? {
        guard layout.hero.showsSpotlight, case let .featured(entry) = selection else { return nil }
        return entry.id
    }

    @ViewBuilder
    private func rows(
        _ feed: HomeResponse,
        continueWatching: [HomeContinueWatchingEntry],
        _ selection: HomeSpotlight
    ) -> some View {
        if !continueWatching.isEmpty {
            HomeContinueWatchingRail(entries: continueWatching, client: client)
        }

        let nextID = promotedNextID(selection)
        let upNext = feed.upNext.filter { $0.id != nextID }
        if !upNext.isEmpty {
            MediaRowView(title: strings.home.upNext, items: upNext) { item in
                HomeWideCard(item: item, client: client)
            }
        }

        let featuredID = promotedFeaturedID(selection)
        let featured = feed.featured.filter { $0.id != featuredID }
        if !featured.isEmpty {
            MediaRowView(
                title: HomeRailCopy.featuredTitle(
                    hasPromotedFeatured: featuredID != nil,
                    strings: strings
                ),
                items: featured
            ) { entry in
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
    var playableID: String? = nil
    var playRoute: AppRoute? = nil
    var playAction: HomePlayAction = .play
    var duration: Double? = nil
}

private struct HomePartyDestination: Identifiable {
    let id: String
}

/// Compact secondary watch-together card below the cinematic primary Home
/// spotlight. A restrained semantic surface card with a separate thumbnail
/// keeps all text off artwork in both light and dark themes, and stacks for
/// accessibility text sizes.
private struct TogetherSpotlightCard<Content: View>: View {
    @MarinerStrings private var strings
    let posterUrl: String?
    let client: MarinerClient
    @ViewBuilder let content: () -> Content
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    private var stack: AnyLayout {
        if typeSize.isAccessibilitySize {
            return AnyLayout(VStackLayout(alignment: .leading, spacing: layout.density.rowSpacing))
        }
        return AnyLayout(HStackLayout(alignment: .top, spacing: layout.density.rowSpacing))
    }

    var body: some View {
        stack {
            if let poster = posterUrl?.trimmedNonEmpty {
                RemoteImage(path: poster, client: client)
                    .frame(
                        width: typeSize.isAccessibilitySize ? 88 : 64,
                        height: typeSize.isAccessibilitySize ? 132 : 96
                    )
                    .modifier(ArtworkFrame())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "person.2.fill")
                        .font(.caption)
                        .accessibilityHidden(true)
                    Text(strings.home.watchTogether.uppercased())
                        .font(.caption.weight(.bold))
                        .tracking(1.0)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(MarinerPalette.accent)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
                    MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.55 : 0.35),
                    lineWidth: layout.focus.borderWidth
                )
        )
    }
}

private struct TogetherRoomSpotlightView: View {
    @MarinerStrings private var strings
    let room: PartySummary
    let client: MarinerClient
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TogetherSpotlightCard(posterUrl: room.posterUrl, client: client) {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(room.isLive ? MarinerPalette.accent : MarinerPalette.textMuted)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(room.isLive ? strings.party.live : strings.party.lobby)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)

                Text(room.itemTitle)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.homeRoomHost(room.createdByName, room.seatCount))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                NavigationLink(value: AppRoute.party(id: room.id)) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(strings.home.openRoom)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "arrow.up.right")
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityLabel("\(strings.home.openRoom), \(room.itemTitle)")
            }
        }
    }
}

private struct TogetherInviteSpotlightView: View {
    @MarinerStrings private var strings
    let title: String
    let posterUrl: String?
    let client: MarinerClient
    let isCreating: Bool
    let errorMessage: String?
    let onCreate: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TogetherSpotlightCard(posterUrl: posterUrl, client: client) {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                Text(strings.home.roomInvitation)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(title)
                    .font(MarinerTypography.subheadline)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onCreate) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if isCreating {
                            ProgressView()
                                .controlSize(.small)
                                .tint(MarinerPalette.textFoam)
                        } else {
                            Image(systemName: "person.2.fill")
                        }
                        Text(strings.party.start)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(isCreating)
                .accessibilityLabel(strings.party.start)
                if let errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(errorMessage)
                }
            }
        }
    }
}
