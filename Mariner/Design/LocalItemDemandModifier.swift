import MarinerKit
import Observation
import SwiftUI

/// Tracks actual shell-owned sheet presentations so local-item demand pauses
/// behind Help replay and party room sheets, not only the full player.
@MainActor
@Observable
final class LocalItemSheetGate {
    private var owners: Set<UUID> = []

    var isPresented: Bool { !owners.isEmpty }

    func setPresented(_ presented: Bool, owner: UUID) {
        if presented {
            owners.insert(owner)
        } else {
            owners.remove(owner)
        }
    }
}

extension EnvironmentValues {
    /// Combined surface visibility, scene activity, player presence and modal
    /// sheet gate for local-item metadata demand. Surfaces set this once for
    /// their content tree; hidden demand never starts or keeps a request.
    @Entry var localItemDemandAllowed = false

    /// Shell-level presentation obstruction (full player or shell-owned sheet)
    /// shared by iOS surfaces without exposing shell internals to cards.
    @Entry var localItemShellObstructed = false

    /// Actual shell-owned sheet presentations reported by the presenting views.
    @Entry var localItemSheetGate: LocalItemSheetGate?
}

private struct LocalItemDemandRequest: Equatable {
    let itemID: String
    let namespace: UUID
    let enabled: Bool
    let allowed: Bool
    let revision: UInt64
}

private struct LocalItemDemandModifier: ViewModifier {
    @Environment(SessionStore.self) private var sessionStore: SessionStore?
    @Environment(\.localItemDemandAllowed) private var surfaceAllowed
    let itemID: String
    let client: MarinerClient
    let enabled: Bool

    private var request: LocalItemDemandRequest {
        let store = sessionStore?.itemEnrichment
        let current = sessionStore?.isCurrent(client) == true
        let usable = current && store?.isUsable == true
        return LocalItemDemandRequest(
            itemID: itemID,
            namespace: client.cacheNamespace,
            enabled: enabled,
            allowed: enabled && surfaceAllowed && usable,
            revision: store?.demandRevision ?? 0
        )
    }

    func body(content: Content) -> some View {
        let request = request
        return content.task(id: request) {
            guard request.allowed,
                  let store = sessionStore?.itemEnrichment,
                  sessionStore?.isCurrent(client) == true
            else { return }
            await store.demand(itemID: itemID, client: client)
        }
    }
}

extension View {
    /// One consolidated demand source for visible Home cards, Download rows
    /// and preparation surfaces. Changing any gate input or the store's demand
    /// revision cancels the old task and re-evaluates the current demand.
    func localItemMetadataDemand(
        itemID: String,
        client: MarinerClient,
        enabled: Bool = true
    ) -> some View {
        modifier(
            LocalItemDemandModifier(
                itemID: itemID,
                client: client,
                enabled: enabled
            )
        )
    }
}
