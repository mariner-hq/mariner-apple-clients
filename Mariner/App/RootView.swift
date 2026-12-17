import MarinerKit
import SwiftUI

/// Chooses the signed-out or signed-in surface and validates a restored
/// session once per launch.
struct RootView: View {
    @Environment(SessionStore.self) private var session

    var body: some View {
        Group {
            switch session.state {
            case .signedOut:
                LoginView()
            case let .signedIn(active):
                MainTabView(session: active)
            }
        }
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
    @State private var home = HomeStore()
    @State private var onboarding = OnboardingStore()

    private var navSet: String {
        if theme.resolvedTheme != nil {
            return theme.current.layout.navSet
        }
        return session.user.profile.kind == "kid" ? "kid" : "full"
    }

    var body: some View {
        TabView {
            HomeView(
                store: home,
                client: session.client,
                displayName: session.user.effectiveDisplayName
            )
            .tabItem { Label(strings.tabs.home, systemImage: "house.fill") }

            LibrariesView(store: home, client: session.client)
                .tabItem { Label(strings.tabs.libraries, systemImage: "rectangle.stack.fill") }

            if navSet == "full" {
                MoreView(client: session.client)
                    .tabItem { Label(strings.tabs.more, systemImage: "square.grid.2x2.fill") }
            } else {
                NavigationStack {
                    FavoritesView(client: session.client)
                        .marinerDestinations(client: session.client)
                }
                .tabItem { Label(strings.more.favorites, systemImage: "heart.fill") }
            }

            AccountView(session: session)
                .tabItem { Label(strings.tabs.account, systemImage: "person.crop.circle.fill") }
        }
        .tint(MarinerPalette.accent)
        .task {
            await home.load(client: session.client)
        }
        .task {
            await theme.load(client: session.client)
        }
        .task {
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
                store.handleUnauthorized()
            }
        }
    }
}
