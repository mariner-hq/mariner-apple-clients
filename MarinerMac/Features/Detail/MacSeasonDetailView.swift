import MarinerKit
import SwiftUI

/// macOS season detail backed by `SeasonDetailStore`: localized metadata,
/// hero Play for the first present episode, paginated episode rows with
/// missing-source eligibility and credits.
struct MacSeasonDetailView: View {
    @MarinerStrings private var strings
    let seasonId: String
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.locale) private var locale
    @Environment(\.macPlay) private var macPlay
    @State private var store = SeasonDetailStore()

    private var navigationTitle: String {
        if case let .loaded(detail) = store.state {
            return detail.season.displayTitle
        }
        return ""
    }

    private var effectiveShowsRating: Bool {
        MacDetailActionPolicy.showsRating(
            themeAllows: showsRating,
            profileKind: session.user.profile.kind
        )
    }

    private var playableEpisode: MediaItem? {
        MacDetailActionPolicy.playableEpisode(
            store.firstPlayableEpisode,
            hasPlayHandler: macPlay != nil
        )
    }

    var body: some View {
        Group {
            switch store.state {
            case .idle, .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.detail.loadingSeason)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.detail.couldNotLoadSeason,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: { reload(force: true) }
                    )
                }
            case let .loaded(detail):
                MacLibraryDetailScroll {
                    content(detail)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(navigationTitle)
        .task(id: seasonId) {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.load(seasonId: seasonId, client: session.client)
        }
        .onChange(of: refreshRevision) { _, _ in
            reload(force: true)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
    }

    private func content(_ detail: SeasonDetail) -> some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if let refreshError = store.errorMessage {
                MacLibraryInlineErrorView(message: refreshError) {
                    reload(force: true)
                }
            }

            MacLibraryDetailHeroView(
                title: detail.season.displayTitle,
                eyebrow: detail.show.displayTitle,
                warningBadge: detail.season.needsReview ? strings.detail.needsReviewBadge : nil,
                metadata: detail.season.detailMetadata(
                    episodeCount: store.episodeCount,
                    locale: locale
                ),
                overview: detail.season.overview,
                backdropPath: detail.season.backdropUrl,
                posterPath: detail.season.posterUrl,
                client: session.client
            ) {
                if let episode = playableEpisode, let macPlay {
                    MacHomeFocusableButton(
                        accessibilityLabel: strings.playNamed(episode.displayTitle),
                        action: { macPlay(episode) }
                    ) {
                        MacHomeButtonLabel(
                            title: strings.common.play,
                            symbol: "play.fill",
                            primary: true
                        )
                    }
                    .help(strings.playNamed(episode.displayTitle))
                    .padding(.top, MarinerSpacing.xs)
                }
            }

            MacLibraryGenresSection(genres: detail.genres)

            MacLibraryDetailSection(title: strings.detail.episodes) {
                episodesSection
            }

            MacLibraryTrailersSection(trailers: detail.trailers)

            MacLibraryCreditsSection(
                itemID: seasonId,
                cast: detail.cast,
                crew: detail.crew,
                client: session.client
            )

            MacRelatedTitlesSection(source: .season(detail), client: session.client)
        }
    }

    @ViewBuilder
    private var episodesSection: some View {
        if store.episodes.isEmpty {
            if store.isLoading {
                MacLibraryLoadingView(label: strings.common.loading)
            } else if let episodesError = store.episodesError {
                MacLibraryInlineErrorView(message: episodesError) {
                    retryEpisodes()
                }
            } else {
                MacLibraryDetailCard {
                    Text(strings.detail.noEpisodes)
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            VStack(spacing: layout.density.rowSpacing) {
                ForEach(store.episodes) { episode in
                    MacLibraryEpisodeEntry(
                        episode: episode,
                        client: session.client,
                        showsRating: effectiveShowsRating,
                        macPlay: macPlay
                    )
                }
                if let episodesError = store.episodesError {
                    MacLibraryInlineErrorView(message: episodesError) {
                        retryEpisodes()
                    }
                } else if let loadMoreError = store.loadMoreError {
                    MacLibraryInlineErrorView(message: loadMoreError) {
                        loadMore()
                    }
                } else if store.hasMore {
                    MacLibraryLoadMoreButton(isLoading: store.isLoadingMore) {
                        loadMore()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, MarinerSpacing.xs)
                }
            }
        }
    }

    private func reload(force: Bool) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.load(seasonId: seasonId, client: session.client, force: force)
        }
    }

    private func retryEpisodes() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.retryEpisodes(client: session.client)
        }
    }

    private func loadMore() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.loadMore(client: session.client)
        }
    }
}
