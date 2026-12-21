import MarinerKit
import SwiftUI

/// Content presentation for the party lobby. Only a confirmed end shows the
/// ended state; failures without a snapshot stay retryable.
enum PartyLobbyPresentation: Equatable {
    case loading
    case ended
    case failed(String)
    case lobby

    init(endedReason: String?, hasDetail: Bool, errorMessage: String?) {
        if endedReason != nil {
            self = .ended
        } else if hasDetail {
            self = .lobby
        } else if let errorMessage {
            self = .failed(errorMessage)
        } else {
            self = .loading
        }
    }

    var isStandaloneState: Bool {
        if case .lobby = self { return false }
        return true
    }
}

/// Pure navigation guard for entering a live party from the lobby. Mirrors the
/// WebUI: a cold arrival at an already-live room stays on the lobby, while a
/// member's lobby flipping live (or joining a live room) enters the player
/// once per room transition.
struct PartyLobbyLiveEntry: Equatable {
    private(set) var partyId: String?
    private(set) var arrivalLiveMember = false
    private(set) var navigated = false

    mutating func evaluate(partyId: String, isMember: Bool, isLive: Bool) -> Bool {
        if self.partyId != partyId {
            self.partyId = partyId
            arrivalLiveMember = isMember && isLive
            navigated = false
        }
        guard !navigated, !arrivalLiveMember, isMember, isLive else { return false }
        navigated = true
        return true
    }
}

/// Watch-party lobby: seat stack, ready gate, start/join/leave actions and a
/// light poll so seat presence and the live transition stay fresh.
struct PartyLobbyView: View {
    @MarinerStrings private var strings
    let partyId: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var store = PartiesStore()
    @State private var showJoinLiveConfirm = false
    @State private var lastItemId: String?
    @State private var membershipLost = false
    @State private var liveEntry = PartyLobbyLiveEntry()
    @State private var showsLivePlayer = false

    private var presentation: PartyLobbyPresentation {
        PartyLobbyPresentation(
            endedReason: store.endedReason,
            hasDetail: store.detail != nil,
            errorMessage: store.errorMessage
        )
    }

