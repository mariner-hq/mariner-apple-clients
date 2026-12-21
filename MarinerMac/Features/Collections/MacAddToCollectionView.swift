import MarinerKit
import SwiftUI

/// Reusable macOS sheet for adding or removing one media item from the
/// viewer's manual collections. Item detail integration presents this view
/// later; it owns its shared store and never mutates through the client.
struct MacAddToCollectionView: View {
    @MarinerStrings private var strings
    let item: MediaItem
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var store = CollectionsStore()
    @State private var newName = ""

    init(item: MediaItem, session: SessionStore.Session) {
        self.item = item
        self.session = session
    }

    private var trimmedName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canCreate: Bool {
        !trimmedName.isEmpty && !store.isMutating
    }

    private var isRowBusy: Bool {
        store.isMutating || store.isLoading
    }

    var body: some View {
        VStack(spacing: 0) {
            MacCollectionsSheetHeader(
                title: strings.collections.addToCollection,
                subtitle: item.displayTitle,
                onClose: { dismiss() }
            )
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    createSection
                    if let mutationError = store.mutationError {
                        Text(mutationError)
                            .font(MarinerTypography.footnote)
                            .foregroundStyle(MarinerPalette.error)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityAddTraits(.isStaticText)
                    }
                    content
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
        .frame(minWidth: 420, idealWidth: 480, minHeight: 320, idealHeight: 440)
        .background(MarinerPalette.background)
        .task {
            await load()
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
            }
        }
    }

    @ViewBuilder
    private var createSection: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                nameField
                createButton(expands: true)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: MarinerSpacing.sm) {
                    nameField
                    createButton(expands: false)
                }
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    nameField
                    createButton(expands: true)
                }
            }
        }
    }

    private var nameField: some View {
        MacCollectionTextField(
            placeholder: strings.collections.namePlaceholder,
            text: $newName,
            accessibilityLabel: strings.collections.namePlaceholder,
            onSubmit: createAndAdd
        )
    }

    private func createButton(expands: Bool) -> some View {
        MacCollectionActionButton(
            title: strings.collections.create,
            primary: true,
            expands: expands,
            isBusy: store.isMutating,
            isEnabled: canCreate,
            accessibilityLabel: strings.collections.create,
            action: createAndAdd
        )
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.collections.isEmpty {
            MacLibraryLoadingView(label: strings.common.loading)
        } else if let error = store.errorMessage,
                  store.collections.isEmpty,
                  store.mutationError == nil {
            MacLibraryMessageView(
                title: strings.collections.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { reload() }
            )
        } else if store.collections.isEmpty {
            Text(strings.collections.emptyMessage)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            if store.mutationError == nil, let error = store.errorMessage {
                MacLibraryInlineErrorView(message: error) {
                    reload()
                }
            }
            VStack(spacing: MarinerSpacing.sm) {
                ForEach(store.collections) { collection in
                    collectionRow(collection)
                }
            }
        }
    }

    private func collectionRow(_ collection: CollectionSummary) -> some View {
        let label = MacCollectionsPresentation.addToCollectionAccessibilityLabel(
            collectionName: collection.name,
            containsTarget: collection.containsTarget,
            strings: strings
        )
        return MacHomeFocusableButton(
            accessibilityLabel: label,
            cornerRadius: MarinerRadius.medium,
            action: { toggle(collection) }
        ) {
            HStack(spacing: MarinerSpacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(collection.name)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(strings.itemCount(collection.itemCount))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .layoutPriority(1)
                Spacer(minLength: MarinerSpacing.sm)
                Image(systemName: collection.containsTarget == true ? "checkmark.circle.fill" : "plus.circle")
                    .font(MarinerTypography.iconBody)
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
            }
            .padding(layout.density.cardPadding)
            .frame(
                maxWidth: .infinity,
                minHeight: max(52, layout.targets.minimumTargetHeight),
                alignment: .leading
            )
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
            )
            .opacity(isRowBusy ? 0.6 : 1)
        }
        .disabled(isRowBusy)
    }

    private func load() async {
        await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
            await store.load(client: session.client, containsItemId: item.id)
        }
    }

    private func reload() {
        guard MacCollectionSessionGate.isCurrent(session, in: sessionStore) else { return }
        Task { await load() }
    }

    private func toggle(_ collection: CollectionSummary) {
        guard !isRowBusy else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                let changed = await store.toggle(
                    target: .item(item.id),
                    collection: collection,
                    client: session.client
                )
                guard changed,
                      MacCollectionSessionGate.isCurrent(session, in: sessionStore)
                else { return }
                NotificationCenter.default.post(name: .macCollectionsDidChange, object: nil)
                await store.load(client: session.client, containsItemId: item.id)
            }
        }
    }

    private func createAndAdd() {
        let trimmed = trimmedName
        guard !trimmed.isEmpty, !store.isMutating else { return }
        Task {
            await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
                let created = await store.createAndAdd(
                    name: trimmed,
                    target: .item(item.id),
                    client: session.client
                )
                guard created != nil,
                      MacCollectionSessionGate.isCurrent(session, in: sessionStore)
                else { return }
                newName = ""
                NotificationCenter.default.post(name: .macCollectionsDidChange, object: nil)
                await store.load(client: session.client, containsItemId: item.id)
            }
        }
    }
}
