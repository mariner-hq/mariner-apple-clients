import MarinerKit
import SwiftUI

@main
struct MarinerApp: App {
    @State private var session: SessionStore
    @State private var theme = ThemeStore()
    @State private var language = LanguageStore()
    @AppStorage("mariner.easyReading") private var easyReading = false

    init() {
        _ = ServerAddress.restoreLastAddress()
        let session = SessionStore()
        ArtworkImageLoader.shared.setSession(session.currentSession?.id)
        session.onSessionChange = { _, next in
            ArtworkImageLoader.shared.setSession(next?.id)
        }
        _session = State(initialValue: session)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(theme)
                .environment(language)
                .marinerThemeContext(theme.current)
                .environment(
                    \.layoutDirection,
                    language.current.direction == .rtl ? .rightToLeft : .leftToRight
                )
                .environment(
                    \.locale,
                    Locale(identifier: language.current.locale.rawValue)
                )
                .modifier(MarinerTypeScaleModifier())
                .modifier(EasyReadingModifier(enabled: easyReading))
                .preferredColorScheme(theme.current.colorScheme == "light" ? .light : .dark)
                .tint(MarinerPalette.accent)
                .id("\(theme.current.id)-\(language.current.locale.rawValue)")
        }
    }
}
