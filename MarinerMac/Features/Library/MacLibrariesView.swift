import MarinerKit
import SwiftUI

/// Libraries overview: real accessible video libraries from the shared Home
/// feed with their recent arrivals. Each cover opens the library's browse
/// listing; music surfaces stay excluded through `videoFeed`.
struct MacLibrariesView: View {
    @MarinerStrings private var strings
    let home: HomeStore
    let session: SessionStore.Session
    let onOpen: (MacMediaTarget) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            switch home.state {
            case .idle, .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.common.loading)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.libraries.couldNotLoad,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: retryHome
                    )
                }
            case let .loaded(rawFeed):
                loadedContent(rawFeed.videoFeed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(strings.libraries.title)
    }

    private func loadedContent(_ feed: HomeResponse) -> some View {
        let libraries = feed.libraries(in: nil)
        return ScrollView {
            VStack(alignment: .leading, spacing: layout.density.sectionSpacing) {
                Text(strings.libraries.title)
                    .font(MarinerTypography.screenTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                if let refreshError = home.refreshError {
                    MacLibraryInlineErrorView(message: refreshError, retry: retryHome)
                }

                if libraries.isEmpty {
                    MacLibraryMessageView(
                        title: strings.libraries.noLibrariesTitle,
                        message: strings.libraries.noLibrariesMessage
                    )
                } else {
                    LazyVGrid(
                        columns: MacLibraryLayout.libraryColumns(
                            typeSize: typeSize,
                            density: layout.density
                        ),
                        spacing: layout.density.gridSpacing
                    ) {
                        ForEach(libraries) { library in
                            MacLibraryCoverCard(
                                library: library,
                                artwork: MacLibraryCoverArtwork.path(for: library, in: feed),
                                client: session.client,
                                onOpen: { onOpen(.library(library.id)) }
                            )
                        }
                    }

                    ForEach(feed.recentlyAdded) { row in
                        if !row.recentlyAdded.isEmpty {
                            recentSection(row, libraryCount: libraries.count)
                        }
                    }
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func recentSection(_ row: HomeLibraryRow, libraryCount: Int) -> some View {
        if libraryCount == 1 {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                Text(strings.browse.recentlyAdded)
                    .font(MarinerTypography.itemTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                posterGrid(row.recentlyAdded)
            }
        } else {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                Text(
                    MacMediaFormatting.metadataLine(
                        [row.library.name, strings.browse.recentlyAdded],
                        locale: locale
                    )
                )
                .font(MarinerTypography.itemTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: layout.density.rowSpacing) {
                        ForEach(row.recentlyAdded) { entry in
                            posterButton(entry)
                                .frame(width: layout.cards.railCardWidth, alignment: .top)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func posterGrid(_ entries: [LibraryEntry]) -> some View {
        MacLibraryAdaptivePosterGrid(items: entries) { entry in
            posterButton(entry)
        }
    }

    private func posterButton(_ entry: LibraryEntry) -> some View {
        MacLibraryPosterButton(
            data: entry.macPosterData(in: strings, locale: locale),
            client: session.client,
            onOpen: { onOpen(MacMediaTarget(entry: entry)) }
        )
    }

    private func retryHome() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await MacLibraryHomeFeed.refresh(
                home: home,
                sessionStore: sessionStore,
                client: session.client
            )
        }
    }
}

private struct MacLibraryCoverCard: View {
    let library: MediaLibrary
    let artwork: String?
    let client: MarinerClient
    let onOpen: () -> Void
    @MarinerStrings private var strings
    @Environment(\.marinerLayout) private var layout

    private var iconName: String {
        switch library.type {
        case "movie": "film.fill"
        case "tv": "tv.fill"
        case "music": "music.note"
        default: "folder.fill"
        }
    }

    private var subtitle: String {
        "\(library.kindLabel) · \(strings.itemCount(library.itemCount))"
    }

    private var accessibilityLabel: String {
        "\(library.name), \(library.kindLabel), \(strings.itemCount(library.itemCount)), \(strings.libraries.browseAll)"
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: iconName)
                    .font(MarinerTypography.iconHeadline)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .padding(MarinerSpacing.ten)
                    .background(MarinerPalette.overlayScrim.opacity(0.6), in: Circle())
                    .accessibilityHidden(true)
                Spacer(minLength: 28)
                HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.sm) {
                    Text(library.name)
                        .font(MarinerTypography.sectionTitle)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .font(MarinerTypography.footnoteSemibold)
                        .accessibilityHidden(true)
                }
                Text(subtitle)
                    .font(MarinerTypography.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.libraries.browseAll)
                    .font(MarinerTypography.captionSemibold)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(MarinerPalette.onMedia)
            .padding(layout.density.cardPadding)
            .frame(
                maxWidth: .infinity,
                minHeight: 156,
                alignment: .bottomLeading
            )
            .background {
                ZStack {
                    MacArtwork(client: client, path: artwork)
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.12),
                            .init(color: MarinerPalette.overlayScrim, location: 0.68),
                            .init(color: MarinerPalette.overlayScrim, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                    .stroke(
                        MarinerPalette.outlineVariant.opacity(0.35),
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}
