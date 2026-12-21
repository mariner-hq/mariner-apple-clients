import MarinerKit
import SwiftUI

/// Full-navigation watch parties destination. Lists joinable rooms through
/// the shared `PartiesStore`; lobby presentation lives in the shell route.
struct MacPartiesView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpenRoom: (String) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var store = PartiesStore()

    init(
        session: SessionStore.Session,
        refreshRevision: UInt64 = 0,
        onOpenRoom: @escaping (String) -> Void
    ) {
        self.session = session
        self.refreshRevision = refreshRevision
        self.onOpenRoom = onOpenRoom
    }

    var body: some View {
        Group {
            if store.isLoading && store.summaries.isEmpty {
                ScrollView {
                    MacLibraryLoadingView(label: strings.common.loading)
                }
            } else if let error = store.errorMessage, store.summaries.isEmpty {
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.party.couldNotLoad,
                        message: error,
                        actionTitle: strings.common.tryAgain,
                        action: reload
                    )
                }
            } else if store.summaries.isEmpty {
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.party.emptyTitle,
                        message: strings.party.emptyMessage
                    )
                }
            } else {
                populatedContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(strings.party.title)
        .task {
            guard sessionStore.isCurrent(session.client) else { return }
            await store.load(client: session.client)
        }
        .onChange(of: refreshRevision) { _, _ in
            reload()
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
    }

    private var populatedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.sm) {
                    Text(strings.party.title)
                        .font(MarinerTypography.screenTitle)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if store.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MarinerPalette.accent)
                            .accessibilityLabel(strings.common.loading)
                    }
                }
                if let error = store.errorMessage {
                    MacLibraryInlineErrorView(message: error, retry: reload)
                }
                LazyVStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    ForEach(store.summaries) { summary in
                        roomRow(summary)
                    }
                }
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macLibraryContentWidth()
        }
        .scrollIndicators(.hidden)
    }

    private func roomRow(_ summary: PartySummary) -> some View {
        let label = roomAccessibilityLabel(summary)
        return MacHomeFocusableButton(
            accessibilityLabel: label,
            action: { onOpenRoom(summary.id) }
        ) {
            roomRowContent(summary)
        }
        .help(label)
    }

    private func roomRowContent(_ summary: PartySummary) -> some View {
        let stack: AnyLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
            : AnyLayout(HStackLayout(alignment: .top, spacing: MarinerSpacing.md))
        return stack {
            MacArtwork(client: session.client, path: summary.posterUrl)
                .frame(
                    width: typeSize.isAccessibilitySize ? 96 : 80,
                    height: typeSize.isAccessibilitySize ? 144 : 120
                )
                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                        .stroke(
                            MarinerPalette.outlineVariant.opacity(0.35),
                            lineWidth: layout.focus.borderWidth
                        )
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                Text(summary.itemTitle)
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: MarinerSpacing.sm) {
                    MacPartyAvatarView(
                        name: summary.createdByName,
                        avatarKey: summary.createdByAvatarKey,
                        client: session.client,
                        size: 22
                    )
                    Text(strings.partyStartedBy(summary.createdByName))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(1)
                }
                HStack(spacing: MarinerSpacing.sm) {
                    MacPartyStatusPill(live: summary.isLive)
                    HStack(spacing: 4) {
                        Image(systemName: "person.2.fill")
                            .font(MarinerTypography.caption2)
                            .accessibilityHidden(true)
                        Text("\(summary.seatCount)")
                            .font(MarinerTypography.caption)
                    }
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(strings.partyWatching(summary.seatCount))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !typeSize.isAccessibilitySize {
                Image(systemName: "chevron.forward")
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityHidden(true)
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(0.35),
                    lineWidth: layout.focus.borderWidth
                )
        )
    }

    private func roomAccessibilityLabel(_ summary: PartySummary) -> String {
        let status = summary.isLive ? strings.party.live : strings.party.lobby
        return [
            summary.itemTitle,
            status,
            strings.partyWatching(summary.seatCount),
            strings.partyStartedBy(summary.createdByName),
        ].joined(separator: ", ")
    }

    private func reload() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.load(client: session.client)
        }
    }
}
