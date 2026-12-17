import MarinerKit
import SwiftUI

struct CollectionsView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = CollectionsStore()
    @State private var showCreate = false
    @State private var newName = ""
    @State private var renaming: CollectionSummary?
    @State private var renameName = ""

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.collections.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    newName = ""
                    showCreate = true
                } label: {
                    Image(systemName: "plus")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(strings.collections.new)
            }
        }
        .task { await store.load(client: client) }
        .onReceive(NotificationCenter.default.publisher(for: .collectionsDidChange)) { _ in
            Task { await store.load(client: client) }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .alert(strings.collections.new, isPresented: $showCreate) {
            TextField(strings.collections.namePlaceholder, text: $newName)
            Button(strings.collections.create) {
                let name = newName
                Task { await store.create(name: name, client: client) }
            }
            Button(strings.collections.cancel, role: .cancel) {}
        }
        .alert(
            strings.collections.rename,
            isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )
        ) {
            TextField(strings.collections.namePlaceholder, text: $renameName)
            Button(strings.collections.save) {
                guard let target = renaming else { return }
                let name = renameName
                renaming = nil
                Task { await store.rename(target, name: name, client: client) }
            }
            Button(strings.collections.cancel, role: .cancel) { renaming = nil }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.collections.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage, store.collections.isEmpty {
            MarinerMessageView(
                title: strings.collections.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else if store.collections.isEmpty {
            MarinerMessageView(
                title: strings.collections.emptyTitle,
                message: strings.collections.emptyMessage,
                actionTitle: strings.collections.new,
                action: { newName = ""; showCreate = true }
            )
        } else {
            VStack(spacing: 10) {
                if let error = store.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                }
                ForEach(store.collections) { collection in
                    HStack(spacing: 10) {
                        NavigationLink(value: AppRoute.collection(id: collection.id, name: collection.name)) {
                            HStack(spacing: 12) {
                                Image(systemName: "rectangle.stack.fill")
                                    .foregroundStyle(MarinerPalette.accent)
                                    .frame(width: 42, height: 42)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                            .fill(MarinerPalette.accent.opacity(0.12))
                                    )
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(collection.name)
                                        .font(MarinerTypography.bodySemibold)
                                        .foregroundStyle(MarinerPalette.textFoam)
                                        .lineLimit(1)
                                    Text(strings.itemCount(collection.itemCount))
                                        .font(.caption)
                                        .foregroundStyle(MarinerPalette.textMuted)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(MarinerSpacing.md)
                            .frame(maxWidth: .infinity, alignment: .leading)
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

                        Menu {
                            Button {
                                renameName = collection.name
                                renaming = collection
                            } label: {
                                Label(strings.collections.rename, systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                Task { await store.delete(collection, client: client) }
                            } label: {
                                Label(strings.collections.delete, systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 44, height: 44)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                        .accessibilityLabel(collection.name)
                    }
                }
            }
        }
    }
}
