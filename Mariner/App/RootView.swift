import MarinerKit
import SwiftUI

/// Chooses the signed-out or signed-in surface and validates a restored
/// session once per launch.
struct RootView: View {
    @Environment(SessionStore.self) private var session
    @Environment(ThemeStore.self) private var theme

    private var profileKind: String {
        if case let .signedIn(active) = session.state {
            return active.user.profile.kind
        }
        return "standard"
    }

    var body: some View {
        Group {
            switch session.state {
            case .signedOut:
                LoginView()
            case let .signedIn(active):
                if let downloads = session.downloads {
                    MainTabView(session: active, downloads: downloads)
                        .id(active.id)
                }
            }
        }
        .environment(
            \.marinerShowsRatingText,
            theme.shouldShowRatingText(profileKind: profileKind, snapshot: theme.current)
        )
        .background(MarinerPalette.background.ignoresSafeArea())
        .task {
            await session.validateRestoredSession()
        }
    }
}

/// Signed-in shell. Tabs coordinate their own stores; the Home feed is loaded
/// once and observed by Home and Libraries so cold-start is a single request.
struct MainTabView: View {
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @Environment(LanguageStore.self) private var language
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @MarinerStrings private var strings
    @State private var home = HomeStore()
    @State private var onboarding = OnboardingStore()
    @State private var activity = ActivityStore()
    @State private var devices = DevicesStore()
    @State private var partyDiscovery: PartyDiscoveryStore
    @State private var viewerEvents: ViewerEventCoordinator?
    @State private var player: PlayerSession
    @State private var sheetGate = LocalItemSheetGate()
    let downloads: DownloadsStore
    @AppStorage("mariner.selectedTab") private var selectedTab = 0

    init(session: SessionStore.Session, downloads: DownloadsStore) {
        self.session = session
        self.downloads = downloads
        _partyDiscovery = State(initialValue: PartyDiscoveryStore(client: session.client))
        _player = State(
            initialValue: PlayerSession(
                downloads: downloads,
                currentViewer: session.client.cacheNamespace
            )
        )
    }

    private var navSet: MarinerNavSet {
        theme.navigationSet(profileKind: session.user.profile.kind)
    }

    private var viewerEventsActive: Bool {
        scenePhase == .active && store.isCurrent(session.client)
    }

    private var shellPartyRefreshActive: Bool {
        viewerEventsActive
            && PartyDiscoveryPolicy.shellEligible(
                fullNavigation: navSet == .full,
                authExpired: partyDiscovery.authExpired,
                layoutReady: theme.isBootSettled
            )
    }

