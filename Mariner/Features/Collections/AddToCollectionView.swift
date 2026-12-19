import MarinerKit
import SwiftUI

/// Sheet for adding or removing one media item from the viewer's collections.
struct AddToCollectionView: View {
    @MarinerStrings private var strings
    let target: CollectionTarget
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var store = CollectionsStore()
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        TextField(strings.collections.namePlaceholder, text: $newName)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, MarinerSpacing.md)
                            .frame(minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                    .fill(MarinerPalette.surfaceContainer)
                            )
                        Button(strings.collections.create) {
                            createAndAdd()
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(
                            newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isMutating
                        )
                    }

                    if let mutationError = store.mutationError {
                        Text(mutationError)
                            .font(.footnote)
                            .foregroundStyle(MarinerPalette.error)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityAddTraits(.isStaticText)
                    }

                    if store.isLoading && store.collections.isEmpty {
                        LoadingStateView(label: strings.common.loading)
                    } else if let error = store.errorMessage, store.collections.isEmpty, store.mutationError == nil {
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
                        if store.mutationError == nil, let error = store.errorMessage {
                            MarinerInlineErrorView(message: error) {
                                Task { await reload() }
                            }
                        }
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
                                    .padding(MarinerSpacing.md)
                                    .frame(minHeight: 52)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                            .fill(MarinerPalette.surfaceContainer)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                            .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isMutating)
                                .accessibilityLabel(
                                    collection.containsTarget == true
                                        ? strings.removeItemLabel(collection.name)
                                        : strings.collections.addTo + " " + collection.name
                                )
                            }
                        }
                    }
                }
                .padding(MarinerSpacing.xl)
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
            if expired { session.handleUnauthorized(for: client) }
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
        Task {
            if await store.toggle(target: target, collection: collection, client: client) {
                await reload()
            }
        }
    }

    private func createAndAdd() {
        let name = newName
        Task {
            if await store.createAndAdd(name: name, target: target, client: client) != nil {
                newName = ""
                await reload()
            }
        }
    }
}
