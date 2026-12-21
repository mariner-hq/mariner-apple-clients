import MarinerKit
import SwiftUI

struct GenresView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout
    @State private var store = GenresStore()

    private var presentation: ListStatePresentation {
        ListStatePresentation(
            hasItems: !store.genres.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        return [GridItem(.adaptive(minimum: 150), spacing: layout.density.gridSpacing, alignment: .top)]
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState) {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.genres.title)
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .loading:
            LoadingStateView(label: strings.common.loading)
        case let .failed(errorMessage):
            MarinerMessageView(
                title: strings.genres.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        case .empty:
            MarinerMessageView(
                title: strings.genres.emptyTitle,
                message: strings.genres.emptyMessage
            )
        case .populated:
            populatedContent
        }
    }

    @ViewBuilder
    private var populatedContent: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            HStack {
                Text(strings.genreCount(store.genres.count))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                Spacer()
                if store.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                }
            }

            if let errorMessage = store.errorMessage {
                MarinerInlineErrorView(message: errorMessage) {
                    Task { await store.load(client: client) }
                }
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: layout.density.gridSpacing) {
                ForEach(store.genres) { genre in
                    NavigationLink(value: AppRoute.genre(id: genre.id, name: strings.genreName(genre))) {
                        GenreCardView(genre: genre, client: client)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// Landscape genre card with representative artwork, a bottom scrim and a
/// Port Light placeholder when the server has no poster for the genre.
private struct GenreCardView: View {
    @MarinerStrings private var strings
    let genre: Genre
    let client: MarinerClient
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    private var aspect: CGFloat {
        typeSize.isAccessibilitySize ? 4.0 / 3.0 : 16.0 / 9.0
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(path: genre.imageUrl, client: client)
                .aspectRatio(aspect, contentMode: .fit)
                .accessibilityHidden(true)
            LinearGradient(
                colors: [.clear, MarinerPalette.overlayScrim.opacity(0.88)],
                startPoint: .top,
                endPoint: .bottom
            )
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.genreName(genre))
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.titlesCount(genre.itemCount))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.onMedia.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(layout.density.cardPadding)
        }
        .modifier(ArtworkFrame())
        .contentShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(strings.genreName(genre)), \(strings.titlesCount(genre.itemCount))")
    }
}
