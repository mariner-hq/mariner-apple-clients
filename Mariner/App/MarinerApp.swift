import MarinerKit
import SwiftUI

@main
struct MarinerApp: App {
    @State private var session = SessionStore()
    @State private var theme = ThemeStore()
    @State private var language = LanguageStore()
    @AppStorage("mariner.easyReading") private var easyReading = false

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(theme)
                .environment(language)
                .environment(
                    \.layoutDirection,
                    language.current.direction == .rtl ? .rightToLeft : .leftToRight
                )
                .environment(
                    \.locale,
                    Locale(identifier: language.current.locale.rawValue)
                )
                .dynamicTypeSize(easyReading ? .xxLarge : .large)
                .preferredColorScheme(theme.current.colorScheme == "light" ? .light : .dark)
                .tint(MarinerPalette.accent)
                .id("\(theme.current.id)-\(language.current.locale.rawValue)")
        }
    }
}
