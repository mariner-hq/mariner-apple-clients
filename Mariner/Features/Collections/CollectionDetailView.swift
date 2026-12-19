import MarinerKit
import SwiftUI

extension Notification.Name {
    static let collectionsDidChange = Notification.Name("mariner.collectionsDidChange")
    static let smartPlaylistsDidChange = Notification.Name("mariner.smartPlaylistsDidChange")
}

/// Collection detail: browse grid with per-entry remove and collection delete.
struct CollectionDetailView: View {
    @MarinerStrings private var strings
    let collectionId: String
    let name: String
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var showDeleteConfirm = false
    @State private var store = CollectionsStore()

    private var mutationMessage: String? {
        store.mutationError ?? store.errorMessage
    }

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage = mutationMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, MarinerSpacing.xl)
                    .padding(.top, 6)
            }
            BrowseGridView(
                scope: .collection(id: collectionId),
                title: name,
                initialSort: .titleAsc,
                client: client,
                onRemoveEntry: { entry in
                    if await store.removeItem(
                        collectionId: collectionId,
                        itemId: entry.id,
                        client: client
                    ) {
                        NotificationCenter.default.post(name: .collectionsDidChange, object: nil)
                    }
                },
                onDelete: { showDeleteConfirm = true },
                emptyTitle: strings.collections.noItemsTitle,
                emptyMessage: strings.collections.noItemsBody
            )
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .confirmationDialog(
            strings.collections.deleteConfirm,
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button(strings.collections.delete, role: .destructive) {
                Task { await deleteCollection() }
            }
            Button(strings.collections.cancel, role: .cancel) {}
        }
    }

    private func deleteCollection() async {
        if await store.delete(id: collectionId, client: client) {
            NotificationCenter.default.post(name: .collectionsDidChange, object: nil)
            dismiss()
        }
    }
}
