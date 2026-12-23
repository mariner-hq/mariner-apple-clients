import MarinerKit
import SwiftUI

/// Entry-point adapter for the existing `AppRoute.player` and
/// `AppRoute.offlinePlayer` destinations. The shell-owned `PlayerSession`
/// presents the full player above the tab shell; the pushed placeholder starts
/// or replaces that session and pops itself so closing returns to the source
/// screen instead of leaving an inert player route on the stack.
struct PlayerRouteLauncher: View {
    let itemId: String
    let client: MarinerClient
    var downloadID: String?
    var preferLocalCopy = true
    @Environment(PlayerSession.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var launched = false

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .task(id: launchIdentity) {
                guard !launched else { return }
                launched = true
                player.play(
                    itemId: itemId,
                    client: client,
                    downloadID: downloadID,
                    preferLocalCopy: preferLocalCopy
                )
                await Task.yield()
                dismiss()
            }
    }

    private var launchIdentity: String {
        "\(itemId)|\(downloadID ?? "")|\(preferLocalCopy)"
    }
}
