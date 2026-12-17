import MarinerKit
import SwiftUI

/// Grid of library entries backed by `POST /api/v1/browse`, with sort control
/// and cursor/offset pagination. Works for movie, TV, music and other
/// libraries because entries are type-tagged by the server.
struct LibraryBrowseView: View {
    let libraryId: String
    let name: String
    let type: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store: BrowseStore

    init(libraryId: String, name: String, type: String, client: MarinerClient) {
        self.libraryId = libraryId
        self.name = name
        self.type = type
        self.client = client
        _store = State(
            initialValue: BrowseStore(
                scope: .library(id: libraryId),
                sort: Self.defaultSort(for: type)
            )
        )
    }

    private static func defaultSort(for type: String) -> BrowseSort {
        switch type {
        case "movie", "tv", "music": .addedDesc
        default: .titleAsc
        }
    }

    private let columns = [
        GridItem(.adaptive(minimum: 132), spacing: 12, alignment: .top),
    ]

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                sortMenu
            }
        }
        .task {
            await store.load(client: client)
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized()
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(BrowseSort.allCases) { option in
                Button {
                    Task { await store.setSort(option, client: client) }
                } label: {
                    if option == store.sort {
                        Label(option.displayLabel, systemImage: "checkmark")
                    } else {
                        Text(option.displayLabel)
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
            LoadingStateView(label: strings.loadingLibrary(name))
        } else if let errorMessage = store.errorMessage, store.items.isEmpty {
            MarinerMessageView(
                title: strings.browse.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
            .padding(.top, 32)
        } else if store.items.isEmpty {
            MarinerMessageView(
                title: strings.browse.nothingTitle,
                message: strings.browse.nothingMessage
            )
            .padding(.top, 32)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(store.itemCountLabel)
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
                    inlineError(errorMessage) {
                        Task { await store.load(client: client) }
                    }
                }

                LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                    ForEach(store.items) { entry in
                        NavigationLink(value: AppRoute(entry: entry)) {
                            PosterCardView(data: entry.posterCardData, client: client)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let loadMoreError = store.loadMoreError {
                    inlineError(loadMoreError) {
                        Task { await store.loadMore(client: client) }
                    }
                }

                if store.hasMore {
                    LoadMoreButton(isLoading: store.isLoadingMore) {
                        Task { await store.loadMore(client: client) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                }
            }
        }
    }

    private func inlineError(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.common.tryAgain, action: retry)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(MarinerPalette.error.opacity(0.1))
        )
    }
}
