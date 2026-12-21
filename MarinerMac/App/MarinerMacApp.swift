import MarinerKit
import SwiftUI

@main
struct MarinerMacApp: App {
    @State private var model: MacAppModel
    @State private var settings: MacSettingsModel
    @AppStorage(MacAppStorageKeys.easyReading) private var easyReading = false

    init() {
        _ = ServerAddress.restoreLastAddress()
        let model = MacAppModel()
        let settings = MacSettingsModel(language: model.language)
        settings.bind(to: model.session.currentSession)
        let previousHandler = model.session.onSessionChange
        model.session.onSessionChange = { oldSession, nextSession in
            previousHandler?(oldSession, nextSession)
            settings.bind(to: nextSession)
        }
        _model = State(initialValue: model)
        _settings = State(initialValue: settings)
    }

    var body: some Scene {
        let locale = model.language.current.locale
        let strings = AppStrings.forLocale(locale)
        Window(MacWindowMetrics.title, id: MacWindowMetrics.libraryWindowID) {
            MacRootView()
                .modifier(
                    MacSceneChrome(
                        model: model,
                        settings: settings,
                        easyReading: easyReading
                    )
                )
                .frame(minWidth: MacWindowMetrics.minWidth, minHeight: MacWindowMetrics.minHeight)
        }
        .defaultSize(width: MacWindowMetrics.defaultWidth, height: MacWindowMetrics.defaultHeight)
        .windowResizability(.contentMinSize)
        .commands {
            MacAppCommands(strings: strings, locale: locale, easyReading: $easyReading)
        }

        Settings {
            MacSettingsView()
                .modifier(
                    MacSceneChrome(
                        model: model,
                        settings: settings,
                        easyReading: easyReading
                    )
                )
        }
    }
}

/// Shared environment and appearance chrome for the library window and the
/// native Settings scene, including locale direction, Easy Reading and theme
/// tokens so both surfaces mirror and scale the same way.
private struct MacSceneChrome: ViewModifier {
    let model: MacAppModel
    let settings: MacSettingsModel
    let easyReading: Bool

    func body(content: Content) -> some View {
        content
            .environment(model.session)
            .environment(model.theme)
            .environment(model.language)
            .environment(settings)
            .tint(MarinerPalette.accent)
            .environment(
                \.layoutDirection,
                model.language.current.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(
                \.locale,
                Locale(identifier: model.language.current.locale.rawValue)
            )
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: easyReading))
            .marinerThemeContext(model.theme.current)
            .preferredColorScheme(model.theme.current.colorScheme == "light" ? .light : .dark)
    }
}
