import MarinerKit
import SwiftUI

/// Genres destination in the full-navigation macOS shell. Uses the shared
/// `GenresStore`, renders localized canonical genre names with the server
/// name fallback and pushes genre browse screens through the homogeneous
/// `MacMediaTarget` path.
struct MacGenresView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var store = GenresStore()

    init(session: SessionStore.Session, refreshRevision: UInt64) {
        self.session = session
        self.refreshRevision = refreshRevision
    }

    private var presentation: MacLibraryListPresentation {
        MacLibraryListPresentation(
            hasItems: !store.genres.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    var body: some View {
        Group {
            switch presentation {
            case .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.common.loading)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.genres.couldNotLoad,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: reload
                    )
                }
            case .empty:
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.genres.emptyTitle,
                        message: strings.genres.emptyMessage
                    )
                }
            case .populated:
                populatedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(strings.genres.title)
        .task {
            await load()
        }
        .onChange(of: refreshRevision) { _, _ in
            reload()
        }
        .onChange(of: store.authExpired, initial: true) { _, expired in
            if expired {
                MacDiscoverySession.handleExpiry(for: session, in: sessionStore)
            }
        }
    }

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                HStack(spacing: MarinerSpacing.sm) {
                    Text(strings.genreCount(store.genres.count))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if store.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MarinerPalette.accent)
                            .accessibilityLabel(strings.common.loading)
                    }
                }

                if let errorMessage = store.errorMessage {
                    MacLibraryInlineErrorView(message: errorMessage, retry: reload)
                }

                LazyVGrid(
                    columns: MacDiscoveryLayout.genreColumns(layout: layout, typeSize: typeSize),
                    alignment: .leading,
                    spacing: layout.density.gridSpacing
                ) {
                    ForEach(store.genres) { genre in
                        let title = MacDiscoveryPolicy.genreName(genre, in: strings)
                        MacLibraryFocusableNavigationLink(
                            value: MacMediaTarget.genre(id: genre.id, name: title),
                            accessibilityLabel: "\(title), \(strings.titlesCount(genre.itemCount))"
                        ) {
                            MacGenreCard(
                                genre: genre,
                                title: title,
                                client: session.client
                            )
                        }
                        .frame(maxWidth: 520, alignment: .topLeading)
                    }
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.automatic)
    }

    private func load() async {
        await MacDiscoverySession.ifCurrent(session, in: sessionStore) {
            await store.load(client: session.client)
        }
    }

    private func reload() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            await MacDiscoverySession.ifCurrent(session, in: sessionStore) {
                await store.load(client: session.client)
            }
        }
    }
}
