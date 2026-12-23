import MarinerKit
import SwiftUI

/// Libraries tab overview: video-library covers with recent arrivals and
/// entry into each library page, plus top-bar Movies and TV section links.
/// Covers reuse the existing home feed, without a browse call per tile.
struct LibrariesView: View {
    @MarinerStrings private var strings
    let store: HomeStore
    let client: MarinerClient
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.top, MarinerSpacing.sm)
                    .padding(.bottom, 32)
                    .marinerContentWidth()
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .marinerDetailChrome(title: "")
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    ShellSearchLink()
                    PartyIndicatorView(client: client)
                    ShellMenuView()
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    sectionLink(.movie)
                    sectionLink(.tv)
                }
            }
            .marinerDestinations(client: client)
            .refreshable {
                await store.refresh(client: client)
            }
        }
    }

    private func sectionLink(_ section: LibrarySection) -> some View {
        let title: String = switch section {
        case .movie: strings.libraryTypes.movie
        case .tv: strings.libraryTypes.tv
        }
        return NavigationLink(value: AppRoute.librarySection(section)) {
            Text(title)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.horizontal, MarinerSpacing.sm)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            Text(strings.libraries.title)
                .font(MarinerTypography.hero)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.top, MarinerSpacing.xs)

            switch store.state {
            case .idle, .loading:
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
            case let .failed(message):
                MarinerMessageView(
                    title: strings.libraries.couldNotLoad,
                    message: message,
                    actionTitle: strings.common.tryAgain,
                    action: { Task { await store.refresh(client: client) } }
                )
            case let .loaded(rawFeed):
                let feed = rawFeed.videoFeed
                if feed.libraries.isEmpty {
                    MarinerMessageView(
                        title: strings.libraries.noLibrariesTitle,
                        message: strings.libraries.noLibrariesMessage
                    )
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: layout.density.gridSpacing)],
                              spacing: layout.density.gridSpacing) {
                        ForEach(feed.libraries) { library in
                            ArtworkLink(value: AppRoute(library: library)) {
                                LibraryCover(library: library, artwork: cover(for: library, in: feed), client: client)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    ForEach(feed.recentlyAdded) { row in
                        if !row.recentlyAdded.isEmpty {
                            if feed.libraries.count == 1 {
                                Text(strings.browse.recentlyAdded)
                                    .font(MarinerTypography.itemTitle)
                                    .foregroundStyle(MarinerPalette.textFoam)
                                    .accessibilityAddTraits(.isHeader)
                                LazyVGrid(columns: layout.posterColumns(at: typeSize), spacing: layout.density.gridSpacing) {
                                    ForEach(row.recentlyAdded) { entry in
                                        recentLink(entry)
                                    }
                                }
                            } else {
                                MediaRowView(title: "\(row.library.name) · \(strings.browse.recentlyAdded)",
                                             items: row.recentlyAdded) { entry in
                                    recentLink(entry, inRail: true).frame(width: layout.cards.railCardWidth)
                                }
                                .padding(.horizontal, -layout.density.screenMargin)
                            }
                        }
                    }
                }
            }
        }
    }

    private func recentLink(_ entry: LibraryEntry, inRail: Bool = false) -> some View {
        ArtworkLink(value: AppRoute(entry: entry)) {
            PosterCardView(data: entry.posterCardData(in: strings), client: client, inRail: inRail)
        }
        .buttonStyle(.plain)
    }

    private func cover(for library: MediaLibrary, in feed: HomeResponse) -> String? {
        let entries = feed.recentlyAdded.first { $0.id == library.id }?.recentlyAdded ?? []
        return entries.lazy.compactMap { $0.backdropUrl?.trimmedNonEmpty }.first
            ?? entries.lazy.compactMap { $0.posterUrl?.trimmedNonEmpty }.first
    }
}

private struct LibraryCover: View {
    @MarinerStrings private var strings
    let library: MediaLibrary
    let artwork: String?
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    private var iconName: String {
        switch library.type {
        case "movie": "film.fill"
        case "tv": "tv.fill"
        case "music": "music.note"
        default: "folder.fill"
        }
    }

    var body: some View {
        let hasCover = artwork != nil && layout.chrome.showsBackdropArtwork
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Image(systemName: iconName)
                .font(MarinerTypography.iconHeadline)
                .padding(MarinerSpacing.ten)
                .background(hasCover ? MarinerPalette.overlayScrim : MarinerPalette.surfaceContainerHigh, in: Circle())
                .accessibilityHidden(true)
            Spacer(minLength: hasCover ? 60 : 8)
            HStack {
                Text(library.name)
                    .font(MarinerTypography.screenTitle)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(MarinerTypography.iconHeadline)
                    .accessibilityHidden(true)
            }
            Text(subtitle).font(MarinerTypography.subheadline)
            Text(strings.libraries.browseAll)
                .font(MarinerTypography.captionSemibold)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(hasCover ? MarinerPalette.onMedia : MarinerPalette.textFoam)
        .padding(layout.density.screenMargin)
        .background {
            if hasCover {
                RemoteImage(path: artwork, client: client)
                    .overlay(LinearGradient(stops: [
                        .init(color: .clear, location: 0.18),
                        .init(color: MarinerPalette.overlayScrim, location: 0.7),
                        .init(color: MarinerPalette.overlayScrim, location: 1)
                    ], startPoint: .top, endPoint: .bottom))
            }
        }
        .modifier(ArtworkFrame())
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        "\(library.kindLabel) · \(strings.itemCount(library.itemCount))"
    }
}
