import MarinerKit
import SwiftUI

struct ActivityView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = ActivityStore()

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.activity.title)
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.entries.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage, store.entries.isEmpty {
            MarinerMessageView(
                title: strings.activity.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else if store.entries.isEmpty {
            MarinerMessageView(
                title: strings.activity.emptyTitle,
                message: strings.activity.emptyMessage
            )
        } else {
            VStack(spacing: 8) {
                ForEach(store.entries) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: iconName(entry.eventName))
                            .foregroundStyle(MarinerPalette.accent)
                            .frame(width: 36, height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(MarinerPalette.accent.opacity(0.12))
                            )
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.readableName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MarinerPalette.textFoam)
                                .lineLimit(2)
                            Text(entry.createdDate, style: .relative)
                                .font(.caption)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(MarinerSpacing.md)
                    .background(
                        RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                            .fill(MarinerPalette.surfaceContainer)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                            .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                    )
                    .accessibilityElement(children: .combine)
                }
                if store.hasMore {
                    LoadMoreButton(isLoading: store.isLoadingMore) {
                        Task { await store.loadMore(client: client) }
                    }
                    .padding(.top, 6)
                }
            }
        }
    }

    private func iconName(_ eventName: String) -> String {
        if eventName.hasPrefix("library") || eventName.hasPrefix("scan") { return "books.vertical.fill" }
        if eventName.hasPrefix("download") { return "arrow.down.circle.fill" }
        if eventName.hasPrefix("party") { return "person.3.fill" }
        if eventName.hasPrefix("playback") || eventName.hasPrefix("stream") { return "play.circle.fill" }
        if eventName.hasPrefix("metadata") || eventName.hasPrefix("enrich") { return "sparkles" }
        return "bell.fill"
    }
}
