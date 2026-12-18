import MarinerKit
import SwiftUI

struct FavoritesView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @State private var store = FavoritesStore()

    private var presentation: ListStatePresentation {
        ListStatePresentation(
            hasItems: !store.items.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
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
        .marinerDetailChrome(title: strings.favorites.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                sortMenu
            }
        }
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(BrowseSort.allCases) { option in
                Button {
                    Task { await store.setSort(option, client: client) }
                } label: {
                    if option == store.sort {
                        Label(option.displayLabel(in: strings), systemImage: "checkmark")
                    } else {
                        Text(option.displayLabel(in: strings))
                    }
                }
            }
        } label: {
            Label(strings.browse.sort, systemImage: "arrow.up.arrow.down")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(strings.browse.sortTitles)
        .disabled(store.isLoading)
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .loading:
            LoadingStateView(label: strings.common.loading)
        case let .failed(error):
            MarinerMessageView(
                title: strings.favorites.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        case .empty:
            MarinerMessageView(
                title: strings.favorites.emptyTitle,
                message: strings.favorites.emptyMessage
            )
        case .populated:
            populatedContent
        }
    }

    @ViewBuilder
    private var populatedContent: some View {
        if let error = store.errorMessage {
            MarinerInlineErrorView(message: error) {
                Task { await store.load(client: client) }
            }
        }
        LazyVGrid(
            columns: layout.posterColumns(at: typeSize),
            alignment: .leading,
            spacing: layout.density.gridSpacing
        ) {
            ForEach(store.items) { item in
                ArtworkLink(value: AppRoute(item: item)) {
                    PosterCardView(data: item.posterCardData(locale: locale), client: client)
                }
                .buttonStyle(.plain)
            }
        }
        if let error = store.loadMoreError {
            MarinerInlineErrorView(message: error) {
                Task { await store.loadMore(client: client) }
            }
            .padding(.top, MarinerSpacing.sm)
        } else if store.hasMore {
            LoadMoreButton(isLoading: store.isLoadingMore) {
                Task { await store.loadMore(client: client) }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, MarinerSpacing.md)
        }
    }
}
