import MarinerKit
import SwiftUI

/// Show detail: header, genres, seasons list and aggregated credits.
struct ShowDetailView: View {
    let showId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(ThemeStore.self) private var theme
    @State private var store = ShowDetailStore()
    @State private var showCollectionsSheet = false

    var body: some View {
        ScrollView {
            content
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome()
        .task(id: showId) {
            await store.load(showId: showId, client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized()
            }
        }
        .sheet(isPresented: $showCollectionsSheet) {
            AddToCollectionView(target: .show(showId), client: client)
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
            .padding(.top, 32)
        case let .loaded(detail):
            ShowDetailContent(
                detail: detail,
                client: client,
                showsRating: showsRating,
                onAddToCollection: { showCollectionsSheet = true }
            )
        }
    }
}

private struct ShowDetailContent: View {
    let detail: ShowDetail
    let client: MarinerClient
    let showsRating: Bool
    let onAddToCollection: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            DetailHeroView(
                title: detail.show.displayTitle,
                eyebrow: strings.detail.tvShow,
                metadata: detail.show.detailMetadata(showingRating: showsRating),
                overview: detail.show.overview,
                backdropPath: detail.show.backdropUrl,
                posterPath: detail.show.posterUrl,
                client: client
            ) {
                Button(action: onAddToCollection) {
                    Image(systemName: "rectangle.stack.badge.plus")
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .frame(width: 44, height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .fill(MarinerPalette.surfaceContainer)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .stroke(MarinerPalette.outlineVariant.opacity(0.8), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(strings.collections.addToCollection)
            }

            GenreChipRow(genres: detail.genres)

            if !detail.seasons.isEmpty {
                DetailSectionView(title: strings.detail.seasons) {
                    LazyVStack(spacing: 10) {
                        ForEach(detail.seasons) { season in
                            NavigationLink(value: AppRoute(season: season)) {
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
        }
    }
}
