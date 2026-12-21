import MarinerKit
import SwiftUI

/// Collections destination inside the signed-in macOS shell. Owns one local
/// overview/detail presentation so collection and smart playlist navigation
/// stays self-contained without pushing new target types onto the shell's
/// bound `[MacMediaTarget]` path. Media rows call back to the shell to open
/// item and show detail routes.
struct MacCollectionsView: View {
    let home: HomeStore
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    @State private var navigation = MacCollectionsNavigationState()

    var body: some View {
        Group {
            switch navigation.route {
            case .overview:
                MacCollectionsOverviewView(
                    home: home,
                    session: session,
                    refreshRevision: refreshRevision
                ) { item in
                    navigation.open(item)
                }
            case let .collection(id, name):
                MacCollectionDetailView(
                    collectionId: id,
                    collectionName: name,
                    session: session,
                    refreshRevision: refreshRevision,
                    onOpen: onOpen,
                    onBack: { navigation.backToOverview() },
                    onDeleted: { navigation.backToOverview() }
                )
            case let .smartPlaylist(id, name):
                MacSmartPlaylistDetailView(
                    playlistId: id,
                    playlistName: name,
                    home: home,
                    session: session,
                    refreshRevision: refreshRevision,
                    onOpen: onOpen,
                    onBack: { navigation.backToOverview() },
                    onDeleted: { navigation.backToOverview() }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)
    }
}
