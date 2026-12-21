import MarinerKit
import SwiftUI

/// Adaptive browse grid backed by the shared `BrowseStore`: first page,
/// sort changes, cursor or offset pagination, refresh retry and session-fenced
/// unauthorized handling. Used by the Movies/TV sections and library pages.
struct MacBrowseStoreView: View {
    @MarinerStrings private var strings
    let surface: MacBrowseSurface
    let client: MarinerClient
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @State private var store: BrowseStore

    init(
        surface: MacBrowseSurface,
        client: MarinerClient,
        session: SessionStore.Session,
        refreshRevision: UInt64,
        onOpen: @escaping (MacMediaTarget) -> Void
    ) {
        self.surface = surface
        self.client = client
        self.session = session
        self.refreshRevision = refreshRevision
        self.onOpen = onOpen
        _store = State(initialValue: surface.makeStore())
    }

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
                    MacLibraryLoadingView(label: strings.loadingLibrary(surface.title(in: strings)))
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.browse.couldNotLoad,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: reload
                    )
                }
            case .empty:
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.browse.nothingTitle,
                        message: strings.browse.nothingMessage
                    )
                }
            case .populated:
                populatedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(surface.title(in: strings))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                MacLibrarySortMenu(current: store.sort) { option in
                    guard sessionStore.isCurrent(client) else { return }
                    Task { await store.setSort(option, client: client) }
                }
                .disabled(store.isLoading && !store.hasLoaded)
            }
        }
        .task {
            guard sessionStore.isCurrent(client) else { return }
            await store.load(client: client)
        }
        .onChange(of: refreshRevision) { _, _ in
            reload()
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(client) {
                sessionStore.handleUnauthorized(for: client)
            }
        }
    }

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                HStack(spacing: MarinerSpacing.sm) {
                    Text(countLabel)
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

                MacLibraryAdaptivePosterGrid(items: store.items) { entry in
                    MacLibraryPosterButton(
                        data: entry.macPosterData(in: strings, locale: locale),
                        client: client,
                        onOpen: { onOpen(MacMediaTarget(entry: entry)) }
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

    private var countLabel: String {
        switch surface.countStyle {
        case .items: strings.titlesCount(store.total)
        case .shows: strings.showCount(store.total)
        }
    }

    private func reload() {
        guard sessionStore.isCurrent(client) else { return }
        Task { await store.load(client: client) }
    }

    private func loadMore() {
        guard sessionStore.isCurrent(client) else { return }
        Task { await store.loadMore(client: client) }
    }
}
