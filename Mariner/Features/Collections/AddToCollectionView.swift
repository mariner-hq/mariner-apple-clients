import MarinerKit
import SwiftUI

/// Sheet for adding or removing one media item from the viewer's collections.
struct AddToCollectionView: View {
    let target: CollectionTarget
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var store = CollectionsStore()
    @State private var newName = ""
    @State private var isMutating = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        TextField(strings.collections.namePlaceholder, text: $newName)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(MarinerPalette.surfaceContainer)
                            )
                        Button(strings.collections.create) {
                            createAndAdd()
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isMutating)
                    }

                    if store.isLoading && store.collections.isEmpty {
                        LoadingStateView(label: strings.common.loading)
                    } else if let error = store.errorMessage, store.collections.isEmpty {
                        MarinerMessageView(
                            title: strings.collections.couldNotLoad,
                            message: error,
                            actionTitle: strings.common.tryAgain,
                            action: { Task { await reload() } }
                        )
                    } else if store.collections.isEmpty {
                        Text(strings.collections.emptyMessage)
                            .font(.subheadline)
                            .foregroundStyle(MarinerPalette.textMuted)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(store.collections) { collection in
                                Button {
                                    toggle(collection)
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(collection.name)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(MarinerPalette.textFoam)
                                            Text(strings.itemCount(collection.itemCount))
                                                .font(.caption)
                                                .foregroundStyle(MarinerPalette.textMuted)
                                        }
                                        Spacer(minLength: 8)
                                        Image(systemName: collection.containsTarget == true ? "checkmark.circle.fill" : "plus.circle")
                                            .foregroundStyle(MarinerPalette.accent)
                                    }
                                    .padding(12)
                                    .frame(minHeight: 52)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(MarinerPalette.surfaceContainer)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(isMutating)
                            }
                        }
                    }
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.collections.addToCollection)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
        .task { await reload() }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized() }
        }
    }

    private func reload() async {
        await store.load(
            client: client,
            containsItemId: target.containsItemId,
            containsShowId: target.containsShowId
        )
    }

    private func toggle(_ collection: CollectionSummary) {
        guard !isMutating else { return }
        isMutating = true
        Task {
            do {
                if collection.containsTarget == true {
                    try await client.removeCollectionItem(collectionId: collection.id, itemId: target.id)
                } else {
                    switch target {
                    case let .item(id):
                        try await client.addCollectionItem(collectionId: collection.id, itemId: id)
                    case let .show(id):
                        try await client.addCollectionShow(collectionId: collection.id, showId: id)
                    }
                }
            } catch MarinerError.unauthorized {
                session.handleUnauthorized()
            } catch {
                // Keep the list usable; reload reflects server state.
            }
            isMutating = false
            await reload()
        }
    }

    private func createAndAdd() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isMutating else { return }
        isMutating = true
        Task {
            if let created = await store.create(name: name, client: client) {
                do {
                    switch target {
                    case let .item(id):
                        try await client.addCollectionItem(collectionId: created.id, itemId: id)
                    case let .show(id):
                        try await client.addCollectionShow(collectionId: created.id, showId: id)
                    }
                    newName = ""
                } catch MarinerError.unauthorized {
                    session.handleUnauthorized()
                } catch {
                    // Reload shows the created collection even if adding failed.
                }
            }
            isMutating = false
            await reload()
        }
    }
}
