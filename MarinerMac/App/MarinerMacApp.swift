import MarinerKit
import SwiftUI

@main
struct MarinerMacApp: App {
    @State private var model: MacAppModel
    @State private var settings: MacSettingsModel

    init() {
        let model: MacAppModel
        #if DEBUG
        if MacHostedTestIsolation.isActive {
            model = MacHostedTestIsolation.makeHostAppLaunch().model
        } else {
            _ = ServerAddress.restoreLastAddress()
            model = MacAppModel()
        }
        #else
        _ = ServerAddress.restoreLastAddress()
        model = MacAppModel()
        #endif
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
        Window(MacWindowMetrics.title, id: MacWindowMetrics.libraryWindowID) {
            #if DEBUG
            if MacHostedTestIsolation.isActive {
                MacHostedTestHostView()
            } else {
                MacLibraryWindowContent(model: model, settings: settings)
            }
            #else
            MacLibraryWindowContent(model: model, settings: settings)
            #endif
        }
        .defaultSize(width: MacWindowMetrics.defaultWidth, height: MacWindowMetrics.defaultHeight)
        .windowResizability(.contentMinSize)
        .commands {
            #if DEBUG
            if MacHostedTestIsolation.isActive {
                EmptyCommands()
            } else {
                MacLibraryCommands(
                    strings: AppStrings.forLocale(model.language.current.locale)
                )
            }
            #else
            MacLibraryCommands(
                strings: AppStrings.forLocale(model.language.current.locale)
            )
            #endif
        }

        Settings {
            #if DEBUG
            if MacHostedTestIsolation.isActive {
                MacHostedTestHostView()
            } else {
                MacSettingsContent(model: model, settings: settings)
            }
            #else
            MacSettingsContent(model: model, settings: settings)
            #endif
        }
    }
}

/// Production library window content. Holds Easy Reading in `@AppStorage` so
/// constructing the hosted test scene never installs or reads the real store.
private struct MacLibraryWindowContent: View {
    let model: MacAppModel
    let settings: MacSettingsModel
    @AppStorage(MacAppStorageKeys.easyReading) private var easyReading = false

    init(model: MacAppModel, settings: MacSettingsModel) {
        self.model = model
        self.settings = settings
    }

    var body: some View {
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
}

/// Production native menu commands bound to the same persisted Easy Reading
/// preference as the window and Settings chrome.
private struct MacLibraryCommands: Commands {
    let strings: AppStrings
    @AppStorage(MacAppStorageKeys.easyReading) private var easyReading = false

    init(strings: AppStrings) {
        self.strings = strings
    }

    var body: some Commands {
        MacAppCommands(strings: strings, easyReading: $easyReading)
    }
}

/// Production native Settings scene chrome, including Easy Reading scaling.
private struct MacSettingsContent: View {
    let model: MacAppModel
    let settings: MacSettingsModel
    @AppStorage(MacAppStorageKeys.easyReading) private var easyReading = false

    init(model: MacAppModel, settings: MacSettingsModel) {
        self.model = model
        self.settings = settings
    }

    var body: some View {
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

#if DEBUG
/// Inert window and Settings content for the hosted test runner. It owns no
/// model environment, session tasks, downloads or defaults access, so hosted
/// launch never enters the real `MacRootView` validation and boot lifecycle.
struct MacHostedTestHostView: View {
    init() {
        MacHostedTestIsolation.recordInertHostScenePrepared()
    }

    var body: some View {
        Rectangle()
            .fill(MarinerPalette.background)
            .accessibilityHidden(true)
            .onAppear {
                MacHostedTestIsolation.recordInertHostSceneMounted()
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
