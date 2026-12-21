import MarinerKit
import SwiftUI

/// Compact Watch together card on Home for eligible full-navigation viewers.
/// Room presentation wins over a spotlight invitation exactly as the shared
/// `HomeTogether` rules specify; both actions flow through the shell route.
struct MacPartyHomeTogetherView: View {
    @MarinerStrings private var strings
    let selection: HomeSpotlight
    let client: MarinerClient
    let fullNavigation: Bool
    @Environment(PartyDiscoveryStore.self) private var discovery: PartyDiscoveryStore?
    @Environment(SessionStore.self) private var sessionStore: SessionStore?
    @Environment(\.macOpenParty) private var openParty
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var partyStore = PartiesStore()
    @State private var localError: String?

    /// Shared eligibility resolution for Home's top composition and this view.
    /// The parent uses the same result to reserve no side column when hidden.
    static func presentation(
        selection: HomeSpotlight,
        fullNavigation: Bool,
        showsSpotlight: Bool,
        discovery: PartyDiscoveryStore?,
        openParty: MacPartyOpenAction?
    ) -> HomeTogetherSpotlight {
        guard openParty != nil, fullNavigation, let discovery else { return .hidden }
        return HomeTogether.spotlight(
            selection: selection,
            parties: discovery.summaries,
            partiesAvailable: discovery.isAvailable,
            showsSpotlight: showsSpotlight,
            fullNavigation: fullNavigation
        )
    }

    private var presentation: HomeTogetherSpotlight {
        Self.presentation(
            selection: selection,
            fullNavigation: fullNavigation,
            showsSpotlight: layout.hero.showsSpotlight,
            discovery: discovery,
            openParty: openParty
        )
    }

    var body: some View {
        Group {
            switch presentation {
            case .hidden:
                EmptyView()
            case let .room(room):
                roomCard(room)
            case let .invite(itemId, title, posterUrl):
                inviteCard(itemId: itemId, title: title, posterUrl: posterUrl)
            }
        }
        .onChange(of: partyStore.authExpired) { _, expired in
            guard expired, let sessionStore, sessionStore.isCurrent(client) else { return }
            sessionStore.handleUnauthorized(for: client)
        }
    }

    private func card<Content: View>(
        posterUrl: String?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let stack: AnyLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: layout.density.rowSpacing))
            : AnyLayout(HStackLayout(alignment: .top, spacing: layout.density.rowSpacing))
        return stack {
            if let poster = posterUrl?.trimmedNonEmpty {
                MacArtwork(client: client, path: poster)
                    .frame(
                        width: typeSize.isAccessibilitySize ? 88 : 64,
                        height: typeSize.isAccessibilitySize ? 132 : 96
                    )
                    .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                            .stroke(
                                MarinerPalette.outlineVariant.opacity(0.35),
                                lineWidth: layout.focus.borderWidth
                            )
                    )
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "person.2.fill")
                        .font(MarinerTypography.caption)
                        .accessibilityHidden(true)
                    Text(strings.home.watchTogether.uppercased())
                        .font(MarinerTypography.captionSemibold)
                        .tracking(1.0)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(MarinerPalette.accent)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(
                        layout.chrome.usesSolidChrome ? 0.55 : 0.35
                    ),
                    lineWidth: layout.focus.borderWidth
                )
        )
    }

    private func roomCard(_ room: PartySummary) -> some View {
        card(posterUrl: room.posterUrl) {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(room.isLive ? MarinerPalette.accent : MarinerPalette.textMuted)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(room.isLive ? strings.party.live : strings.party.lobby)
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)

                Text(room.itemTitle)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.homeRoomHost(room.createdByName, room.seatCount))
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .center, spacing: 0) {
                    MacHomeFocusableButton(
                        accessibilityLabel: "\(strings.home.openRoom), \(room.itemTitle)",
                        action: { openParty?(room.id) }
                    ) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(strings.home.openRoom)
                                .fixedSize(horizontal: false, vertical: true)
                            Image(systemName: "arrow.up.right")
                                .accessibilityHidden(true)
                        }
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .padding(.horizontal, layout.density.rowSpacing + 6)
                        .frame(
                            minHeight: max(44, layout.targets.minimumTargetHeight)
                        )
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .fill(MarinerPalette.surfaceContainerHigh)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .stroke(
                                    MarinerPalette.outlineVariant.opacity(0.8),
                                    lineWidth: layout.focus.borderWidth
                                )
                        )
                    }
                    .help(strings.home.openRoom)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func inviteCard(itemId: String, title: String, posterUrl: String?) -> some View {
        card(posterUrl: posterUrl) {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                Text(strings.home.roomInvitation)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(title)
                    .font(MarinerTypography.subheadline)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .center, spacing: 0) {
                    MacHomeFocusableButton(
                        accessibilityLabel: strings.party.start,
                        action: { startParty(itemId: itemId) }
                    ) {
                        HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.sm) {
                            if partyStore.isActing {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(MarinerPalette.textFoam)
                                    .accessibilityHidden(true)
                            } else {
                                Image(systemName: "person.2.fill")
                                    .accessibilityHidden(true)
                            }
                            Text(strings.party.start)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .padding(.horizontal, layout.density.rowSpacing + 6)
                        .frame(
                            minHeight: max(44, layout.targets.minimumTargetHeight)
                        )
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .fill(MarinerPalette.surfaceContainerHigh)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .stroke(
                                    MarinerPalette.outlineVariant.opacity(0.8),
                                    lineWidth: layout.focus.borderWidth
                                )
                        )
                    }
                    .disabled(partyStore.isActing)
                    .help(strings.party.start)
                    Spacer(minLength: 0)
                }
                if let message = localError ?? partyStore.actionError, !message.isEmpty {
                    Text(message)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(message)
                }
            }
        }
    }

    private func startParty(itemId: String) {
        guard !partyStore.isActing else { return }
        if let sessionStore, !sessionStore.isCurrent(client) { return }
        localError = nil
        Task {
            guard let detail = await partyStore.create(itemId: itemId, client: client) else {
                if !partyStore.authExpired {
                    localError = partyStore.actionError
                        ?? partyStore.errorMessage
                        ?? strings.party.actionFailed
                }
                return
            }
            guard sessionStore?.isCurrent(client) ?? true else { return }
            discovery?.apply(detail, client: client)
            openParty?(detail.id)
        }
    }
}
