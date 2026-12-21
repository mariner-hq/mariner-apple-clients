import MarinerKit
import SwiftUI

/// Watch-party lobby: seat stack, ready gate, join/start/leave actions and a
/// light poll so presence and the live transition stay fresh. A live member
/// returns to watching through the shell-owned live player overlay.
struct MacPartyLobbyView: View {
    @MarinerStrings private var strings
    let partyId: String
    let session: SessionStore.Session
    let onBack: () -> Void
    let onWatchLive: () -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var store = PartiesStore()
    @State private var showJoinLiveConfirm = false
    @State private var membershipLost = false
    @State private var reloadTask: Task<Void, Never>?

    private var presentation: MacPartyLobbyPresentation {
        MacPartyLobbyPresentation(
            endedReason: store.endedReason,
            hasDetail: store.detail != nil,
            errorMessage: store.errorMessage
        )
    }

    private var myUserId: String {
        session.user.id
    }

    private var isMember: Bool {
        guard !myUserId.isEmpty else { return false }
        return store.detail?.seat(for: myUserId) != nil
    }

    /// A live lobby hub polls without opening the SSE, so viewing the room
    /// hub does not arm the seat as watching.
    private var shouldStream: Bool {
        isMember && store.detail?.isLive != true
    }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .macLibraryContentWidth()
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(strings.party.title)
        .toolbar {
            ToolbarItem(placement: MacToolbarLayoutPolicy.placement(
                for: .navigation,
                layoutDirection: layoutDirection
            )) {
                Button(action: onBack) {
                    Label(strings.party.title, systemImage: "chevron.backward")
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel(strings.party.title)
                .help(strings.party.title)
            }
        }
        .task(id: partyId) {
            await runLobby()
        }
        .onChange(of: shouldStream) { _, _ in
            syncStream()
        }
        .onChange(of: isMember) { wasMember, member in
            if member {
                membershipLost = false
            } else if wasMember {
                membershipLost = true
            }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
        .onDisappear {
            reloadTask?.cancel()
            reloadTask = nil
            store.stopStream()
        }
        .sheet(isPresented: $showJoinLiveConfirm) {
            MacPartyJoinLiveSheet(
                isBusy: store.isActing,
                errorMessage: store.actionError,
                cancel: {
                    guard !store.isActing else { return }
                    showJoinLiveConfirm = false
                },
                confirm: {
                    confirmJoinLive()
                }
            )
        }
    }

    private func runLobby() async {
        guard sessionStore.isCurrent(session.client) else { return }
        await store.loadDetail(id: partyId, client: session.client)
        guard !Task.isCancelled, sessionStore.isCurrent(session.client) else { return }
        syncStream()
        while !Task.isCancelled && store.endedReason == nil {
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  sessionStore.isCurrent(session.client),
                  store.endedReason == nil
            else { return }
            if store.detail != nil && !store.isStreaming && !store.isLoading {
                await store.refreshDetail(id: partyId, client: session.client)
            }
        }
    }

    private func syncStream() {
        guard sessionStore.isCurrent(session.client) else { return }
        if shouldStream {
            store.startStream(id: partyId, viewerId: myUserId, client: session.client)
        } else if store.isStreaming {
            store.stopStream()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .ended:
            endedState
        case let .failed(message):
            MacLibraryMessageView(
                title: strings.party.couldNotLoad,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: { reload() }
            )
        case .loading:
            MacLibraryLoadingView(label: strings.common.loading)
        case .lobby:
            if let detail = store.detail {
                lobby(detail)
            }
        }
    }

    private var endedState: some View {
        MacLibraryMessageView(
            title: strings.party.partyEnded,
            message: strings.party.endedNote,
            actionTitle: strings.party.title,
            action: onBack
        )
    }

    private func leaveParty() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.leave(id: partyId, client: session.client)
            if store.detail == nil && !store.authExpired && store.endedReason == nil {
                store.stopStream()
                onBack()
            }
        }
    }

    private func confirmJoinLive() {
        guard sessionStore.isCurrent(session.client) else {
            showJoinLiveConfirm = false
            return
        }
        Task {
            await store.join(id: partyId, client: session.client)
            if store.detail?.seat(for: myUserId) != nil
                || store.endedReason != nil
                || store.authExpired
            {
                showJoinLiveConfirm = false
            }
        }
    }

    private func reload() {
        guard sessionStore.isCurrent(session.client) else { return }
        reloadTask?.cancel()
        reloadTask = Task {
            await store.loadDetail(id: partyId, client: session.client)
            guard !Task.isCancelled, sessionStore.isCurrent(session.client) else { return }
            syncStream()
        }
    }

    @ViewBuilder
    private func lobby(_ detail: PartyDetail) -> some View {
        let mySeat = detail.seat(for: myUserId)
        let isMember = mySeat != nil
        let gate = PartyPresence.readyGate(seats: detail.seats, viewerId: myUserId)
        let watching = PartyPresence.watchingCount(seats: detail.seats)

        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            lobbyHeader(detail, isMember: isMember, watching: watching)

            if membershipLost && !isMember {
                MacPartyNoticeView(
                    text: strings.party.notAMember,
                    symbol: "person.crop.circle.badge.exclamationmark"
                )
            }

            VStack(spacing: MarinerSpacing.sm) {
                ForEach(detail.seats) { seat in
                    seatRow(seat, isMe: seat.userId == myUserId, isLive: detail.isLive)
                }
            }

            if let actionError = store.actionError {
                MacPartyNoticeView(
                    text: actionError,
                    symbol: "exclamationmark.triangle.fill",
                    tint: MarinerPalette.error
                )
            }

            if isMember && !detail.isLive {
                memberLobbyActions(detail: detail, mySeat: mySeat, gate: gate)
            }

            if isMember && detail.isLive {
                liveMemberActions
            }

            if !isMember {
                joinAction(detail: detail)
            }
        }
    }

    private func lobbyHeader(
        _ detail: PartyDetail,
        isMember: Bool,
        watching: Int
    ) -> some View {
        let stack: AnyLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
            : AnyLayout(HStackLayout(alignment: .top, spacing: MarinerSpacing.md))
        return stack {
            MacArtwork(client: session.client, path: detail.posterUrl)
                .frame(
                    width: typeSize.isAccessibilitySize ? 96 : 84,
                    height: typeSize.isAccessibilitySize ? 144 : 124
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
                Text(detail.itemTitle)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: MarinerSpacing.sm) {
                    MacPartyAvatarView(
                        name: detail.createdBy.displayName,
                        avatarKey: detail.createdBy.avatarKey,
                        client: session.client,
                        size: 28
                    )
                    Text(strings.partyStartedBy(detail.createdBy.displayName))
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: MarinerSpacing.sm) {
                    MacPartyStatusPill(live: detail.isLive)
                    if isMember {
                        Text(strings.partyWatching(watching))
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func memberLobbyActions(
        detail: PartyDetail,
        mySeat: PartySeat?,
        gate: PartyReadyGate
    ) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            Text(
                gate.everyoneReady
                    ? strings.party.everyoneReady
                    : strings.partySeatsReady(gate.readyCount, gate.presentCount)
            )
            .font(MarinerTypography.caption)
            .foregroundStyle(MarinerPalette.textMuted)
            .fixedSize(horizontal: false, vertical: true)

            if let mySeat {
                Button {
                    setReady(!mySeat.ready)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: mySeat.ready ? "checkmark" : "hand.raised.fill")
                            .accessibilityHidden(true)
                        Text(mySeat.ready ? strings.party.ready : strings.party.markReady)
                    }
                }
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .disabled(store.isActing)
                .accessibilityLabel(mySeat.ready ? strings.party.ready : strings.party.markReady)
            }

            Button {
                startWatching()
            } label: {
                HStack(spacing: MarinerSpacing.sm) {
                    if store.isActing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MarinerPalette.onPrimary)
                            .accessibilityHidden(true)
                    }
                    Text(strings.party.startWatching)
                }
            }
            .buttonStyle(MacPlayerPrimaryButtonStyle())
            .disabled(store.isActing || !gate.everyoneReady)
            .accessibilityLabel(strings.party.startWatching)

            if gate.presentCount < 2 {
                Text(strings.party.waitingForOthers)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !gate.everyoneReady {
                Text(strings.party.waitingForReady)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(strings.party.leave, action: leaveParty)
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .disabled(store.isActing)
                .accessibilityLabel(strings.party.leave)
        }
        .frame(maxWidth: 420, alignment: .leading)
    }

    private var liveMemberActions: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            Button(action: onWatchLive) {
                HStack(spacing: MarinerSpacing.sm) {
                    Image(systemName: "play.fill")
                        .accessibilityHidden(true)
                    Text(strings.party.backToWatching)
                }
            }
            .buttonStyle(MacPlayerPrimaryButtonStyle())
            .accessibilityLabel(strings.party.backToWatching)

            Button(strings.party.leave, action: leaveParty)
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .disabled(store.isActing)
                .accessibilityLabel(strings.party.leave)
        }
        .frame(maxWidth: 420, alignment: .leading)
    }

    private func joinAction(detail: PartyDetail) -> some View {
        Button {
            if detail.isLive {
                store.clearActionError()
                showJoinLiveConfirm = true
            } else {
                joinLobby()
            }
        } label: {
            HStack(spacing: MarinerSpacing.sm) {
                if store.isActing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.onPrimary)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "person.badge.plus")
                        .accessibilityHidden(true)
                }
                Text(strings.party.join)
            }
        }
        .buttonStyle(MacPlayerPrimaryButtonStyle())
        .disabled(store.isActing)
        .accessibilityLabel(strings.party.join)
    }

    private func seatRow(_ seat: PartySeat, isMe: Bool, isLive: Bool) -> some View {
        let present = PartyPresence.isPresent(seat, viewerId: myUserId)
        return HStack(spacing: MarinerSpacing.md) {
            MacPartyAvatarView(
                name: seat.displayName,
                avatarKey: seat.avatarKey,
                client: session.client,
                size: 38
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(seat.displayName)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    if isMe {
                        Text("(\(strings.party.you))")
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: present ? "dot.radiowaves.left.and.right" : "moon.fill")
                        .font(MarinerTypography.caption2)
                        .accessibilityHidden(true)
                    Text(present ? strings.party.online : strings.party.away)
                        .font(MarinerTypography.caption2)
                }
                .foregroundStyle(present ? MarinerPalette.accent : MarinerPalette.warning)
            }
            Spacer(minLength: MarinerSpacing.sm)
            if !isLive {
                HStack(spacing: 4) {
                    Image(systemName: seat.ready ? "checkmark.circle.fill" : "clock")
                        .font(MarinerTypography.caption)
                        .accessibilityHidden(true)
                    Text(seat.ready ? strings.party.ready : strings.party.waiting)
                        .font(MarinerTypography.caption)
                }
                .foregroundStyle(seat.ready ? MarinerPalette.accent : MarinerPalette.textMuted)
            }
        }
        .padding(layout.density.cardPadding)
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
        .accessibilityElement(children: .combine)
    }

    private func joinLobby() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.join(id: partyId, client: session.client)
        }
    }

    private func setReady(_ ready: Bool) {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.setReady(id: partyId, ready: ready, client: session.client)
        }
    }

    private func startWatching() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await store.start(id: partyId, client: session.client)
        }
    }
}

