import MarinerKit
import SwiftUI

/// Actionable macOS show detail backed by `ShowDetailStore`: hero Play uses
/// the shared first present episode lookup, seasons push the local season
/// destination and credits stay aggregated.
struct MacShowDetailView: View {
    @MarinerStrings private var strings
    let showId: String
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.marinerShowsRatingText) private var showsRating
    @Environment(\.macPlay) private var macPlay
    @Environment(\.locale) private var locale
    @State private var store = ShowDetailStore()

    private var navigationTitle: String {
        if case let .loaded(detail) = store.state {
            return detail.show.displayTitle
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
                    MacLibraryLoadingView(label: strings.detail.loadingShow)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.detail.couldNotLoadShow,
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
        .task(id: showId) {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.load(showId: showId, client: session.client)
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

    private func content(_ detail: ShowDetail) -> some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            if let refreshError = store.errorMessage {
                MacLibraryInlineErrorView(message: refreshError) {
                    reload(force: true)
                }
            }

            MacLibraryDetailHeroView(
                title: detail.show.displayTitle,
                eyebrow: strings.detail.tvShow,
                warningBadge: detail.show.needsReview ? strings.detail.needsReviewBadge : nil,
                metadata: detail.show.detailMetadata(
                    showingRating: effectiveShowsRating,
                    locale: locale,
                    seasonCount: detail.seasons.count
                ),
                overview: detail.show.overview,
                backdropPath: detail.show.backdropUrl,
                posterPath: detail.show.posterUrl,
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

            if store.episodeLookupFailed {
                MacLibraryInlineErrorView(message: strings.detail.episodeLookupFailed) {
                    reload(force: false)
                }
            }

            MacLibraryGenresSection(genres: detail.genres)

            MacLibraryDetailSection(title: strings.detail.seasons) {
                if detail.seasons.isEmpty {
                    MacLibraryDetailCard {
                        Text(strings.detail.noSeasons)
                            .font(MarinerTypography.subheadline)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 280), spacing: layout.density.rowSpacing, alignment: .top)],
                        spacing: layout.density.rowSpacing
                    ) {
                        ForEach(detail.seasons) { season in
                            MacLibraryFocusableNavigationLink(
                                value: MacMediaTarget.season(season.id),
                                accessibilityLabel: strings.openDetails(season.displayTitle)
                            ) {
                                MacLibrarySeasonCard(season: season, client: session.client)
                            }
                        }
                    }
                }
            }

            MacLibraryTrailersSection(trailers: detail.trailers)

            if !detail.companies.isEmpty {
                MacLibraryDetailSection(title: strings.detail.production) {
                    MacLibraryDetailCard {
                        Text(detail.companies.map(\.name).joined(separator: ", "))
                            .font(MarinerTypography.subheadline)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            MacLibraryCreditsSection(
                itemID: showId,
                cast: detail.cast,
                crew: detail.crew,
                client: session.client
            )

            MacRelatedTitlesSection(source: .show(detail.show), client: session.client)
        }
    }

    private func reload(force: Bool) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.load(showId: showId, client: session.client, force: force)
        }
    }
}
