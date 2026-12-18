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
        store.detail?.seat(for: myUserId) != nil
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState) {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.party.title)
        .task(id: partyId) {
            await store.loadDetail(id: partyId, client: client)
            guard !Task.isCancelled else { return }
            if store.detail?.seat(for: myUserId) != nil {
                store.startStream(id: partyId, viewerId: myUserId, client: client)
            }
            while !Task.isCancelled && store.endedReason == nil {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard !Task.isCancelled, store.endedReason == nil else { return }
                if store.detail != nil && !store.isStreaming && !store.isLoading {
                    await store.refreshDetail(id: partyId, client: client)
                }
            }
        }
        .onChange(of: isMember) { _, member in
            if member {
                store.startStream(id: partyId, viewerId: myUserId, client: client)
            } else {
                store.stopStream()
            }
        }
        .onDisappear {
            store.stopStream()
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .confirmationDialog(
            strings.party.joinLiveTitle,
            isPresented: $showJoinLiveConfirm,
            titleVisibility: .visible
        ) {
            Button(strings.party.joinLive) {
                Task { await store.join(id: partyId, client: client) }
            }
            Button(strings.party.leave, role: .cancel) {}
        } message: {
            Text(strings.party.joinLiveBody)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .ended:
            MarinerMessageView(
                title: strings.party.partyEnded,
                message: strings.party.endedNote
            )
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
        let presentSeats = detail.seats.filter { $0.connected || $0.userId == myUserId }
        let readyCount = presentSeats.filter(\.ready).count
        let presentCount = presentSeats.count
        let everyoneReady = presentCount >= 2 && readyCount == presentCount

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
                    Text(strings.partyStartedBy(detail.createdBy.displayName))
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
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
                            let watching = detail.seats.filter(\.connected).count
                            Text(strings.partyWatching(watching))
                                .font(.caption)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            VStack(spacing: 8) {
                ForEach(detail.seats) { seat in
                    seatRow(seat, isMe: seat.userId == myUserId, isLive: detail.isLive)
                }
            }

            if let actionError = store.actionError {
                Text(actionError)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
            }

            if isMember && !detail.isLive {
                VStack(spacing: 10) {
                    Text(
                        everyoneReady
                            ? strings.party.everyoneReady
                            : strings.partySeatsReady(readyCount, presentCount)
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
                                Text(mySeat.ready ? strings.party.ready : strings.party.markReady)
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(store.isActing)
                    }

                    Button {
                        Task { await store.start(id: partyId, client: client) }
                    } label: {
                        Text(strings.party.startWatching)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(store.isActing || !everyoneReady)

                    if presentCount < 2 {
                        Text(strings.party.waitingForOthers)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                    } else if !everyoneReady {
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
                        showJoinLiveConfirm = true
                    } else {
                        Task { await store.join(id: partyId, client: client) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.plus")
                        Text(strings.party.join)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(store.isActing)
            }
        }
    }

    private func seatRow(_ seat: PartySeat, isMe: Bool, isLive: Bool) -> some View {
        let present = seat.connected || isMe
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(seat.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.textFoam)
                        .lineLimit(1)
                    if isMe {
                        Text("(\(strings.party.you))")
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                }
                Text(present ? strings.party.online : strings.party.away)
                    .font(.caption2)
                    .foregroundStyle(present ? MarinerPalette.accent : MarinerPalette.warning)
            }
            Spacer(minLength: 8)
            if !isLive {
                HStack(spacing: 4) {
                    Image(systemName: seat.ready ? "checkmark.circle.fill" : "clock")
                        .font(.caption)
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
