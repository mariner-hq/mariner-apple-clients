import MarinerKit
import SwiftUI

@main
struct MarinerMacApp: App {
    @State private var model: MacAppModel
    @AppStorage(MacAppStorageKeys.easyReading) private var easyReading = false

    init() {
        _ = ServerAddress.restoreLastAddress()
        _model = State(initialValue: MacAppModel())
    }

    var body: some Scene {
        Window(MacWindowMetrics.title, id: MacWindowMetrics.libraryWindowID) {
            MacRootView()
                .frame(minWidth: MacWindowMetrics.minWidth, minHeight: MacWindowMetrics.minHeight)
                .environment(model.session)
                .environment(model.theme)
                .environment(model.language)
                .tint(MarinerPalette.accent)
                .modifier(MacTypeScaleModifier())
                .marinerThemeContext(model.theme.current)
                .environment(
                    \.layoutDirection,
                    model.language.current.direction == .rtl ? .rightToLeft : .leftToRight
                )
                .environment(
                    \.locale,
                    Locale(identifier: model.language.current.locale.rawValue)
                )
                .modifier(MacEasyReadingModifier(enabled: easyReading))
                .preferredColorScheme(model.theme.current.colorScheme == "light" ? .light : .dark)
        }
        .defaultSize(width: MacWindowMetrics.defaultWidth, height: MacWindowMetrics.defaultHeight)
        .windowResizability(.contentMinSize)
        .commands {
            SidebarCommands()
        }
    }
}
