import MarinerKit
import SwiftUI

/// Genre browse listing backed by the shared `BrowseStore` genre scope. Uses
/// the common macOS results grid/list with keyboard navigation, recursive
/// filter and compound sort sheets, pagination, retry states and session-fenced
/// errors. Opening a credit pushes the item or show target onto the shell's
/// existing path so the genre route and any earlier history stay behind the
/// back button.
struct MacGenreBrowseView: View {
    @MarinerStrings private var strings
    let genreId: String
    let title: String
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.macBrowseLibraries) private var environmentLibraries
    @State private var store: BrowseStore
    @State private var filterState = MacBrowseFilterSortState(defaultSort: .titleAsc)
    @State private var isListView = false

    init(
        genreId: String,
        title: String,
        session: SessionStore.Session,
        refreshRevision: UInt64,
        onOpen: @escaping (MacMediaTarget) -> Void
    ) {
        self.genreId = genreId
        self.title = title
        self.session = session
        self.refreshRevision = refreshRevision
        self.onOpen = onOpen
        _store = State(initialValue: BrowseStore(
            scope: .genre(id: genreId),
            sort: .titleAsc
        ))
    }

    private var presentation: MacLibraryListPresentation {
        MacLibraryListPresentation(
            hasItems: !store.items.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    private var rows: [MacBrowseRowModel] {
        store.items.map { $0.macBrowseRow(in: strings, locale: locale) }
    }

    private var chipLookups: SmartPlaylistLookupNames {
        filterState.chipLookups(strings: strings, libraries: environmentLibraries)
    }

    private var viewToggleButton: some View {
        MacBrowseToolbarButton(
            icon: isListView ? "square.grid.2x2" : "list.bullet",
            label: isListView ? strings.browse.gridView : strings.browse.listView
        ) {
            isListView.toggle()
        }
    }

    var body: some View {
        Group {
            switch presentation {
            case .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.loadingLibrary(title))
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
                emptyContent
            case .populated:
                populatedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(title)
        .macPrimaryToolbar {
            if MacToolbarLayoutPolicy.reversesOrder(layoutDirection: layoutDirection) {
                MacBrowseFilterSortToolbarButtons(
                    state: filterState,
                    store: store,
                    reversesOrder: true
                )
                viewToggleButton
            } else {
                viewToggleButton
                MacBrowseFilterSortToolbarButtons(state: filterState, store: store)
            }
        }
        .macBrowseFilterSort(
            state: filterState,
            store: store,
            client: session.client,
            libraries: environmentLibraries
        )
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

    @ViewBuilder
    private var emptyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                if filterState.hasActiveFilter {
                    activeFilterChips
                    MacLibraryMessageView(
                        title: strings.browse.noMatchesTitle,
                        message: strings.browse.noMatchesBody
                    )
                } else {
                    MacLibraryMessageView(
                        title: strings.genres.noItemsTitle,
                        message: strings.genres.noItemsBody
                    )
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.automatic)
    }

    private var activeFilterChips: some View {
        MacBrowseActiveFilterChips(
            draft: filterState.activeFilter,
            lookups: chipLookups,
            hidesKind: filterState.hidesKind,
            onRemove: { id in
                filterState.removeFilterChip(
                    id,
                    store: store,
                    client: session.client,
                    sessionStore: sessionStore
                )
            },
            onClear: {
                filterState.clearFilter(
                    store: store,
                    client: session.client,
                    sessionStore: sessionStore
                )
            }
        )
    }

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                HStack(spacing: MarinerSpacing.sm) {
                    Text(strings.titlesCount(store.total))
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

                if filterState.hasActiveFilter {
                    activeFilterChips
                }

                if let errorMessage = store.errorMessage {
                    MacLibraryInlineErrorView(message: errorMessage, retry: reload)
                }

                MacBrowseResultsView(
                    rows: rows,
                    isListView: isListView,
                    client: session.client,
                    onOpen: onOpen
                )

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
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.load(client: session.client)
        }
    }

    private func loadMore() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.loadMore(client: session.client)
        }
    }

}
