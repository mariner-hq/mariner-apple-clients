import MarinerKit
import SwiftUI

/// Parties destination and lobby host. While the live overlay is active the
/// underlying hub renders nothing so lobby polling and streams stop instead of
/// running behind live playback.
struct MacPartyHubView: View {
    let session: SessionStore.Session
    let route: MacPartyRoute
    let refreshRevision: UInt64

    var body: some View {
        Group {
            if route.livePartyId != nil {
                Color.clear
            } else if let partyId = route.lobbyPartyId {
                MacPartyLobbyView(
                    partyId: partyId,
                    session: session,
                    onBack: { route.closeLobby(id: partyId) },
                    onWatchLive: { route.presentLive(partyId) }
                )
                .id(partyId)
            } else {
                MacPartiesView(
                    session: session,
                    refreshRevision: refreshRevision,
                    onOpenRoom: { id in route.openLobby(id) }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)
    }
}