/// Confirmation for joining an already-live room. Stays open with its typed
/// error while the join request fails, and disables dismissal while in flight.
private struct MacPartyJoinLiveSheet: View {
    @MarinerStrings private var strings
    @Environment(\.marinerLayout) private var layout
    let isBusy: Bool
    let errorMessage: String?
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            Text(strings.party.joinLiveTitle)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(strings.party.joinLiveBody)
                .font(MarinerTypography.body)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
            if let errorMessage {
                MacPartyNoticeView(
                    text: errorMessage,
                    symbol: "exclamationmark.triangle.fill",
                    tint: MarinerPalette.error
                )
            }
            HStack(spacing: MarinerSpacing.sm) {
                Button(strings.party.joinLive, action: confirm)
                    .buttonStyle(MacPlayerPrimaryButtonStyle())
                    .disabled(isBusy)
                    .accessibilityLabel(strings.party.joinLive)
                Button(strings.party.cancel, action: cancel)
                    .buttonStyle(MacLibrarySecondaryButtonStyle())
                    .disabled(isBusy)
                    .accessibilityLabel(strings.party.cancel)
            }
        }
        .padding(layout.density.screenMargin)
        .frame(minWidth: 420, alignment: .leading)
        .background(MarinerPalette.background)
        .interactiveDismissDisabled(isBusy)
    }
}
