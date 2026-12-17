import MarinerKit
import SwiftUI

/// Reusable entry grid backed by `POST /api/v1/browse`, with sort control and
/// cursor/offset pagination. Shared by libraries, genres and future scopes.
struct BrowseGridView: View {
    let scope: BrowseScope
    let title: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store: BrowseStore
    @State private var isListView = false

    init(scope: BrowseScope, title: String, initialSort: BrowseSort, client: MarinerClient) {
        self.scope = scope
        self.title = title
        self.client = client
        _store = State(initialValue: BrowseStore(scope: scope, sort: initialSort))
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
        .marinerDetailChrome(title: title)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    isListView.toggle()
                } label: {
                    Image(systemName: isListView ? "square.grid.2x2" : "list.bullet")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(isListView ? strings.browse.gridView : strings.browse.listView)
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
            LoadingStateView(label: strings.loadingLibrary(title))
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

                if isListView {
                    LazyVStack(spacing: 8) {
                        ForEach(store.items) { entry in
                            NavigationLink(value: AppRoute(entry: entry)) {
                                BrowseListRow(data: entry.posterCardData, client: client)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(store.items) { entry in
                            NavigationLink(value: AppRoute(entry: entry)) {
                                PosterCardView(data: entry.posterCardData, client: client)
                            }
                            .buttonStyle(.plain)
                        }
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

private struct BrowseListRow: View {
    let data: PosterCardData
    let client: MarinerClient

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(path: data.artPath, client: client)
                .frame(width: 56, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(data.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(2)
                if let subtitle = data.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}