    private var myUserId: String {
        session.currentSession?.user.id ?? ""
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
        MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState) {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.party.title)
        .task(id: partyId) {
            await store.loadDetail(id: partyId, client: client)
            guard !Task.isCancelled else { return }
            lastItemId = store.detail?.itemId ?? lastItemId
            syncStream()
            while !Task.isCancelled && store.endedReason == nil {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard !Task.isCancelled, store.endedReason == nil else { return }
                if store.detail != nil && !store.isStreaming && !store.isLoading {
                    await store.refreshDetail(id: partyId, client: client)
                    lastItemId = store.detail?.itemId ?? lastItemId
                }
            }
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
        .onChange(of: store.detail?.itemId) { _, itemId in
            if let itemId { lastItemId = itemId }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .onChange(of: liveEntryTrigger, initial: true) { _, _ in
            handleLiveEntry()
        }
        .navigationDestination(isPresented: $showsLivePlayer) {
            PartyLivePlayerView(partyId: partyId, client: client)
        }
        .onDisappear {
            store.stopStream()
        }
        .sheet(isPresented: $showJoinLiveConfirm) {
            JoinLiveConfirmationSheet(
                isBusy: store.isActing,
                errorMessage: store.actionError,
                cancel: {
                    guard !store.isActing else { return }
                    showJoinLiveConfirm = false
                },
                confirm: {
                    Task {
                        await store.join(id: partyId, client: client)
                        if store.detail?.seat(for: myUserId) != nil
                            || store.endedReason != nil
                            || store.authExpired {
                            showJoinLiveConfirm = false
                        }
                    }
                }
            )
        }
    }

    private struct LiveEntryTrigger: Equatable {
        let partyId: String?
        let isMember: Bool
        let isLive: Bool
        let hasViewer: Bool
    }

    private var liveEntryTrigger: LiveEntryTrigger {
        let detail = store.detail
        let viewerId = myUserId
        return LiveEntryTrigger(
            partyId: detail?.id,
            isMember: detail.map { $0.seat(for: viewerId) != nil } ?? false,
            isLive: detail?.isLive ?? false,
            hasViewer: !viewerId.isEmpty
        )
    }

    private func handleLiveEntry() {
        guard let detail = store.detail, !myUserId.isEmpty else { return }
        var policy = liveEntry
        let shouldEnter = policy.evaluate(
            partyId: detail.id,
            isMember: detail.seat(for: myUserId) != nil,
            isLive: detail.isLive
        )
        liveEntry = policy
        if shouldEnter {
            showsLivePlayer = true
        }
    }

    private func syncStream() {
        if shouldStream {
            store.startStream(id: partyId, viewerId: myUserId, client: client)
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
            MarinerMessageView(
                title: strings.party.couldNotLoad,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.loadDetail(id: partyId, client: client) } }
            )
        case .loading:
            LoadingStateView(label: strings.common.loading)
        case .lobby:
            if let detail = store.detail {
                lobby(detail)
            }
        }
    }

    private var endedState: some View {
        VStack(spacing: 0) {
            MarinerMessageView(
                title: strings.party.partyEnded,
                message: strings.party.endedNote
            )
            if let lastItemId {
                NavigationLink(value: AppRoute.item(lastItemId)) {
                    Text(strings.party.backToTitle)
                }
                .buttonStyle(SecondaryButtonStyle())
                .padding(.horizontal, 32)
            }
        }
    }

    private func leaveParty() {
        Task {
            await store.leave(id: partyId, client: client)
            if store.detail == nil && !store.authExpired && store.endedReason == nil {
                store.stopStream()
                dismiss()
            }
        }
    }

    @ViewBuilder
    private func lobby(_ detail: PartyDetail) -> some View {
        let mySeat = detail.seat(for: myUserId)
        let isMember = mySeat != nil
        let gate = PartyPresence.readyGate(seats: detail.seats, viewerId: myUserId)
        let watching = PartyPresence.watchingCount(seats: detail.seats)

        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                RemoteImage(path: detail.posterUrl, client: client)
                    .frame(width: 84, height: 124)
                    .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                            .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                    )
                VStack(alignment: .leading, spacing: 6) {
                    Text(detail.itemTitle)
                        .font(MarinerTypography.sectionTitle)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        PartyAvatarView(
                            name: detail.createdBy.displayName,
                            avatarKey: detail.createdBy.avatarKey,
                            client: client,
                            size: 28
                        )
                        Text(strings.partyStartedBy(detail.createdBy.displayName))
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Text(detail.isLive ? strings.party.live : strings.party.lobby)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(detail.isLive ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                            .padding(.horizontal, MarinerSpacing.sm)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(
                                    detail.isLive
                                        ? MarinerPalette.accent
                                        : MarinerPalette.surfaceContainerHigh
                                )
                            )
                        if isMember {
                            Text(strings.partyWatching(watching))
                                .font(.caption)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            if membershipLost && !isMember {
                noticeRow(strings.party.notAMember, symbol: "person.crop.circle.badge.exclamationmark")
            }

            VStack(spacing: 8) {
                ForEach(detail.seats) { seat in
                    seatRow(seat, isMe: seat.userId == myUserId, isLive: detail.isLive)
                }
            }

            if let actionError = store.actionError {
                noticeRow(actionError, symbol: "exclamationmark.triangle.fill", tint: MarinerPalette.error)
            }

            if isMember && !detail.isLive {
                VStack(spacing: 10) {
                    Text(
                        gate.everyoneReady
                            ? strings.party.everyoneReady
                            : strings.partySeatsReady(gate.readyCount, gate.presentCount)
                    )
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)

                    if let mySeat {
                        Button {
                            Task {
                                await store.setReady(id: partyId, ready: !mySeat.ready, client: client)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: mySeat.ready ? "checkmark" : "hand.raised.fill")
                                    .accessibilityHidden(true)
                                Text(mySeat.ready ? strings.party.ready : strings.party.markReady)
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(store.isActing)
                    }

                    Button {
                        Task { await store.start(id: partyId, client: client) }
                    } label: {
                        HStack(spacing: 8) {
                            if store.isActing {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(MarinerPalette.onPrimary)
                            }
                            Text(strings.party.startWatching)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(store.isActing || !gate.everyoneReady)

                    if gate.presentCount < 2 {
                        Text(strings.party.waitingForOthers)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                    } else if !gate.everyoneReady {
                        Text(strings.party.waitingForReady)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }

                    Button(strings.party.leave) {
                        leaveParty()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(store.isActing)
                }
            }

            if isMember && detail.isLive {
                VStack(spacing: 10) {
                    NavigationLink(value: AppRoute.partyPlayer(id: partyId)) {
                        HStack(spacing: 8) {
                            Image(systemName: "play.fill")
                                .accessibilityHidden(true)
                            Text(strings.party.backToWatching)
                        }
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                .fill(MarinerPalette.accent)
                        )
                    }
                    .buttonStyle(.plain)
                    Button(strings.party.leave) {
                        leaveParty()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(store.isActing)
                }
            }

            if !isMember {
                Button {
                    if detail.isLive {
                        store.clearActionError()
                        showJoinLiveConfirm = true
                    } else {
                        Task { await store.join(id: partyId, client: client) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if store.isActing {
                            ProgressView()
                                .controlSize(.small)
                                .tint(MarinerPalette.onPrimary)
                        } else {
                            Image(systemName: "person.badge.plus")
                                .accessibilityHidden(true)
                        }
                        Text(strings.party.join)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(store.isActing)
            }
        }
    }

    private func noticeRow(
        _ text: String,
        symbol: String,
        tint: Color = MarinerPalette.warning
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MarinerSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(tint.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(tint.opacity(0.4), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private func seatRow(_ seat: PartySeat, isMe: Bool, isLive: Bool) -> some View {
        let present = PartyPresence.isPresent(seat, viewerId: myUserId)
        return HStack(spacing: 12) {
            PartyAvatarView(
                name: seat.displayName,
                avatarKey: seat.avatarKey,
                client: client,
                size: 38
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(seat.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    if isMe {
                        Text("(\(strings.party.you))")
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: present ? "dot.radiowaves.left.and.right" : "moon.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                    Text(present ? strings.party.online : strings.party.away)
                        .font(.caption2)
                }
                .foregroundStyle(present ? MarinerPalette.accent : MarinerPalette.warning)
            }
            Spacer(minLength: 8)
            if !isLive {
                HStack(spacing: 4) {
                    Image(systemName: seat.ready ? "checkmark.circle.fill" : "clock")
                        .font(.caption)
                        .accessibilityHidden(true)
                    Text(seat.ready ? strings.party.ready : strings.party.waiting)
                        .font(.caption)
                }
                .foregroundStyle(seat.ready ? MarinerPalette.accent : MarinerPalette.textMuted)
            }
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
}

/// Confirmation for joining an already-live room. Stays open with its typed
/// error while the join request fails, and disables dismissal while in flight.
private struct JoinLiveConfirmationSheet: View {
    @MarinerStrings private var strings
    @Environment(\.marinerLayout) private var layout
    let isBusy: Bool
    let errorMessage: String?
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                    Text(strings.party.joinLiveBody)
                        .font(MarinerTypography.body)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    if let errorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(MarinerPalette.error)
                                .accessibilityHidden(true)
                            Text(errorMessage)
                                .font(MarinerTypography.footnote)
                                .foregroundStyle(MarinerPalette.error)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Button {
                        confirm()
                    } label: {
                        HStack(spacing: 8) {
                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(MarinerPalette.onPrimary)
                            }
                            Text(strings.party.joinLive)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isBusy)
                    Button {
                        cancel()
                    } label: {
                        Text(strings.party.cancel)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .frame(maxWidth: .infinity)
                    .disabled(isBusy)
                }
                .padding(layout.density.screenMargin)
            }
            .marinerScreenBackground()
            .navigationTitle(strings.party.joinLiveTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.party.cancel) { cancel() }
                        .disabled(isBusy)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isBusy)
    }
}
