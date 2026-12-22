import MarinerKit
import SwiftUI

/// Season detail: header, genres, paginated episodes and aggregated credits.
struct SeasonDetailView: View {
    @MarinerStrings private var strings
    let seasonId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = SeasonDetailStore()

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
        .task(id: seasonId) {
            await store.load(seasonId: seasonId, client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
            }
        }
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
        case let .loaded(detail):
            SeasonDetailContent(
                detail: detail,
                episodes: store.episodes,
                firstPlayableEpisode: store.firstPlayableEpisode,
                episodeCount: store.episodeCount,
                hasMore: store.hasMore,
                isLoading: store.isLoading,
                isLoadingMore: store.isLoadingMore,
                episodesError: store.episodesError,
                loadMoreError: store.loadMoreError,
                refreshError: store.errorMessage,
                client: client,
                onRetryRefresh: {
                    Task { await store.load(seasonId: seasonId, client: client, force: true) }
                },
                onRetryEpisodes: {
                    Task { await store.retryEpisodes(client: client) }
                },
                onLoadMore: {
                    Task { await store.loadMore(client: client) }
                }
            )
        }
    }
}

private struct SeasonDetailContent: View {
    @MarinerStrings private var strings
    let detail: SeasonDetail
    let episodes: [MediaItem]
    let firstPlayableEpisode: MediaItem?
    let episodeCount: Int?
    let hasMore: Bool
    let isLoading: Bool
    let isLoadingMore: Bool
    let episodesError: String?
    let loadMoreError: String?
    let refreshError: String?
    let client: MarinerClient
    let onRetryRefresh: () -> Void
    let onRetryEpisodes: () -> Void
    let onLoadMore: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale

    private var badge: String? {
        detail.season.needsReview ? strings.detail.needsReviewBadge : nil
    }

    private var metadata: [String] {
        detail.season.detailMetadata(episodeCount: episodeCount, locale: locale)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if let refreshError {
                MarinerInlineErrorView(message: refreshError, retry: onRetryRefresh)
                    .padding(.horizontal, layout.density.screenMargin)
            }

            if let episode = firstPlayableEpisode {
                DetailHeroView(
                    title: detail.season.displayTitle,
                    eyebrow: detail.show.displayTitle,
                    badge: badge,
                    metadata: metadata,
                    overview: detail.season.overview,
                    backdropPath: detail.season.backdropUrl,
                    posterPath: detail.season.posterUrl,
                    client: client
                ) {
                    NavigationLink(value: AppRoute.player(episode.id)) {
                        MediaActionLabel(title: strings.common.play, symbol: "play.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.playNamed(episode.displayTitle))
                    .frame(maxWidth: 460)
                }
            } else {
                DetailHeroView(
                    title: detail.season.displayTitle,
                    eyebrow: detail.show.displayTitle,
                    badge: badge,
                    metadata: metadata,
                    overview: detail.season.overview,
                    backdropPath: detail.season.backdropUrl,
                    posterPath: detail.season.posterUrl,
                    client: client
                )
            }

            GenreChipRow(genres: detail.genres)

            DetailSectionView(title: strings.detail.episodes) {
                if episodes.isEmpty {
                    if isLoading {
                        LoadingStateView(label: strings.common.loading)
                    } else if let episodesError {
                        MarinerInlineErrorView(message: episodesError, retry: onRetryEpisodes)
                    } else {
                        DetailCardView {
                            Text(strings.detail.noEpisodes)
                                .font(.subheadline)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach(episodes) { episode in
                            SeasonEpisodeRow(episode: episode, client: client)
                        }

                        if let episodesError {
                            MarinerInlineErrorView(message: episodesError, retry: onRetryEpisodes)
                        } else if let loadMoreError {
                            MarinerInlineErrorView(message: loadMoreError, retry: onLoadMore)
                        } else if hasMore {
                            LoadMoreButton(isLoading: isLoadingMore, action: onLoadMore)
                                .frame(maxWidth: .infinity)
                                .padding(.top, MarinerSpacing.xs)
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                }
            }

            TrailersSectionView(trailers: detail.trailers)

            CastCrewSectionView(cast: detail.cast, crew: detail.crew, client: client)

            RelatedTitlesSectionView(source: .season(detail), client: client)
        }
    }
}

/// Season episode entry: the row opens episode detail, and a separate
/// accessible control starts playback only when the source is present.
private struct SeasonEpisodeRow: View {
    @MarinerStrings private var strings
    let episode: MediaItem
    let client: MarinerClient
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    detailLink
                    playLink
                }
            } else {
                HStack(alignment: .center, spacing: MarinerSpacing.sm) {
                    detailLink
                    playLink
                }
            }
        }
    }

    private var detailLink: some View {
        NavigationLink(value: AppRoute.item(episode.id)) {
            EpisodeRowView(item: episode, client: client)
                .padding(.vertical, MarinerSpacing.sm)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.openDetails(episode.displayTitle))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var playLink: some View {
        if episode.missingSince == nil {
            NavigationLink(value: AppRoute.player(episode.id)) {
                Image(systemName: "play.fill")
                    .font(MarinerTypography.iconHeadline)
                    .foregroundStyle(MarinerPalette.onPrimary)
                    .frame(width: 48, height: 48)
                    .background(MarinerPalette.accent, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.playNamed(episode.displayTitle))
        }
    }
}
