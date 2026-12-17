import MarinerKit
import SwiftUI

/// Lists watch parties the viewer can join. Rooms are created from a title's
/// detail page or joined here.
struct PartiesView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = PartiesStore()

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.party.title)
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.summaries.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage, store.summaries.isEmpty {
            MarinerMessageView(
                title: strings.party.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else if store.summaries.isEmpty {
            MarinerMessageView(
                title: strings.party.emptyTitle,
                message: strings.party.emptyMessage
            )
        } else {
            VStack(spacing: 10) {
                ForEach(store.summaries) { summary in
                    NavigationLink(value: AppRoute.party(id: summary.id)) {
                        HStack(spacing: 12) {
                            RemoteImage(path: summary.posterUrl, client: client)
                                .frame(width: 52, height: 76)
                                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                                )
                            VStack(alignment: .leading, spacing: 4) {
                                Text(summary.itemTitle)
                                    .font(MarinerTypography.bodySemibold)
                                    .foregroundStyle(MarinerPalette.textFoam)
                                    .lineLimit(2)
                                Text(strings.partyStartedBy(summary.createdByName))
                                    .font(.caption)
                                    .foregroundStyle(MarinerPalette.textMuted)
                                    .lineLimit(1)
                                HStack(spacing: 8) {
                                    Text(summary.isLive ? strings.party.live : strings.party.lobby)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(summary.isLive ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                                        .padding(.horizontal, MarinerSpacing.sm)
                                        .padding(.vertical, 3)
                                        .background(
                                            Capsule().fill(
                                                summary.isLive
                                                    ? MarinerPalette.accent
                                                    : MarinerPalette.surfaceContainerHigh
                                            )
                                        )
                                    HStack(spacing: 4) {
                                        Image(systemName: "person.2.fill")
                                            .font(.caption2)
                                        Text("\(summary.seatCount)")
                                            .font(.caption)
                                    }
                                    .foregroundStyle(MarinerPalette.textMuted)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MarinerPalette.textMuted)
                                .accessibilityHidden(true)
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
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
