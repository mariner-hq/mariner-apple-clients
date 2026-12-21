import MarinerKit
import SwiftUI

/// Native macOS Settings window content. Cmd-comma opens this shared
/// registry-driven preferences surface; the Account destination presents the
/// same `MacPreferencesView` against the same session-bound store.
struct MacSettingsView: View {
    @MarinerStrings private var strings

    var body: some View {
        MacPreferencesView()
            .navigationTitle(strings.preferences.title)
            .frame(minWidth: 600, idealWidth: 660, minHeight: 520, idealHeight: 620)
            .background(MarinerPalette.background)
    }
}