    var body: some View {
        ZStack {
            tabShell
                .sessionWarningInset(store.persistenceWarning)
                .allowsHitTesting(!player.isFullPlayerPresented)
                .accessibilityHidden(player.isFullPlayerPresented)
            if player.isFullPlayerPresented {
                PlayerView(
                    model: player.model,
                    client: session.client,
                    pip: player.pip,
                    onMinimize: { player.minimize() },
                    onClose: { player.close() }
                )
                .id(ObjectIdentifier(player.model))
                .transition(
                    layout.motion.allowsMotion && !reduceMotion ? .opacity : .identity
                )
                .zIndex(1)
            }
        }
        .environment(player)
        .environment(\.localItemSheetGate, sheetGate)
        .environment(
            \.localItemShellObstructed,
            player.isFullPlayerPresented
                || onboarding.shouldShowTour
                || sheetGate.isPresented
        )
        .animation(
            layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion),
            value: player.presentation
        )
        .tint(MarinerPalette.accent)
        .environment(\.viewerNavigation, navSet)
        .environment(home)
        .onReceive(NotificationCenter.default.publisher(for: .homeResumePreferenceDidChange)) { note in
            if let preference = note.object as? HomeResumePreference {
                home.applyResumePreference(preference, client: session.client)
            }
        }
        .environment(\.artworkRefresh, home.feedRevision)
        .environment(activity)
        .environment(devices)
        .environment(downloads)
        .modifier(FavoriteChanges(client: session.client))
        .environment(partyDiscovery)
        .task(id: viewerEventsActive) {
            guard viewerEventsActive else {
                viewerEvents?.stop()
                return
            }
            let themeStore = theme
            let profileKind = session.user.profile.kind
            let coordinator = viewerEvents ?? ViewerEventCoordinator(
                client: session.client,
                downloads: downloads,
                home: home,
                activity: activity,
                partyDiscovery: partyDiscovery,
                devices: devices,
                itemEnrichment: store.itemEnrichment,
                isPartyEligible: { [weak themeStore] in
                    guard let themeStore else { return false }
                    return PartyDiscoveryPolicy.shellEligible(
                        fullNavigation: themeStore.navigationSet(profileKind: profileKind) == .full,
                        authExpired: false,
                        layoutReady: themeStore.isBootSettled
                    )
                },
                refreshesPartyOnLifecycleResume: false,
                onUnauthorized: {
                    store.handleUnauthorized(for: session.client)
                }
            )
            viewerEvents = coordinator
            coordinator.start()
        }
        .onAppear {
            let activePlayer = player
            let activeSessionID = session.id
            store.onSessionTeardown = { [weak activePlayer] outgoing in
                guard outgoing.id == activeSessionID, let activePlayer else { return nil }
                return activePlayer.tearDown()
            }
        }
        .onDisappear {
            viewerEvents?.stop()
            onboarding.cancelCompletion()
            player.tearDown()
        }
        .task(id: shellPartyRefreshActive) {
            guard shellPartyRefreshActive,
                  PartyDiscoveryPolicy.shellOwnsForegroundRefresh(
                      fullNavigation: navSet == .full,
                      showsSpotlight: layout.hero.showsSpotlight,
                      selectedTab: selectedTab
                  )
            else { return }
            // Full-navigation foreground refresh for the shell indicator when
            // Home's monitor does not already own this activation. Restricted
            // profiles and auth-expired sessions never reach this task.
            await partyDiscovery.refreshForShellForeground(client: session.client)
        }
        .task(id: language.metadataRevision) {
            if store.isCurrent(session.client) {
                store.itemEnrichment?.invalidateCache(for: session.client)
            }
            await home.load(client: session.client, metadataRevision: language.metadataRevision)
        }
        .task {
            downloads.startMonitoring(client: session.client)
        }
        .task {
            guard store.isCurrent(session.client) else { return }
            await theme.load(client: session.client)
        }
        .task {
            guard store.isCurrent(session.client) else { return }
            await language.load(client: session.client)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await onboarding.loadIfNeeded(client: session.client)
        }
        .sheet(
            isPresented: Binding(
                get: { onboarding.shouldShowTour },
                set: { if !$0 { /* completion is driven by the tour buttons */ } }
            )
        ) {
            WelcomeTourView(
                onFinish: finishFirstRunTour,
                isSaving: onboarding.isSaving,
                saveFailed: onboarding.saveFailed,
                onSkip: {
                    guard store.isCurrent(session.client) else { return }
                    onboarding.skipFirstRun(client: session.client)
                }
            )
            .interactiveDismissDisabled()
        }
        .onChange(of: home.authExpired) { _, expired in
            if expired {
                store.handleUnauthorized(for: session.client)
            }
        }
        .onChange(of: downloads.authExpired, initial: true) { _, expired in
            if expired { store.handleUnauthorized(for: session.client) }
        }
        .onChange(of: onboarding.authExpired) { _, expired in
            if expired { store.handleUnauthorized(for: session.client) }
        }
        .onChange(of: activity.authExpired, initial: true) { _, expired in
            if expired { store.handleUnauthorized(for: session.client) }
        }
        .onChange(of: devices.authExpired, initial: true) { _, expired in
            if expired { store.handleUnauthorized(for: session.client) }
        }
        .onChange(of: partyDiscovery.authExpired, initial: true) { _, expired in
            if expired { store.handleUnauthorized(for: session.client) }
        }
        .onChange(of: player.model.authExpired) { _, expired in
            if expired {
                player.tearDown()
                store.handleUnauthorized(for: session.client)
            }
        }
        .onChange(of: player.model.finishShouldDismiss) { _, shouldDismiss in
            if shouldDismiss { player.close() }
        }
        .onChange(of: store.isCurrent(session.client)) { _, current in
            if !current { player.tearDown() }
        }
    }

    private func finishFirstRunTour() {
        guard store.isCurrent(session.client), onboarding.shouldShowTour else { return }
        onboarding.beginCompletion(client: session.client)
    }

    private var tabShell: some View {
        TabView(selection: $selectedTab) {
            MiniPlayerHost(player: player) {
                HomeView(
                    store: home,
                    client: session.client,
                    displayName: session.user.effectiveDisplayName
                )
            }
            .tabItem { Label(strings.tabs.home, systemImage: "house.fill") }
            .tag(0)

            MiniPlayerHost(player: player) {
                LibrariesView(store: home, client: session.client)
            }
            .tabItem { Label(strings.tabs.libraries, systemImage: "rectangle.stack.fill") }
            .tag(1)

            if navSet == .full {
                MiniPlayerHost(player: player) {
                    MoreView(client: session.client)
                }
                .tabItem { Label(strings.tabs.more, systemImage: "square.grid.2x2.fill") }
                .tag(2)
            } else {
                MiniPlayerHost(player: player) {
                    NavigationStack {
                        FavoritesView(client: session.client)
                            .marinerDestinations(client: session.client)
                            .toolbar {
                                ToolbarItemGroup(placement: .topBarLeading) {
                                    ShellSearchLink()
                                    PartyIndicatorView(client: session.client)
                                    ShellMenuView()
                                }
                                if OfflineDownloadsNavigationPolicy.allowsDownloads(
                                    for: navSet,
                                    hasLocalCopies: !downloads.localFiles.isEmpty
                                ) {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        NavigationLink(value: AppRoute.downloads) {
                                            Label(strings.more.downloads, systemImage: "arrow.down.circle")
                                                .frame(minWidth: 44, minHeight: 44)
                                        }
                                    }
                                }
                            }
                    }
                }
                .tabItem { Label(strings.more.favorites, systemImage: "heart.fill") }
                .tag(2)
            }

            MiniPlayerHost(player: player) {
                AccountView(session: session)
            }
            .tabItem { Label(strings.tabs.account, systemImage: "person.crop.circle.fill") }
            .tag(3)
        }
    }
}

