import Foundation
import MarinerKit
import SwiftUI

@main
enum MarinerMacApp {
    @MainActor
    static func main() {
        #if DEBUG
        if MacHostedTestRunner.isActive {
            MacHostedTestApp.main()
            return
        }
        #endif
        MacProductionApp.main()
    }
}

#if DEBUG
/// Debug-only detection for the hosted XCTest runner. `xcodebuild test`
/// launches this app with `XCTestBundlePath` pointing at the injected xctest
/// bundle; normal launches never carry that variable. Release builds compile
/// the check out and always start the production app.
enum MacHostedTestRunner {
    static let isActive = ProcessInfo.processInfo.environment["XCTestBundlePath"]?
        .hasSuffix(".xctest") == true
    static let hostedWindowTitle = "MarinerMac Hosted Tests"
}
#endif

private struct MacProductionApp: App {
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
        let strings = AppStrings.forLocale(model.language.current.locale)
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
            MacAppCommands(strings: strings, easyReading: $easyReading)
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

#if DEBUG
/// Inert scene for the hosted test host: no app model, session validation,
/// downloads, defaults or menu commands are created or evaluated.
private struct MacHostedTestApp: App {
    var body: some Scene {
        Window(MacHostedTestRunner.hostedWindowTitle, id: MacWindowMetrics.libraryWindowID) {
            Rectangle()
                .fill(MarinerPalette.background)
                .accessibilityHidden(true)
        }
    }
}
#endif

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
