import MarinerKit
import SwiftUI

@main
struct MarinerApp: App {
    @State private var session = SessionStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .preferredColorScheme(.dark)
                .tint(MarinerPalette.accent)
        }
    }
}
