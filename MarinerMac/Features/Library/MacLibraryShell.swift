import MarinerKit
import SwiftUI

/// Signed-in macOS shell: a native resizable, collapsible sidebar around a
/// detail navigation stack. The shell owns the shared Home feed so Home,
/// Libraries and search reuse one request, and keeps navigation state stable
/// across server theme, locale, RTL and Easy Reading changes.
struct MacLibraryShell: View {
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ThemeStore.self) private var theme
    @Environment(LanguageStore.self) private var language
    @MarinerStrings private var strings
    @State private var home = HomeStore()
    @State private var navigation = MacLibraryNavigationState()
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var refreshRevision: UInt64 = 0
    @State private var isSearchPresented = false
    @State private var pendingSearchTarget: MacMediaTarget?

    init(session: SessionStore.Session) {
        self.session = session
    }

    private var navSet: MarinerNavSet {
        theme.navigationSet(profileKind: session.user.profile.kind)
    }

    private var destinations: [MacLibraryDestination] {
        MacLibraryNavigationPolicy.primaryDestinations(for: navSet)
    }

    private var pathBinding: Binding<[MacMediaTarget]> {
        Binding(
            get: { navigation.path },
            set: { navigation.setPath($0) }
        )
    }

    private var rootRefreshRevision: UInt64 {
        navigation.path.isEmpty ? refreshRevision : 0
    }

    private var accessibleVideoLibraries: [MediaLibrary] {
        if case let .loaded(feed) = home.state {
            return feed.videoLibraries
        }
        return []
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MacLibrarySidebar(
                session: session,
                selection: navigation.selection,
                destinations: destinations,
                onSelect: { destination in
                    navigation.select(destination)
                }
            )
            .navigationSplitViewColumnWidth(
                min: MacLibraryLayout.sidebarMinimumWidth,
                ideal: MacLibraryLayout.sidebarIdealWidth,
                max: MacLibraryLayout.sidebarMaximumWidth
            )
        } detail: {
            detailColumn
        }
        .navigationSplitViewStyle(.balanced)
        .background(MarinerPalette.background)
        .task(id: language.metadataRevision) {
            await MacLibraryHomeFeed.load(
                home: home,
                sessionStore: sessionStore,
                client: session.client,
                metadataRevision: language.metadataRevision
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .homeFeedDidChange)) { _ in
            Task {
                await MacLibraryHomeFeed.refresh(
                    home: home,
                    sessionStore: sessionStore,
                    client: session.client
                )
            }
        }
        .onChange(of: home.authExpired) { _, expired in
            if expired { handleUnauthorized() }
        }
        .onChange(of: navSet) { _, newValue in
            navigation.normalize(
                for: MacLibraryNavigationPolicy.allowedDestinations(for: newValue)
            )
        }
        .sheet(isPresented: $isSearchPresented, onDismiss: openPendingSearchTarget) {
            MacSearchView(
                home: home,
                session: session,
                onOpen: { target in
                    pendingSearchTarget = target
                    isSearchPresented = false
                }
            )
            .environment(sessionStore)
        }
    }

    @ViewBuilder
    private var destinationRoot: some View {
        switch navigation.selection {
        case .home:
            MacLibraryHomeDestination(
                home: home,
                session: session,
                onOpen: { target in open(target) }
            )
        case .libraries:
            MacLibrariesView(
                home: home,
                session: session,
                onOpen: { target in open(target) }
            )
        case .movies:
            MacBrowseStoreView(
                surface: .section(.movie),
                client: session.client,
                session: session,
                refreshRevision: rootRefreshRevision,
                onOpen: { target in open(target) }
            )
        case .tv:
            MacBrowseStoreView(
                surface: .section(.tv),
                client: session.client,
                session: session,
                refreshRevision: rootRefreshRevision,
                onOpen: { target in open(target) }
            )
        case .favorites:
            MacFavoritesView(
                session: session,
                refreshRevision: rootRefreshRevision,
                onOpen: { target in open(target) },
                onBrowseLibraries: { navigation.select(.libraries) }
            )
        case .account:
            MacLibraryAccountDestination(
                session: session,
                refreshRevision: refreshRevision
            )
        }
    }

    private var detailColumn: some View {
        NavigationStack(path: pathBinding) {
            destinationRoot
                .navigationDestination(for: MacMediaTarget.self) { target in
                    MacLibraryRouteView(
                        target: target,
                        home: home,
                        session: session,
                        refreshRevision: refreshRevision,
                        onOpen: { next in open(next) },
                        onReplaceTop: { replacement in
                            navigation.replaceTop(with: replacement)
                        }
                    )
                }
        }
        .id(navigation.selection)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MarinerPalette.background)
        .environment(\.macBrowseLibraries, accessibleVideoLibraries)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                searchToolbarButton
                refreshToolbarButton
            }
        }
    }

    private var searchToolbarButton: some View {
        Button {
            isSearchPresented = true
        } label: {
            Label(strings.more.search, systemImage: "magnifyingglass")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44, alignment: .center)
                .contentShape(Rectangle())
        }
        .keyboardShortcut("k", modifiers: .command)
        .accessibilityLabel(strings.more.search)
        .help(strings.more.search)
    }

    private var refreshToolbarButton: some View {
        Button {
            refreshActiveSurface()
        } label: {
            Label(strings.common.tryAgain, systemImage: "arrow.clockwise")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44, alignment: .center)
                .contentShape(Rectangle())
        }
        .keyboardShortcut("r", modifiers: .command)
        .accessibilityLabel(strings.common.tryAgain)
        .help(strings.common.tryAgain)
    }

    private func open(_ target: MacMediaTarget) {
        navigation.open(target)
    }

    private func openPendingSearchTarget() {
        guard let target = pendingSearchTarget else { return }
        pendingSearchTarget = nil
        open(target)
    }

    private func refreshActiveSurface() {
        guard sessionStore.isCurrent(session.client) else { return }
        refreshRevision &+= 1
        Task {
            await MacLibraryHomeFeed.refresh(
                home: home,
                sessionStore: sessionStore,
                client: session.client
            )
        }
    }

    private func handleUnauthorized() {
        guard sessionStore.isCurrent(session.client) else { return }
        sessionStore.handleUnauthorized(for: session.client)
    }
}

