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

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
        }
        .scrollIndicators(.hidden)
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
        if store.isLoading && store.items.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage, store.items.isEmpty {
            MarinerMessageView(
                title: strings.favorites.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else if store.items.isEmpty {
            MarinerMessageView(
                title: strings.favorites.emptyTitle,
                message: strings.favorites.emptyMessage
            )
        } else {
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
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .padding(.top, MarinerSpacing.sm)
            }
            if store.hasMore {
                LoadMoreButton(isLoading: store.isLoadingMore) {
                    Task { await store.loadMore(client: client) }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, MarinerSpacing.md)
            }
        }
    }
}
