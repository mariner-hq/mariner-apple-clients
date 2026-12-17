import MarinerKit
import SwiftUI

struct HomeView: View {
    let store: HomeStore
    let client: MarinerClient
    let displayName: String

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(.top, 8)
                    .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .marinerDestinations(client: client)
            .refreshable {
                await store.refresh(client: client)
            }
            .task {
                await store.load(client: client)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            HomeLoadingView(displayName: displayName)
        case let .failed(message):
            MarinerMessageView(
                title: "Could not load your home",
                message: message,
                actionTitle: "Try again",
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
    let displayName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Welcome back, \(displayName)")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.horizontal, 20)

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MarinerPalette.surfaceContainer.opacity(0.7))
                .frame(height: 300)
                .padding(.horizontal, 20)
                .accessibilityHidden(true)

            HStack(spacing: 12) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer.opacity(0.6))
                        .frame(width: 132, height: 198)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()

            ProgressView()
                .tint(MarinerPalette.accent)
                .padding(.horizontal, 20)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Loading your home")
    }
}

private struct HomeFeedView: View {
    let feed: HomeResponse
    let client: MarinerClient
    let displayName: String

    private var spotlightID: String? {
        feed.spotlightItem?.id ?? feed.spotlightShow?.id ?? feed.spotlightFeaturedItem?.id
    }

    private var hasRows: Bool {
        !feed.continueWatching.isEmpty
            || !feed.upNext.isEmpty
            || !feed.featured.isEmpty
            || !feed.favorites.isEmpty
            || !feed.recentlyAdded.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Welcome back, \(displayName)")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.horizontal, 20)
                .padding(.top, 4)

            if !feed.hasLibraries {
                MarinerMessageView(
                    title: "No libraries yet",
                    message: "Add a library in the Mariner web app. Your movies, shows and music will appear here."
                )
            } else if !feed.hasItems {
                MarinerMessageView(
                    title: "Your library is getting ready",
                    message: "Mariner has libraries but nothing to show yet. Once a scan finds media, it will appear here."
                )
            } else if spotlight == nil && !hasRows {
                MarinerMessageView(
                    title: "Nothing to watch yet",
                    message: "Files exist in your libraries, but none are ready to present yet."
                )
            } else {
                if let spotlight {
                    NavigationLink(value: spotlight.route) {
                        SpotlightCardView(
                            label: spotlight.label,
                            title: spotlight.title,
                            subtitle: spotlight.subtitle,
                            overview: spotlight.overview,
                            artPath: spotlight.artPath,
                            progress: spotlight.progress,
                            client: client
                        )
                    }
                    .buttonStyle(.plain)
                }

                rows
            }
        }
    }

    private var spotlight: SpotlightData? {
        if let item = feed.spotlightItem {
            return SpotlightData(
                label: "Continue watching",
                title: item.displayTitle,
                subtitle: item.contextLabel,
                overview: item.overview,
                artPath: item.backdropUrl ?? item.posterUrl,
                progress: item.progressFraction,
                route: AppRoute(item: item)
            )
        }
        if let show = feed.spotlightShow {
            return SpotlightData(
                label: "Featured",
                title: show.displayTitle,
                subtitle: ["TV", show.year.map(String.init)].compactMap { $0 }.joined(separator: " · "),
                overview: show.overview,
                artPath: show.backdropUrl ?? show.posterUrl,
                progress: nil,
                route: AppRoute(show: show)
            )
        }
        if let movie = feed.spotlightFeaturedItem {
            return SpotlightData(
                label: "Featured",
                title: movie.displayTitle,
                subtitle: movie.contextLabel,
                overview: movie.overview,
                artPath: movie.backdropUrl ?? movie.posterUrl,
                progress: nil,
                route: AppRoute(item: movie)
            )
        }
        return nil
    }

    @ViewBuilder
    private var rows: some View {
        let promotedID = spotlightID

        let continueWatching = feed.continueWatching.filter { $0.id != promotedID }
        if !continueWatching.isEmpty {
            MediaRowView(title: "Continue watching", items: continueWatching) { item in
                NavigationLink(value: AppRoute(item: item)) {
                    WideCardView(item: item, client: client)
                }
                .buttonStyle(.plain)
            }
        }

        let upNext = feed.upNext.filter { $0.id != promotedID }
        if !upNext.isEmpty {
            MediaRowView(title: "Up next", items: upNext) { item in
                NavigationLink(value: AppRoute(item: item)) {
                    WideCardView(item: item, client: client)
                }
                .buttonStyle(.plain)
            }
        }

        let featured = feed.featured.filter { $0.id != promotedID }
        if !featured.isEmpty {
            MediaRowView(title: "Featured", items: featured) { entry in
                NavigationLink(value: AppRoute(entry: entry)) {
                    PosterCardView(data: entry.posterCardData, client: client)
                        .frame(width: 132, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }

        if !feed.favorites.isEmpty {
            MediaRowView(title: "My favorites", items: feed.favorites) { item in
                NavigationLink(value: AppRoute(item: item)) {
                    PosterCardView(data: item.posterCardData, client: client)
                        .frame(width: 132, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }

        ForEach(feed.recentlyAdded) { row in
            if !row.recentlyAdded.isEmpty {
                MediaRowView(title: row.library.name, items: row.recentlyAdded) { entry in
                    NavigationLink(value: AppRoute(entry: entry)) {
                        PosterCardView(data: entry.posterCardData, client: client)
                            .frame(width: 132, alignment: .leading)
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
}
