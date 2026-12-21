import MarinerKit
import SwiftUI

/// Paginated favorites grid backed by `FavoritesStore`, with sort presets,
/// inline retry and a real empty-state action that opens Libraries.
struct MacFavoritesView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    let onBrowseLibraries: () -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @State private var store = FavoritesStore()

    private var presentation: MacLibraryListPresentation {
        MacLibraryListPresentation(
            hasItems: !store.items.isEmpty,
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
                        title: strings.favorites.couldNotLoad,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: reload
                    )
                }
            case .empty:
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.favorites.emptyTitle,
                        message: strings.favorites.emptyMessage,
                        actionTitle: strings.favorites.emptyAction,
                        action: onBrowseLibraries
                    )
                }
            case .populated:
                populatedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(strings.favorites.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                MacLibrarySortMenu(current: store.sort) { option in
                    guard sessionStore.isCurrent(session.client) else { return }
                    Task { await store.setSort(option, client: session.client) }
                }
                .disabled(store.isLoading && !store.hasLoaded)
            }
        }
        .task {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.load(client: session.client)
        }
        .onChange(of: refreshRevision) { _, _ in
            reload()
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
    }

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                HStack(spacing: MarinerSpacing.sm) {
                    Text(strings.titlesCount(store.total))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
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

                MacLibraryAdaptivePosterGrid(items: store.items) { item in
                    MacLibraryPosterButton(
                        data: item.macPosterData(locale: locale),
                        client: session.client,
                        onOpen: { onOpen(.item(item.id)) }
                    )
                }

                if let loadMoreError = store.loadMoreError {
                    MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
                } else if store.hasMore {
                    MacLibraryLoadMoreButton(isLoading: store.isLoadingMore, action: loadMore)
                        .frame(maxWidth: .infinity)
                        .padding(.top, MarinerSpacing.xs)
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.hidden)
    }

    private func reload() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task { await store.load(client: session.client) }
    }

    private func loadMore() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task { await store.loadMore(client: session.client) }
    }
}
