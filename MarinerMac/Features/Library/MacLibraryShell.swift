import AppKit
import MarinerKit
import SwiftUI

/// Signed-in macOS shell: a native resizable, collapsible sidebar around a
/// detail navigation stack. The split is an RTL-aware `HStack` so the sidebar
/// mirrors to the trailing edge in Arabic without recreating native split view
/// controllers during a live language change. The shell owns the shared Home,
/// Activity, party-discovery and account-device stores so the viewer event
/// coordinator and mounted screens share one account-scoped source of truth,
/// uses the account-scoped SessionStore downloads store, and keeps navigation
/// state stable across server theme, locale, RTL and Easy Reading changes.
struct MacLibraryShell: View {
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ThemeStore.self) private var theme
    @Environment(LanguageStore.self) private var language
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.macPlay) private var inheritedPlay
    @Environment(\.macPlayOnline) private var inheritedPlayOnline
    @Environment(\.macPlayOffline) private var inheritedPlayOffline
    @Environment(\.macPlayerPresented) private var macPlayerPresented
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @MarinerStrings private var strings
    @State private var home = HomeStore()
    @State private var activity = ActivityStore()
    @State private var devices = DevicesStore()
    @State private var search = MacSearchState()
    @State private var navigation = MacLibraryNavigationState()
    @State private var onboarding = MacOnboardingModel()
    @State private var sidebarWidth: CGFloat = MacLibraryLayout.sidebarIdealWidth
    @State private var isSidebarVisible = true
    @State private var refreshRevisions = MacLibraryRefreshRevisions()
    @State private var isSearchPresented = false
    @State private var pendingSearchTarget: MacMediaTarget?
    @State private var downloadRequest: MacDownloadRequest?
    @State private var partyDiscovery: PartyDiscoveryStore
    @State private var partyRoute: MacPartyRoute
    @State private var sheetGate = MacShellSheetGate()
    @State private var viewerEvents: ViewerEventCoordinator?
    private let viewerEventConfiguration: MacViewerEventConfiguration

    init(
        session: SessionStore.Session,
        partyRoute: MacPartyRoute? = nil,
        viewerEventConfiguration: MacViewerEventConfiguration = MacViewerEventConfiguration(),
        onWillPresentLive: (@MainActor () -> Void)? = nil
    ) {
        self.session = session
        self.viewerEventConfiguration = viewerEventConfiguration
        _partyDiscovery = State(initialValue: PartyDiscoveryStore(client: session.client))
        let resolvedPartyRoute = partyRoute ?? MacPartyRoute()
        if let onWillPresentLive {
            resolvedPartyRoute.onWillPresentLive = onWillPresentLive
        }
        _partyRoute = State(initialValue: resolvedPartyRoute)
    }

    /// One viewer stream per foreground session: stopped while backgrounded,
    /// signed out, or before the account downloads store exists. Navigation,
    /// sheet, player and party changes keep the same foreground stream.
    private var viewerEventsActive: Bool {
        scenePhase == .active
            && sessionStore.isCurrent(session.client)
            && sessionStore.downloads != nil
    }

    private var partyEnabled: Bool {
        MacLibraryNavigationPolicy.allowsLiveParty(for: navSet)
    }

    private var livePartyId: String? {
        guard partyEnabled else { return nil }
        return MacPartyPresentationPolicy.livePartyId(
            route: partyRoute,
            isCurrentSession: sessionStore.isCurrent(session.client)
        )
    }

    private var partyBlocksSoloPlayback: Bool {
        partyEnabled && MacPartyPresentationPolicy.blocksSoloPlayback(route: partyRoute)
    }

    private var macOpenPartyHandler: MacPartyOpenAction? {
        { id in
            openParty(id)
        }
    }

    private func allowsSoloPlayback(_ gate: MacShellSheetGate) -> Bool {
        gate.allowsPlayback(
            isCurrentSession: sessionStore.isCurrent(session.client),
            partyBlocksSoloPlayback: partyBlocksSoloPlayback
        )
    }

    private var gatedPlay: MacPlayAction? {
        guard let inheritedPlay else { return nil }
        let gate = sheetGate
        return { item in
            guard allowsSoloPlayback(gate) else { return }
            inheritedPlay(item)
        }
    }

    private var gatedPlayOnline: MacPlayAction? {
        guard let inheritedPlayOnline else { return nil }
        let gate = sheetGate
        return { item in
            guard allowsSoloPlayback(gate) else { return }
            inheritedPlayOnline(item)
        }
    }

    private var gatedPlayOffline: MacPlayOfflineAction? {
        guard let inheritedPlayOffline else { return nil }
        let gate = sheetGate
        return { itemId, downloadID in
            guard allowsSoloPlayback(gate) else { return }
            inheritedPlayOffline(itemId, downloadID)
        }
    }

    private var navSet: MarinerNavSet {
        theme.navigationSet(profileKind: session.user.profile.kind)
    }

    private var downloads: DownloadsStore? {
        sessionStore.downloads
    }

    private var hasLocalDownloads: Bool {
        guard let downloads else { return false }
        return !downloads.localFiles.isEmpty
    }

    private var destinations: [MacLibraryDestination] {
        MacLibraryNavigationPolicy.primaryDestinations(
            for: navSet,
            hasLocalDownloads: hasLocalDownloads
        )
    }

    private var allowedDestinations: [MacLibraryDestination] {
        MacLibraryNavigationPolicy.allowedDestinations(
            for: navSet,
            hasLocalDownloads: hasLocalDownloads
        )
    }

    private var downloadsAuthExpired: Bool {
        downloads?.authExpired ?? false
    }

    private var pathBinding: Binding<[MacMediaTarget]> {
        Binding(
            get: { navigation.path },
            set: { newPath in
                let allowed = newPath.filter {
                    MacDiscoveryPolicy.allows($0, for: navSet)
                }
                navigation.setPath(allowed)
            }
        )
    }

    private var accessibleVideoLibraries: [MediaLibrary] {
        if case let .loaded(feed) = home.state {
            return feed.videoLibraries
        }
        return []
    }

    private var commandAvailability: MacCommandAvailability {
        MacCommandAvailability(
            isSignedIn: sessionStore.isCurrent(session.client),
            isPlayerPresented: macPlayerPresented || partyBlocksSoloPlayback,
            hasActiveSheet: sheetGate.isSheetPresented
        )
    }

    private var allowsLibraryCommandAction: Bool {
        sessionStore.isCurrent(session.client)
            && !macPlayerPresented
            && !partyBlocksSoloPlayback
            && !sheetGate.isSheetPresented
    }

    private var commandActions: MacLibraryCommandActions? {
        guard commandAvailability.allowsLibraryCommands else { return nil }
        let allowed = Set(allowedDestinations)
        return MacLibraryCommandActions(
            availableDestinations: allowed,
            isSidebarVisible: isSidebarVisible,
            selectDestination: { destination in
                guard allowed.contains(destination), allowsLibraryCommandAction else { return }
                self.selectDestination(destination)
            },
            openSearch: presentSearch,
            refresh: {
                guard allowsLibraryCommandAction else { return }
                refreshActiveSurface()
            },
            openTour: {
                guard allowsLibraryCommandAction else { return }
                onboarding.presentReplay()
            },
            toggleSidebar: {
                guard allowsLibraryCommandAction else { return }
                toggleSidebar()
            }
        )
    }

    private var onboardingSheetBinding: Binding<MacOnboardingPresentation?> {
        Binding(
            get: { onboarding.presentation },
            set: { next in
                if next == nil {
                    onboarding.dismissPresented()
                }
            }
        )
    }

    var body: some View {
        ZStack {
            shellWithDownloads
                .sessionWarningInset(sessionStore.persistenceWarning)
                .disabled(livePartyId != nil)
                .allowsHitTesting(livePartyId == nil)
                .opacity(livePartyId == nil ? 1 : 0)
                .accessibilityHidden(livePartyId != nil)
                .environment(\.macDownload, macDownloadHandler)
                .focusedSceneValue(\.macLibraryCommands, commandActions)
            if let livePartyId {
                MacPartyLivePlayerView(
                    partyId: livePartyId,
                    session: session,
                    onClose: { partyRoute.closeLive() }
                )
                .id(livePartyId)
                .zIndex(1)
            }
        }
        .modifier(FavoriteChanges(client: session.client))
        .environment(partyDiscovery)
        .environment(devices)
        .environment(\.macPartyEnabled, partyEnabled)
        .environment(\.macOpenParty, macOpenPartyHandler)
        .environment(\.macPlay, gatedPlay)
        .environment(\.macPlayOnline, gatedPlayOnline)
        .environment(\.macPlayOffline, gatedPlayOffline)
        .environment(\.macSheetPresented, sheetGate.isSheetPresented)
        .environment(\.macDownload, macDownloadHandler)
        .task(id: viewerEventsActive) {
            guard viewerEventsActive else {
                viewerEvents?.stop()
                return
            }
            guard let downloads = sessionStore.downloads,
                  sessionStore.isCurrent(session.client)
            else { return }
            let coordinator = viewerEvents ?? MacViewerEvents.makeCoordinator(
                client: session.client,
                downloads: downloads,
                home: home,
                activity: activity,
                partyDiscovery: partyDiscovery,
                devices: devices,
                theme: theme,
                profileKind: session.user.profile.kind,
                sessionStore: sessionStore,
                configuration: viewerEventConfiguration
            )
            viewerEvents = coordinator
            coordinator.start()
        }
        .onDisappear {
            viewerEvents?.stop()
        }
    }

    @ViewBuilder
    private var shellWithDownloads: some View {
        if let downloads {
            shellContent
                .environment(downloads)
        } else {
            shellContent
        }
    }

    private var shellContent: some View {
        HStack(spacing: 0) {
            sidebarColumn
            sidebarDivider
            detailColumn
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MarinerPalette.background)
        .task(id: language.metadataRevision) {
            await MacLibraryHomeFeed.load(
                home: home,
                sessionStore: sessionStore,
                client: session.client,
                metadataRevision: language.metadataRevision
            )
        }
        .task(id: navSet) {
            await prepareDownloads(for: navSet)
        }
        .task(id: session.id) {
            await onboarding.loadIfNeeded(session: session, sessionStore: sessionStore)
        }
        .onChange(of: onboarding.authExpired) { _, expired in
            if expired { handleUnauthorized() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification)) { _ in
            sheetGate.beginAttachedSheet()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in
            sheetGate.endAttachedSheet()
        }
        .onChange(of: [isSearchPresented, downloadRequest != nil, onboarding.presentation != nil]) { _, flags in
            sheetGate.updatePending(search: flags[0], downloadOptions: flags[1], onboarding: flags[2])
        }
        .onReceive(NotificationCenter.default.publisher(for: .homeResumePreferenceDidChange)) { note in
            if let preference = note.object as? HomeResumePreference {
                home.applyResumePreference(preference, client: session.client)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .homeFeedDidChange)) { notification in
            guard MacHomeFeedRefreshScope.matches(notification.object, client: session.client) else {
                return
            }
            refreshHomeFeed()
        }
        .onChange(of: home.authExpired) { _, expired in
            if expired { handleUnauthorized() }
        }
        .onChange(of: partyDiscovery.authExpired, initial: true) { _, expired in
            if expired { handleUnauthorized() }
        }
        .onChange(of: downloadsAuthExpired, initial: true) { _, expired in
            guard expired, let downloads else { return }
            MacDownloadsAuthorization.routeExpiredSession(
                downloads: downloads,
                sessionStore: sessionStore,
                client: session.client
            )
        }
        .onChange(of: navSet) { _, newValue in
            navigation.normalize(
                for: MacLibraryNavigationPolicy.allowedDestinations(
                    for: newValue,
                    hasLocalDownloads: hasLocalDownloads
                ),
                navSet: newValue
            )
            if newValue != .full {
                partyRoute.reset()
            } else if navigation.selection != .parties {
                partyRoute.closeLobby()
            }
            search.restrictScopes(to: MacDiscoveryPolicy.searchScopes(for: newValue))
        }
        .onChange(of: hasLocalDownloads) { _, _ in
            navigation.normalize(for: allowedDestinations, navSet: navSet)
        }
        .sheet(isPresented: $isSearchPresented, onDismiss: openPendingSearchTarget) {
            MacSearchView(
                home: home,
                session: session,
                search: search,
                allowedScopes: MacDiscoveryPolicy.searchScopes(for: navSet),
                canOpenPeople: MacDiscoveryPolicy.isDiscoveryAvailable(for: navSet),
                onOpen: { target in
                    guard MacDiscoveryPolicy.allows(target, for: navSet) else { return }
                    pendingSearchTarget = target
                    isSearchPresented = false
                }
            )
            .environment(sessionStore)
        }
        .sheet(item: $downloadRequest) { request in
            downloadOptionsSheet(for: request)
        }
        .sheet(item: onboardingSheetBinding) { mode in
            MacOnboardingSheet(
                mode: mode,
                model: onboarding,
                session: session
            )
            .environment(sessionStore)
        }
    }

    private var sidebarColumn: some View {
        ZStack {
            if isSidebarVisible {
                MacLibrarySidebar(
                    session: session,
                    selection: navigation.selection,
                    destinations: destinations,
                    onSelect: { destination in
                        selectDestination(destination)
                    }
                )
            }
        }
        .frame(width: isSidebarVisible ? sidebarWidth : 0)
        .frame(maxHeight: .infinity)
        .clipped()
    }

    private var sidebarDivider: some View {
        ZStack {
            if isSidebarVisible {
                MacLibrarySidebarDivider(
                    width: $sidebarWidth,
                    isSidebarVisible: isSidebarVisible,
                    onCollapse: { setSidebarVisible(false) },
                    onToggle: { toggleSidebar() }
                )
            }
        }
        .frame(width: isSidebarVisible ? MacLibraryLayout.sidebarDividerWidth : 0)
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var destinationRoot: some View {
        switch navigation.selection {
        case .home:
            MacLibraryHomeDestination(
                home: home,
                session: session,
                isVisible: navigation.selection == .home
                    && navigation.path.isEmpty
                    && livePartyId == nil,
                fullNavigation: partyEnabled,
                navigationSet: navSet,
                onOpen: { target in open(target) },
                onOpenDownloads: homeDownloadsNavigationAction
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
                refreshRevision: refreshRevisions.root,
                onOpen: { target in open(target) }
            )
        case .tv:
            MacBrowseStoreView(
                surface: .section(.tv),
                client: session.client,
                session: session,
                refreshRevision: refreshRevisions.root,
                onOpen: { target in open(target) }
            )
        case .favorites:
            MacFavoritesView(
                session: session,
                refreshRevision: refreshRevisions.root,
                onOpen: { target in open(target) },
                onBrowseLibraries: { navigation.select(.libraries) }
            )
        case .downloads:
            if let downloads {
                MacDownloadsView(
                    session: session,
                    downloads: downloads,
                    refreshRevision: refreshRevisions.root,
                    home: home
                )
            } else {
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.downloads.couldNotLoad,
                        message: strings.downloads.downloadsFailed
                    )
                }
            }
        case .collections:
            MacCollectionsView(
                home: home,
                session: session,
                refreshRevision: refreshRevisions.root,
                onOpen: { target in open(target) }
            )
        case .genres:
            MacGenresView(
                session: session,
                refreshRevision: refreshRevisions.root
            )
        case .people:
            MacPeopleView(
                session: session,
                refreshRevision: refreshRevisions.root
            )
        case .activity:
            MacActivityView(
                store: activity,
                session: session,
                refreshRevision: refreshRevisions.root
            )
        case .parties:
            MacPartyHubView(
                session: session,
                route: partyRoute,
                refreshRevision: refreshRevisions.root
            )
        case .account:
            MacLibraryAccountDestination(
                session: session,
                refreshRevision: refreshRevisions.root
            )
        }
    }

    private var detailColumn: some View {
        NavigationStack(path: pathBinding) {
            destinationRoot
                .navigationBarBackButtonHidden(true)
                .navigationDestination(for: MacMediaTarget.self) { target in
                    Group {
                        if MacDiscoveryPolicy.allows(target, for: navSet) {
                            MacLibraryRouteView(
                                target: target,
                                home: home,
                                session: session,
                                refreshRevision: refreshRevisions.detail,
                                onOpen: { next in open(next) },
                                onReplaceTop: { replacement in
                                    navigation.replaceTop(with: replacement)
                                }
                            )
                        } else {
                            MacLibraryMessageView(
                                title: strings.search.noResultsTitle,
                                message: strings.search.noResultsMessage
                            )
                        }
                    }
                    .navigationBarBackButtonHidden(true)
                }
        }
        .id(navigation.selection)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MarinerPalette.background)
        .environment(\.macBrowseLibraries, accessibleVideoLibraries)
        .toolbar {
            ToolbarItemGroup(placement: MacToolbarLayoutPolicy.placement(
                for: .navigation,
                layoutDirection: layoutDirection
            )) {
                navigationToolbarButtons
            }
            ToolbarItemGroup(placement: MacToolbarLayoutPolicy.placement(
                for: .primaryAction,
                layoutDirection: layoutDirection
            )) {
                if MacToolbarLayoutPolicy.reversesOrder(layoutDirection: layoutDirection) {
                    refreshToolbarButton
                    searchToolbarButton
                } else {
                    searchToolbarButton
                    refreshToolbarButton
                }
            }
        }
    }

    @ViewBuilder
    private var navigationToolbarButtons: some View {
        if MacToolbarLayoutPolicy.reversesOrder(layoutDirection: layoutDirection) {
            sidebarToggleToolbarButton
            backToolbarButton
        } else {
            backToolbarButton
            sidebarToggleToolbarButton
        }
    }

    @ViewBuilder
    private var backToolbarButton: some View {
        if !navigation.path.isEmpty {
            let title = strings.tour.back
            Button(action: goBack) {
                Label(title, systemImage: "chevron.backward")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44, alignment: .center)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(title)
            .help(title)
            .keyboardShortcut("[", modifiers: .command)
        }
    }

    private var sidebarToggleToolbarButton: some View {
        let title = isSidebarVisible
            ? strings.tabs.hideSidebar
            : strings.tabs.showSidebar
        return Button(action: toggleSidebar) {
            Label(
                title,
                systemImage: layoutDirection == .rightToLeft ? "sidebar.right" : "sidebar.left"
            )
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44, alignment: .center)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .help(title)
    }

    private var searchToolbarButton: some View {
        Button {
            presentSearch()
        } label: {
            Label(strings.more.search, systemImage: "magnifyingglass")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44, alignment: .center)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(strings.more.search)
        .help(strings.more.search)
    }

    private var refreshToolbarButton: some View {
        Button {
            refreshActiveSurface()
        } label: {
            Label(strings.common.refresh, systemImage: "arrow.clockwise")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44, alignment: .center)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(strings.common.refresh)
        .help(strings.common.refresh)
    }

    private var macDownloadHandler: (@MainActor @Sendable (MediaItem) -> Void)? {
        { item in
            presentDownloadOptions(for: item)
        }
    }

    @ViewBuilder
    private func downloadOptionsSheet(for request: MacDownloadRequest) -> some View {
        if let downloads {
            MacDownloadOptionsView(
                item: request.item,
                session: session,
                downloads: downloads,
                onViewDownloads: downloadsNavigationAction
            )
        } else {
            MacLibraryMessageView(
                title: strings.downloads.couldNotLoad,
                message: strings.downloads.downloadsFailed
            )
            .frame(minWidth: 420, minHeight: 260)
            .background(MarinerPalette.background)
        }
    }

    private var downloadsNavigationAction: (() -> Void)? {
        guard allowedDestinations.contains(.downloads) else { return nil }
        return {
            downloadRequest = nil
            selectDestination(.downloads, revealRoot: true)
        }
    }

    private var homeDownloadsNavigationAction: (() -> Void)? {
        guard sessionStore.isCurrent(session.client),
              allowedDestinations.contains(.downloads) else { return nil }
        return { selectDestination(.downloads, revealRoot: true) }
    }

    private func presentDownloadOptions(for item: MediaItem) {
        guard sessionStore.isCurrent(session.client),
              sessionStore.downloads != nil,
              MacDownloadRequestPolicy.isEligible(item)
        else { return }
        downloadRequest = MacDownloadRequest(item: item)
        sheetGate.setDownloadOptionsPresented(true)
    }

    private func prepareDownloads(for navSet: MarinerNavSet) async {
        guard sessionStore.isCurrent(session.client),
              let downloads = sessionStore.downloads
        else { return }
        // Every navigation set keeps the session-owned REST monitor as the
        // bounded fallback for servers without viewer events; the foreground
        // viewer coordinator adds event-driven refreshes without replacing it.
        // Simple and kid profiles also await restoration before the sidebar
        // decides whether to expose Downloads for validated copies.
        if navSet != .full {
            await downloads.restoreLocalCopies()
        }
        downloads.startMonitoring(client: session.client)
    }

    private func open(_ target: MacMediaTarget) {
        guard MacDiscoveryPolicy.allows(target, for: navSet) else { return }
        navigation.open(target)
    }

    private func openParty(_ id: String) {
        guard partyEnabled, sessionStore.isCurrent(session.client),
              !partyBlocksSoloPlayback
        else { return }
        partyRoute.closeLobby()
        navigation.selectRoot(.parties)
        partyRoute.openLobby(id)
    }

    private func selectDestination(
        _ destination: MacLibraryDestination,
        revealRoot: Bool = false
    ) {
        if MacLibraryNavigationPolicy.closesPartyLobby(selecting: destination) {
            partyRoute.closeLobby()
        }
        if revealRoot {
            navigation.selectRoot(destination)
        } else {
            navigation.select(destination)
        }
    }

    private func openPendingSearchTarget() {
        guard let target = pendingSearchTarget else { return }
        pendingSearchTarget = nil
        guard MacDiscoveryPolicy.allows(target, for: navSet) else { return }
        open(target)
    }

    private func presentSearch() {
        guard !macPlayerPresented,
              !partyBlocksSoloPlayback,
              sessionStore.isCurrent(session.client),
              !sheetGate.isSheetPresented
        else { return }
        isSearchPresented = true
        sheetGate.setSearchPresented(true)
    }

    private func refreshActiveSurface() {
        guard sessionStore.isCurrent(session.client) else { return }
        refreshRevisions.refresh(pathIsEmpty: navigation.path.isEmpty)
        refreshHomeFeed()
    }

    private func refreshHomeFeed() {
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

    private func goBack() {
        guard !navigation.path.isEmpty else { return }
        navigation.setPath(Array(navigation.path.dropLast()))
    }

    private func toggleSidebar() {
        setSidebarVisible(!isSidebarVisible)
    }

    private func setSidebarVisible(_ visible: Bool) {
        guard isSidebarVisible != visible else { return }
        if reduceMotion {
            isSidebarVisible = visible
        } else {
            withAnimation(.easeOut(duration: 0.18)) {
                isSidebarVisible = visible
            }
        }
    }
}
