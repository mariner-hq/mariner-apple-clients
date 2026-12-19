import MarinerKit
import SwiftUI

/// Chooses the signed-out or signed-in surface and validates a restored
/// session once per launch.
struct RootView: View {
    @MarinerStrings private var strings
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
                    .safeAreaInset(edge: .bottom) {
                        if session.offlineRemovalFailed {
                            Button(action: session.retryOfflineRemoval) {
                                Label(
                                    "\(strings.more.downloads): \(strings.downloads.retry) (\(strings.downloads.delete))",
                                    systemImage: "exclamationmark.triangle"
                                )
                                .frame(minHeight: 44)
                            }
                        }
                    }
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
    @MarinerStrings private var strings
    @State private var home = HomeStore()
    @State private var onboarding = OnboardingStore()
    @State private var activity = ActivityStore()
    @State private var devices = DevicesStore()
    @State private var partyDiscovery: PartyDiscoveryStore
    @State private var viewerEvents: ViewerEventCoordinator?
    let downloads: DownloadsStore
    @AppStorage("mariner.selectedTab") private var selectedTab = 0

    init(session: SessionStore.Session, downloads: DownloadsStore) {
        self.session = session
        self.downloads = downloads
        _partyDiscovery = State(initialValue: PartyDiscoveryStore(client: session.client))
    }

    private var navSet: MarinerNavSet {
        theme.navigationSet(profileKind: session.user.profile.kind)
    }

    private var viewerEventsActive: Bool {
        scenePhase == .active && store.isCurrent(session.client)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView(
                store: home,
                client: session.client,
                displayName: session.user.effectiveDisplayName
            )
            .tabItem { Label(strings.tabs.home, systemImage: "house.fill") }
            .tag(0)

            LibrariesView(store: home, client: session.client)
                .tabItem { Label(strings.tabs.libraries, systemImage: "rectangle.stack.fill") }
                .tag(1)

            if navSet == .full {
                MoreView(client: session.client)
                    .tabItem { Label(strings.tabs.more, systemImage: "square.grid.2x2.fill") }
                    .tag(2)
            } else {
                NavigationStack {
                    FavoritesView(client: session.client)
                        .marinerDestinations(client: session.client)
                        .toolbar {
                            if !downloads.localFiles.isEmpty {
                                NavigationLink(value: AppRoute.downloads) {
                                    Label(strings.more.downloads, systemImage: "arrow.down.circle")
                                        .frame(minWidth: 44, minHeight: 44)
                                }
                            }
                        }
                }
                .tabItem { Label(strings.more.favorites, systemImage: "heart.fill") }
                .tag(2)
            }

            AccountView(session: session)
                .tabItem { Label(strings.tabs.account, systemImage: "person.crop.circle.fill") }
                .tag(3)
        }
        .tint(MarinerPalette.accent)
        .environment(\.viewerNavigation, navSet)
        .environment(home)
        .environment(activity)
        .environment(devices)
        .environment(downloads)
        .environment(partyDiscovery)
        .task(id: viewerEventsActive) {
            guard viewerEventsActive else {
                viewerEvents?.stop()
                return
            }
            let coordinator = viewerEvents ?? ViewerEventCoordinator(
                client: session.client,
                downloads: downloads,
                home: home,
                activity: activity,
                partyDiscovery: partyDiscovery,
                devices: devices,
                isPartyEligible: {
                    navSet == .full && theme.layout.hero.showsSpotlight
                },
                onUnauthorized: {
                    store.handleUnauthorized(for: session.client)
                }
            )
            viewerEvents = coordinator
            coordinator.start()
        }
        .onDisappear {
            viewerEvents?.stop()
        }
        .task {
            await home.load(client: session.client)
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
        .task {
            await onboarding.load(client: session.client)
        }
        .sheet(
            isPresented: Binding(
                get: { onboarding.shouldShowTour },
                set: { if !$0 { /* completion is driven by the tour buttons */ } }
            )
        ) {
            WelcomeTourView {
                Task { await onboarding.complete(client: session.client) }
            }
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
    }
}

extension EnvironmentValues {
    @Entry var viewerNavigation: MarinerNavSet = .full
}
