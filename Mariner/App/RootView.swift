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
    @State private var home = HomeStore()

    var body: some View {
        TabView {
            HomeView(
                store: home,
                client: session.client,
                displayName: session.user.effectiveDisplayName
            )
            .tabItem { Label("Home", systemImage: "house.fill") }

            LibrariesView(store: home, client: session.client)
                .tabItem { Label("Libraries", systemImage: "rectangle.stack.fill") }

            AccountView(session: session)
                .tabItem { Label("Account", systemImage: "person.crop.circle.fill") }
        }
        .tint(MarinerPalette.accent)
        .task {
            await home.load(client: session.client)
        }
        .task {
            await theme.load(client: session.client)
        }
        .onChange(of: home.authExpired) { _, expired in
            if expired {
                store.handleUnauthorized()
            }
        }
    }
}
