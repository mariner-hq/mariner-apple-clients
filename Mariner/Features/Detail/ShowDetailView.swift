import MarinerKit
import SwiftUI

/// Show detail: header, genres, seasons list and aggregated credits.
struct ShowDetailView: View {
    @MarinerStrings private var strings
    let showId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerShowsRatingText) private var showsRating
    @State private var store = ShowDetailStore()
    @State private var relatedStore = RelatedTitlesStore()
    @State private var showCollectionsSheet = false

    private var isStandaloneState: Bool {
        store.state.value == nil
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: isStandaloneState) {
            content
                .marinerContentWidth()
                .padding(.bottom, 32)
        }
        .cinemaScrollSurface()
        .marinerScreenBackground()
        .marinerDetailChrome()
        .task(id: showId) {
            await store.load(showId: showId, client: client)
        }
        .task(id: store.state.value?.show.id) {
            guard let show = store.state.value?.show else { return }
            await relatedStore.load(show: show, client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
            }
        }
        .onChange(of: relatedStore.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .sheet(isPresented: $showCollectionsSheet) {
            AddToCollectionView(target: .show(showId), client: client)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            LoadingStateView(label: strings.detail.loadingShow)
        case let .failed(message):
            MarinerMessageView(
                title: strings.detail.couldNotLoadShow,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: {
                    Task { await store.load(showId: showId, client: client, force: true) }
                }
            )
        case let .loaded(detail):
            ShowDetailContent(
                detail: detail,
                refreshError: store.errorMessage,
                relatedStore: relatedStore,
                client: client,
                showsRating: showsRating,
                onRetryRefresh: {
                    Task { await store.load(showId: showId, client: client, force: true) }
                },
                onRetryRelated: {
                    Task {
                        guard let show = store.state.value?.show else { return }
                        await relatedStore.load(show: show, client: client, force: true)
                    }
                },
                onAddToCollection: { showCollectionsSheet = true }
            )
        }
    }
}

private struct ShowDetailContent: View {
    @MarinerStrings private var strings
    let detail: ShowDetail
    let refreshError: String?
    let relatedStore: RelatedTitlesStore
    let client: MarinerClient
    let showsRating: Bool
    let onRetryRefresh: () -> Void
    let onRetryRelated: () -> Void
    let onAddToCollection: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if let refreshError {
                MarinerInlineErrorView(message: refreshError, retry: onRetryRefresh)
                    .padding(.horizontal, layout.density.screenMargin)
            }

            DetailHeroView(
                title: detail.show.displayTitle,
                eyebrow: strings.detail.tvShow,
                metadata: detail.show.detailMetadata(showingRating: showsRating, locale: locale),
                overview: detail.show.overview,
                backdropPath: detail.show.backdropUrl,
                posterPath: detail.show.posterUrl,
                client: client
            ) {
                Button(action: onAddToCollection) {
                    MediaActionLabel(title: strings.collections.addToCollection, symbol: "rectangle.stack.badge.plus")
                        .frame(maxWidth: 460)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(strings.collections.addToCollection)
            }

            GenreChipRow(genres: detail.genres)

            if !detail.seasons.isEmpty {
                DetailSectionView(title: strings.detail.seasons) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 310), spacing: layout.density.rowSpacing)],
                              spacing: layout.density.rowSpacing) {
                        ForEach(detail.seasons) { season in
                            ArtworkLink(value: AppRoute(season: season)) {
                                SeasonRowView(season: season, client: client)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                DetailSectionView(title: strings.detail.seasons) {
                    DetailCardView {
                        Text(strings.detail.noSeasons)
                            .font(.subheadline)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                }
            }

            TrailersSectionView(trailers: detail.trailers)

            if !detail.companies.isEmpty {
                DetailSectionView(title: strings.detail.production) {
                    DetailCardView {
                        Text(detail.companies.map(\.name).joined(separator: ", "))
                            .font(.subheadline)
                            .foregroundStyle(MarinerPalette.textFoam)
                    }
                }
            }

            CastCrewSectionView(cast: detail.cast, crew: detail.crew, client: client)

            RelatedTitlesSectionView(
                store: relatedStore,
                client: client,
                onRetry: onRetryRelated
            )
        }
    }
}