/// Keeps the toolbar title stable while the Home feed loads.
private struct MacLibraryHomeDestination: View {
    @MarinerStrings private var strings
    let home: HomeStore
    let session: SessionStore.Session
    let onOpen: (MacMediaTarget) -> Void

    var body: some View {
        MacHomeView(store: home, session: session, onOpen: onOpen)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MarinerPalette.background)
            .navigationTitle(strings.tabs.home)
    }
}

/// Hosts the account surface and recreates it on explicit refresh so its
/// own stores reload.
private struct MacLibraryAccountDestination: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let refreshRevision: UInt64

    var body: some View {
        MacAccountView(session: session)
            .id(refreshRevision)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(MarinerPalette.background)
            .navigationTitle(strings.account.title)
    }
}

/// Resolves pushed library, item and show targets from the detail stack.
private struct MacLibraryRouteView: View {
    let target: MacMediaTarget
    let home: HomeStore
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    let onReplaceTop: (MacMediaTarget) -> Void

    var body: some View {
        switch target {
        case let .item(id):
            MacItemDetailView(
                itemId: id,
                session: session,
                refreshRevision: refreshRevision
            )
        case let .show(id):
            MacShowDetailView(
                showId: id,
                session: session,
                refreshRevision: refreshRevision
            )
        case let .library(id):
            MacLibraryBrowseScreen(
                libraryId: id,
                home: home,
                session: session,
                refreshRevision: refreshRevision,
                onOpen: onOpen,
                onSwitchLibrary: { newId in
                    onReplaceTop(.library(newId))
                }
            )
        }
    }
}
