import MarinerKit
import SwiftUI

/// Season detail: header, genres, paginated episodes and aggregated credits.
struct SeasonDetailView: View {
    let seasonId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(ThemeStore.self) private var theme
    @State private var store = SeasonDetailStore()

    var body: some View {
        ScrollView {
            content
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome()
        .task(id: seasonId) {
            await store.load(seasonId: seasonId, client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized()
            }
        }
    }

    private var showsRating: Bool {
        theme.shouldShowRatingText(
            profileKind: session.currentSession?.user.profile.kind ?? "standard"
        )
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            LoadingStateView(label: strings.detail.loadingSeason)
        case let .failed(message):
            MarinerMessageView(
                title: strings.detail.couldNotLoadSeason,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: {
                    Task { await store.load(seasonId: seasonId, client: client, force: true) }
                }
            )
            .padding(.top, 32)
        case let .loaded(detail):
            SeasonDetailContent(
                detail: detail,
                showsRating: showsRating,
                episodes: store.episodes,
                hasMore: store.hasMore,
                isLoadingMore: store.isLoadingMore,
                loadMoreError: store.loadMoreError,
                client: client,
                onLoadMore: {
                    Task { await store.loadMore(client: client) }
                }
            )
        }
    }
}

private struct SeasonDetailContent: View {
    let detail: SeasonDetail
    let showsRating: Bool
    let episodes: [MediaItem]
    let hasMore: Bool
    let isLoadingMore: Bool
    let loadMoreError: String?
    let client: MarinerClient
    let onLoadMore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            DetailHeroView(
                title: detail.season.displayTitle,
                eyebrow: detail.show.displayTitle,
                metadata: detail.season.detailMetadata,
                overview: detail.season.overview,
                backdropPath: detail.season.backdropUrl,
                posterPath: detail.season.posterUrl,
                client: client
            )

            GenreChipRow(genres: detail.genres)

            DetailSectionView(title: strings.detail.episodes) {
                if episodes.isEmpty {
                    DetailCardView {
                        Text(strings.detail.noEpisodes)
                            .font(.subheadline)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach(episodes) { episode in
                            NavigationLink(value: AppRoute.player(episode.id)) {
                                DetailCardView {
                                    EpisodeRowView(
                                        item: episode,
                                        client: client,
                                        showsRating: showsRating
                                    )
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(strings.playNamed(episode.displayTitle))
                        }

                        if let loadMoreError {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(loadMoreError)
                                    .font(.footnote)
                                    .foregroundStyle(MarinerPalette.error)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button(strings.common.tryAgain, action: onLoadMore)
                                    .buttonStyle(SecondaryButtonStyle())
                            }
                            .padding(MarinerSpacing.md)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                    .fill(MarinerPalette.error.opacity(0.1))
                            )
                        }

                        if hasMore {
                            LoadMoreButton(isLoading: isLoadingMore, action: onLoadMore)
                                .frame(maxWidth: .infinity)
                                .padding(.top, MarinerSpacing.xs)
                        }
                    }
                }
            }

            TrailersSectionView(trailers: detail.trailers)

            CastCrewSectionView(cast: detail.cast, crew: detail.crew, client: client)
        }
    }
}