/// Native search entry shared by top-level shell surfaces. Works in every
/// navigation set, including simple and kid profiles where More is absent.
struct ShellSearchLink: View {
    @MarinerStrings private var strings

    var body: some View {
        NavigationLink(value: AppRoute.search) {
            Label(strings.more.search, systemImage: "magnifyingglass")
                .labelStyle(.iconOnly)
                .font(MarinerTypography.iconHeadline)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(strings.more.search)
    }
}

/// Shell actions menu mirroring the Web top-bar profile menu: manual Help tour
/// replay and the Easy Reading quick toggle persisted through `@AppStorage`.
struct ShellMenuView: View {
    @MarinerStrings private var strings
    var showsSurface = false
    private let externalTourReplay: Binding<Bool>?
    @AppStorage("mariner.easyReading") private var easyReading = false
    @State private var internalTourReplay = false
    @State private var sheetOwner = UUID()
    @Environment(\.localItemSheetGate) private var sheetGate: LocalItemSheetGate?

    init(showsSurface: Bool = false, tourReplayPresented: Binding<Bool>? = nil) {
        self.showsSurface = showsSurface
        externalTourReplay = tourReplayPresented
    }

    private var tourReplayBinding: Binding<Bool> {
        externalTourReplay ?? $internalTourReplay
    }

