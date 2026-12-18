import MarinerKit
import SwiftUI

/// Build library covers from the existing feed, without a browse call per tile.
struct LibrariesView: View {
    @MarinerStrings private var strings
    let store: HomeStore
    let client: MarinerClient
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
            .toolbar(.hidden, for: .navigationBar)
            .marinerDestinations(client: client)
            .refreshable {
                await store.refresh(client: client)
            }
        }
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
            case let .loaded(feed):
                if feed.libraries.isEmpty {
                    MarinerMessageView(
                        title: strings.libraries.noLibrariesTitle,
                        message: strings.libraries.noLibrariesMessage
                    )
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: layout.density.gridSpacing)],
                              spacing: layout.density.gridSpacing) {
                        ForEach(feed.libraries) { library in
                            NavigationLink(value: AppRoute(library: library)) {
                                LibraryCover(library: library, artwork: cover(for: library, in: feed), client: client)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func cover(for library: MediaLibrary, in feed: HomeResponse) -> String? {
        let entries = feed.recentlyAdded.first { $0.id == library.id }?.recentlyAdded ?? []
        return entries.lazy.compactMap { $0.backdropUrl?.trimmedNonEmpty }.first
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
            Spacer(minLength: hasCover ? 38 : 8)
            HStack {
                Text(library.name)
                    .font(MarinerTypography.itemTitle)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(MarinerTypography.iconHeadline)
                    .accessibilityHidden(true)
            }
            Text(subtitle).font(MarinerTypography.subheadline)
        }
        .foregroundStyle(hasCover ? MarinerPalette.onMedia : MarinerPalette.textFoam)
        .padding(layout.density.screenMargin)
        .background {
            if hasCover {
                RemoteImage(path: artwork, client: client)
                    .overlay(LinearGradient(colors: [.clear, MarinerPalette.overlayScrim, MarinerPalette.overlayScrim],
                                            startPoint: .top, endPoint: .bottom))
            }
        }
        .modifier(ArtworkFrame())
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        "\(library.kindLabel) · \(strings.itemCount(library.itemCount))"
    }
}
