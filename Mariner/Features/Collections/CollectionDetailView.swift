import MarinerKit
import SwiftUI

extension Notification.Name {
    static let collectionsDidChange = Notification.Name("mariner.collectionsDidChange")
    static let smartPlaylistsDidChange = Notification.Name("mariner.smartPlaylistsDidChange")
}

/// Collection detail: browse grid with per-entry remove and collection delete.
struct CollectionDetailView: View {
    let collectionId: String
    let name: String
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var showDeleteConfirm = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
            }
            BrowseGridView(
                scope: .collection(id: collectionId),
                title: name,
                initialSort: .titleAsc,
                client: client,
                onRemoveEntry: { entry in
                    do {
                        try await client.removeCollectionItem(collectionId: collectionId, itemId: entry.id)
                        errorMessage = nil
                        NotificationCenter.default.post(name: .collectionsDidChange, object: nil)
                    } catch MarinerError.unauthorized {
                        session.handleUnauthorized()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                },
                onDelete: { showDeleteConfirm = true }
            )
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
        do {
            try await client.deleteCollection(id: collectionId)
            NotificationCenter.default.post(name: .collectionsDidChange, object: nil)
            dismiss()
        } catch MarinerError.unauthorized {
            session.handleUnauthorized()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
