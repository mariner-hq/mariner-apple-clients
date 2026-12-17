import MarinerKit
import SwiftUI

@main
struct MarinerApp: App {
    @State private var session: SessionStore
    @State private var theme: ThemeStore
    @State private var language: LanguageStore
    @AppStorage("mariner.easyReading") private var easyReading = false

    init() {
        _ = ServerAddress.restoreLastAddress()
        let session = SessionStore()
        let theme = ThemeStore()
        let language = LanguageStore()
        ArtworkImageLoader.shared.setSession(session.currentSession?.id)
        session.onSessionChange = { _, next in
            theme.reset()
            language.resetToDevice()
            ArtworkImageLoader.shared.setSession(next?.id)
        }
        _session = State(initialValue: session)
        _theme = State(initialValue: theme)
        _language = State(initialValue: language)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(theme)
                .environment(language)
                .tint(MarinerPalette.accent)
                .modifier(MarinerTypeScaleModifier())
                .marinerThemeContext(theme.current)
                .environment(
                    \.layoutDirection,
                    language.current.direction == .rtl ? .rightToLeft : .leftToRight
                )
                .environment(
                    \.locale,
                    Locale(identifier: language.current.locale.rawValue)
                )
                .modifier(EasyReadingModifier(enabled: easyReading))
                .preferredColorScheme(theme.current.colorScheme == "light" ? .light : .dark)
        }
    }
}
