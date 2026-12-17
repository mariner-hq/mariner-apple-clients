import MarinerKit
import SwiftUI

@main
struct MarinerApp: App {
    @State private var session = SessionStore()
    @State private var theme = ThemeStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(theme)
                .preferredColorScheme(theme.current.colorScheme == "light" ? .light : .dark)
                .tint(MarinerPalette.accent)
                .id(theme.current.id)
        }
    }
}
