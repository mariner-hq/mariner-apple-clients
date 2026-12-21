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
                .environment(model.session)
                .environment(model.theme)
                .environment(model.language)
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
                .frame(minWidth: MacWindowMetrics.minWidth, minHeight: MacWindowMetrics.minHeight)
        }
        .defaultSize(width: MacWindowMetrics.defaultWidth, height: MacWindowMetrics.defaultHeight)
        .windowResizability(.contentMinSize)
        .commands {
            SidebarCommands()
        }
    }
}
