import MarinerKit
import SwiftUI

/// Native macOS Home: welcome masthead, contained Hearth spotlight and the
/// video-only rails from `HomeStore`. The shell owns the initial load,
/// session-expiry routing and explicit refresh; this view only renders state
/// and retries failed loads through the shared store.
struct MacHomeView: View {
    @MarinerStrings private var strings
    let store: HomeStore
    let session: SessionStore.Session
    let isVisible: Bool
    let fullNavigation: Bool
    let onOpen: (MacMediaTarget) -> Void
    let navigationSet: MarinerNavSet?
    let onOpenDownloads: (() -> Void)?
    @Environment(PartyDiscoveryStore.self) private var partyDiscovery: PartyDiscoveryStore?
    @Environment(SessionStore.self) private var sessionStore: SessionStore?
    @Environment(DownloadsStore.self) private var downloads: DownloadsStore?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.macSheetPresented) private var sheetPresented
    @Environment(\.macPlayerPresented) private var playerPresented
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.locale) private var locale
    @State private var localContinueWatching = HomeLocalContinueWatchingStore()

    init(
        store: HomeStore,
        session: SessionStore.Session,
        isVisible: Bool = true,
        fullNavigation: Bool = false,
        onOpen: @escaping (MacMediaTarget) -> Void,
        navigationSet: MarinerNavSet? = nil,
        onOpenDownloads: (() -> Void)? = nil
    ) {
        self.store = store
        self.session = session
        self.isVisible = isVisible
        self.fullNavigation = fullNavigation
        self.onOpen = onOpen
        self.navigationSet = navigationSet
        self.onOpenDownloads = onOpenDownloads
    }

    private var resolvedNavigationSet: MarinerNavSet {
        navigationSet ?? (fullNavigation ? .full : .simple)
    }

    private var isCurrentViewer: Bool {
        sessionStore?.isCurrent(session.client) == true && !store.authExpired
            && downloads.map { !$0.isInvalidated && !$0.authExpired } == true
    }

    private var localContinueWatchingTrigger: MacHomeLocalContinueWatchingTrigger {
        let snapshot = downloads?.localCopiesSnapshot ?? .empty
        let currentViewer = isCurrentViewer
        return MacHomeLocalContinueWatchingTrigger(
            namespace: session.client.cacheNamespace,
            snapshotGeneration: snapshot.generation,
            resumeRevision: downloads?.localResumeRevision ?? 0,
            currentViewer: currentViewer,
            requested: isVisible && scenePhase == .active && currentViewer && !sheetPresented
        )
    }

    private var demandAllowed: Bool {
        LocalItemDemandPolicy.allows(
            isCurrentViewer: isCurrentViewer,
            isSurfaceVisible: isVisible,
            isSceneActive: scenePhase == .active,
            isPlayerObstructed: playerPresented,
            isSheetObstructed: sheetPresented
        )
    }

    private var pollsPartyDiscovery: Bool {
        // The outgoing Home can see a theme or sheet reset before it disappears.
        guard let partyDiscovery, sessionStore?.isCurrent(session.client) == true else {
            return false
        }
        return PartyDiscoveryPolicy.homePolling(
            isVisible: isVisible,
            selectedTab: 0,
            sceneActive: scenePhase == .active,
            fullNavigation: fullNavigation,
            showsSpotlight: layout.hero.showsSpotlight,
            authExpired: partyDiscovery.authExpired,
            sheetPresented: sheetPresented
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = MacHomeLayoutMetrics(
                viewport: proxy.size,
                layout: layout,
                typeSize: typeSize
            )
            ScrollView {
                content(metrics: metrics)
                    .frame(maxWidth: metrics.contentWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, metrics.horizontalPadding)
                    .padding(.top, metrics.topPadding)
                    .padding(.bottom, metrics.bottomPadding)
            }
            .scrollIndicators(.automatic)
            .background(MarinerPalette.background)
            .coordinateSpace(name: MacHomeViewport.coordinateSpaceName)
            .environment(\.macHomeViewportHeight, proxy.size.height)
            .environment(store)
            .environment(\.localItemDemandAllowed, demandAllowed)
        }
        .background(MarinerPalette.background.ignoresSafeArea())
        .task(id: pollsPartyDiscovery) {
            guard pollsPartyDiscovery, let partyDiscovery else { return }
            await partyDiscovery.monitor(client: session.client)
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
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, isCurrentViewer else { return }
            sessionStore?.itemEnrichment?.refresh(client: session.client)
        }
        .onChange(of: store.feedRevision) { _, _ in
            guard isCurrentViewer else { return }
            sessionStore?.itemEnrichment?.refresh(client: session.client)
        }
    }

    @ViewBuilder
    private func content(metrics: MacHomeLayoutMetrics) -> some View {
        VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
            MacHomeMasthead(displayName: session.user.effectiveDisplayName)
            switch store.state {
            case .idle, .loading:
                let cards = localCards
                if cards.isEmpty {
                    MacHomeSkeletonView(metrics: metrics)
                } else {
                    MacHomeContinueWatchingRow(
                        cards: cards, client: session.client, metrics: metrics, onOpen: onOpen
                    )
                    ProgressView(strings.home.loadingAccessibility)
                        .tint(MarinerPalette.accent)
                        .frame(maxWidth: .infinity)
                }
            case let .failed(message):
                failedContent(message, metrics: metrics)
            case let .loaded(feed):
                loadedContent(
                    feed: feed,
                    refreshError: store.refreshError,
                    metrics: metrics
                )
            }
        }
    }

    private var localLibraryItems: [String: LocalItemMetadata] {
        var result: [String: LocalItemMetadata] = [:]
        for local in localContinueWatching.resolution.inProgress {
            let fallback = store.localItemMetadata(for: local.itemID)
            if let enrichment = sessionStore?.itemEnrichment {
                if let metadata = enrichment.metadata(for: local.itemID, fallback: fallback) {
                    result[local.itemID] = metadata
                }
            } else if let fallback {
                result[local.itemID] = fallback
            }
        }
        return result
    }

    private var localCards: [MacHomeWideCardData] {
        guard isCurrentViewer else { return [] }
        let effectiveShowsRating = showsRating && session.user.profile.kind != "kid"
        return HomeContinueWatching.resolve(
            server: [],
            local: localContinueWatching.resolution,
            libraryItems: localLibraryItems
        ).map {
            MacHomeFormatting.continueWatchingCard(
                entry: $0,
                strings: strings,
                locale: locale,
                showsRating: effectiveShowsRating
            )
        }
    }

    @ViewBuilder
    private func failedContent(_ message: String, metrics: MacHomeLayoutMetrics) -> some View {
        let cards = localCards
        VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
            MacHomeErrorStateView(
                title: strings.home.couldNotLoad,
                message: message,
                client: session.client,
                navigationSet: resolvedNavigationSet,
                homeAuthExpired: store.authExpired,
                isVisible: isVisible,
                retry: retry,
                onOpenDownloads: onOpenDownloads
            )
            if !cards.isEmpty {
                MacHomeContinueWatchingRow(
                    cards: cards,
                    client: session.client,
                    metrics: metrics,
                    onOpen: onOpen
                )
            }
        }
    }

    private func loadedContent(
        feed: HomeResponse,
        refreshError: String?,
        metrics: MacHomeLayoutMetrics
    ) -> some View {
        let effectiveShowsRating = showsRating && session.user.profile.kind != "kid"
        let now = Date()
        let snapshot = MacHomeFeedSnapshot(
            feed: feed,
            date: now,
            strings: strings,
            locale: locale,
            showsRating: effectiveShowsRating,
            showsSpotlight: layout.hero.showsSpotlight,
            localContinueWatching: isCurrentViewer ? localContinueWatching.resolution : .empty,
            localLibraryItems: isCurrentViewer ? localLibraryItems : [:]
        )
        return MacHomeLoadedContent(
            snapshot: snapshot,
            togetherSelection: snapshot.selection,
            refreshError: refreshError,
            client: session.client,
            metrics: metrics,
            fullNavigation: fullNavigation,
            onOpen: onOpen,
            retry: retry
        )
    }

    private func retry() {
        Task { await store.refresh(client: session.client) }
    }
}

