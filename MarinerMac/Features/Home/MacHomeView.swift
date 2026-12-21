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
    let onOpen: (MacMediaTarget) -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.locale) private var locale

    init(
        store: HomeStore,
        session: SessionStore.Session,
        onOpen: @escaping (MacMediaTarget) -> Void
    ) {
        self.store = store
        self.session = session
        self.onOpen = onOpen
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
        }
        .background(MarinerPalette.background.ignoresSafeArea())
    }

    @ViewBuilder
    private func content(metrics: MacHomeLayoutMetrics) -> some View {
        VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
            MacHomeMasthead(displayName: session.user.effectiveDisplayName)
            switch store.state {
            case .idle, .loading:
                MacHomeSkeletonView(metrics: metrics)
            case let .failed(message):
                MacHomeMessageStateView(
                    title: strings.home.couldNotLoad,
                    message: message,
                    client: session.client,
                    actionTitle: strings.common.tryAgain,
                    action: retry
                )
            case let .loaded(feed):
                loadedContent(
                    feed: feed,
                    refreshError: store.refreshError,
                    metrics: metrics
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
        let snapshot = MacHomeFeedSnapshot(
            feed: feed,
            date: Date(),
            strings: strings,
            locale: locale,
            showsRating: effectiveShowsRating,
            showsSpotlight: layout.hero.showsSpotlight
        )
        return MacHomeLoadedContent(
            snapshot: snapshot,
            refreshError: refreshError,
            client: session.client,
            metrics: metrics,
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
    let refreshError: String?
    let client: MarinerClient
    let metrics: MacHomeLayoutMetrics
    let onOpen: (MacMediaTarget) -> Void
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
            if let refreshError = refreshError?.trimmedNonEmpty {
                MacHomeRefreshErrorView(message: refreshError, retry: retry)
            }
            if let spotlight = snapshot.spotlight {
                MacHomeSpotlightView(
                    presentation: spotlight,
                    client: client,
                    metrics: metrics,
                    onOpen: onOpen
                )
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

    @ViewBuilder
    private var rowViews: some View {
        if !snapshot.continueWatching.isEmpty {
            MacHomeRow(
                title: strings.home.continueWatching,
                items: snapshot.continueWatching,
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