    var body: some View {
        let replayBinding = tourReplayBinding
        Menu {
            Button {
                replayBinding.wrappedValue = true
            } label: {
                Label(strings.account.help, systemImage: "compass")
            }
            Toggle(isOn: $easyReading) {
                Label(strings.meta.easyReading, systemImage: "textformat.size")
            }
        } label: {
            Label(strings.more.shellMenu, systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .font(MarinerTypography.iconHeadline)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(minWidth: 44, minHeight: 44)
                .background {
                    if showsSurface {
                        Circle().fill(MarinerPalette.surfaceContainer)
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityLabel(strings.more.shellMenu)
        .sheet(isPresented: replayBinding) {
            WelcomeTourView(onFinish: { replayBinding.wrappedValue = false })
        }
        .onAppear {
            sheetGate?.setPresented(replayBinding.wrappedValue, owner: sheetOwner)
        }
        .onChange(of: replayBinding.wrappedValue) { _, presented in
            sheetGate?.setPresented(presented, owner: sheetOwner)
        }
        .onDisappear {
            sheetGate?.setPresented(false, owner: sheetOwner)
        }
    }
}

/// Shared shell party indicator. Hidden until the account-bound discovery
/// store reports active rooms; opening the sheet refreshes that same store
/// without adding another polling loop. Rows push the room lobby.
struct PartyIndicatorView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    var showsSurface = false
    private let externalRoomsPresented: Binding<Bool>?
    @Environment(PartyDiscoveryStore.self) private var discovery
    @Environment(\.localItemSheetGate) private var sheetGate: LocalItemSheetGate?
    @State private var internalRoomsPresented = false
    @State private var sheetOwner = UUID()

    init(
        client: MarinerClient,
        showsSurface: Bool = false,
        roomsPresented: Binding<Bool>? = nil
    ) {
        self.client = client
        self.showsSurface = showsSurface
        externalRoomsPresented = roomsPresented
    }

    private var roomsBinding: Binding<Bool> {
        externalRoomsPresented ?? $internalRoomsPresented
    }

    var body: some View {
        let binding = roomsBinding
        if !discovery.activeRooms.isEmpty {
            Button {
                binding.wrappedValue = true
            } label: {
                indicatorLabel
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.party.partyActiveLabel)
            .accessibilityValue(
                discovery.activeLiveCount > 0
                    ? strings.partyActiveLiveCount(discovery.activeLiveCount)
                    : ""
            )
            .sheet(isPresented: binding) {
                roomSheet
            }
            .onAppear {
                sheetGate?.setPresented(binding.wrappedValue, owner: sheetOwner)
            }
            .onChange(of: binding.wrappedValue) { _, presented in
                sheetGate?.setPresented(presented, owner: sheetOwner)
            }
            .onDisappear {
                sheetGate?.setPresented(false, owner: sheetOwner)
            }
        }
    }

    private var indicatorLabel: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: "party.popper.fill")
                .font(MarinerTypography.iconHeadline)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(minWidth: 44, minHeight: 44)
                .background {
                    if showsSurface {
                        Circle().fill(MarinerPalette.surfaceContainer)
                    }
                }
            if discovery.activeLiveCount > 0 {
                Text("\(discovery.activeLiveCount)")
                    .font(MarinerTypography.caption2)
                    .fontWeight(.bold)
                    .foregroundStyle(MarinerPalette.onPrimary)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(MarinerPalette.accent))
                    .offset(x: 4, y: -2)
                    .accessibilityHidden(true)
            }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }

    private var roomSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: MarinerSpacing.md) {
                    if discovery.activeRooms.isEmpty {
                        emptyOrLoadingContent
                    } else {
                        ForEach(discovery.activeRooms) { room in
                            NavigationLink(value: AppRoute.party(id: room.id)) {
                                PartyIndicatorRow(room: room, client: client)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(roomAccessibilityLabel(room))
                        }
                    }
                }
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.vertical, MarinerSpacing.sm)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.party.partyActiveLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.common.close) { roomsBinding.wrappedValue = false }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel(strings.common.close)
                }
            }
            .marinerDestinations(client: client)
            .task { await discovery.refresh(client: client) }
        }
    }

    @ViewBuilder
    private var emptyOrLoadingContent: some View {
        if discovery.isRefreshing || !discovery.hasLoaded {
            LoadingStateView(label: strings.common.loading)
                .frame(maxWidth: .infinity)
                .padding(.top, MarinerSpacing.xxl)
        } else if let error = discovery.errorMessage {
            MarinerMessageView(
                title: strings.party.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await discovery.refresh(client: client) } }
            )
        } else {
            MarinerMessageView(
                title: strings.party.emptyTitle,
                message: strings.party.emptyMessage
            )
        }
    }

    private func roomAccessibilityLabel(_ room: PartySummary) -> String {
        let status = room.isLive ? strings.party.live : strings.party.lobby
        return "\(room.itemTitle), \(status), \(strings.partyWatching(room.seatCount))"
    }
}

private struct PartyIndicatorRow: View {
    @MarinerStrings private var strings
    let room: PartySummary
    let client: MarinerClient

    var body: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.md) {
            RemoteImage(path: room.posterUrl, client: client)
                .frame(width: 48, height: 72)
                .modifier(ArtworkFrame())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                Text(room.itemTitle)
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: MarinerSpacing.sm) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(room.isLive ? MarinerPalette.accent : MarinerPalette.textMuted)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(room.isLive ? strings.party.live : strings.party.lobby)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(room.isLive ? MarinerPalette.accent : MarinerPalette.textMuted)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "person.2.fill")
                            .font(MarinerTypography.caption)
                            .accessibilityHidden(true)
                        Text(strings.partyWatching(room.seatCount))
                            .font(MarinerTypography.caption)
                    }
                    .foregroundStyle(MarinerPalette.textMuted)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, MarinerSpacing.md)
        .padding(.vertical, MarinerSpacing.sm)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}

extension EnvironmentValues {
    @Entry var viewerNavigation: MarinerNavSet = .full
}