struct MacHomeLoadedContent: View {
    @MarinerStrings private var strings
    let snapshot: MacHomeFeedSnapshot
    let togetherSelection: HomeSpotlight
    let refreshError: String?
    let client: MarinerClient
    let metrics: MacHomeLayoutMetrics
    let fullNavigation: Bool
    let onOpen: (MacMediaTarget) -> Void
    let retry: () -> Void
    @Environment(PartyDiscoveryStore.self) private var partyDiscovery: PartyDiscoveryStore?
    @Environment(\.macOpenParty) private var openParty: MacPartyOpenAction?
    @Environment(\.marinerLayout) private var layout

    private var togetherPresentation: HomeTogetherSpotlight {
        MacPartyHomeTogetherView.presentation(
            selection: togetherSelection,
            fullNavigation: fullNavigation,
            showsSpotlight: layout.hero.showsSpotlight,
            discovery: partyDiscovery,
            openParty: openParty
        )
    }

    var body: some View {
        let together = togetherPresentation
        let showsTogether = together != .hidden
        return VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
            if let refreshError = refreshError?.trimmedNonEmpty {
                MacHomeRefreshErrorView(message: refreshError, retry: retry)
            }
            if snapshot.spotlight != nil || showsTogether {
                topComposition(showsTogether: showsTogether)
            }
            if let emptyState = snapshot.emptyState {
                MacHomeMessageStateView(
                    title: emptyState.title(in: strings),
                    message: emptyState.message(in: strings),
                    client: client
                )
            } else {
                VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
                    rowViews
                }
            }
        }
    }

    private func spotlightView(_ presentation: MacHomeSpotlightPresentation) -> some View {
        MacHomeSpotlightView(
            presentation: presentation,
            client: client,
            metrics: metrics,
            onOpen: onOpen
        )
    }

    private var togetherView: some View {
        MacPartyHomeTogetherView(
            selection: togetherSelection,
            client: client,
            fullNavigation: fullNavigation
        )
    }

    @ViewBuilder
    private func topComposition(showsTogether: Bool) -> some View {
        if let spotlight = snapshot.spotlight {
            if showsTogether {
                if metrics.stacksTogether {
                    VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
                        spotlightView(spotlight)
                        togetherView
                    }
                } else {
                    HStack(alignment: .top, spacing: metrics.cardSpacing) {
                        spotlightView(spotlight)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        togetherView
                            .frame(width: metrics.togetherColumnWidth)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                spotlightView(spotlight)
            }
        } else if showsTogether {
            togetherView
                .frame(
                    maxWidth: metrics.stacksTogether ? .infinity : metrics.togetherColumnWidth,
                    alignment: .leading
                )
        }
    }

    @ViewBuilder
    private var rowViews: some View {
        MacHomeContinueWatchingRow(
            cards: snapshot.continueWatching,
            client: client,
            metrics: metrics,
            onOpen: onOpen
        )
        if !snapshot.upNext.isEmpty {
            MacHomeRow(
                title: strings.home.upNext,
                items: snapshot.upNext,
                metrics: metrics
            ) { data in
                MacHomeWideCard(
                    data: data,
                    client: client,
                    metrics: metrics,
                    onOpen: onOpen
                )
            }
        }
        if !snapshot.featured.isEmpty {
            MacHomeRow(
                title: strings.home.featured,
                items: snapshot.featured,
                metrics: metrics
            ) { data in
                MacHomePosterCard(
                    data: data,
                    client: client,
                    metrics: metrics,
                    onOpen: onOpen
                )
            }
        }
        if !snapshot.favorites.isEmpty {
            MacHomeRow(
                title: strings.home.myFavorites,
                items: snapshot.favorites,
                metrics: metrics
            ) { data in
                MacHomePosterCard(
                    data: data,
                    client: client,
                    metrics: metrics,
                    onOpen: onOpen
                )
            }
        }
        ForEach(snapshot.recentlyAdded) { row in
            MacHomeRow(
                title: row.title,
                items: row.items,
                metrics: metrics
            ) { data in
                MacHomePosterCard(
                    data: data,
                    client: client,
                    metrics: metrics,
                    onOpen: onOpen
                )
            }
        }
    }
}

private struct MacHomeLocalContinueWatchingTrigger: Equatable {
    let namespace: UUID
    let snapshotGeneration: UInt64
    let resumeRevision: UInt64
    let currentViewer: Bool
    let requested: Bool
}
