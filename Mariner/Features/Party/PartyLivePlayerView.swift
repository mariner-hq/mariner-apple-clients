import MarinerKit
import SwiftUI

/// Live watch-party player. The server owns the timeline: controls post to
/// the party control endpoint and SSE transport events steer AVPlayer.
struct PartyLivePlayerView: View {
    @MarinerStrings private var strings
    let partyId: String
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerLayout) private var layout
    @State private var model: PartyLivePlayerModel
    @State private var pip = PictureInPictureController()
    @State private var showChat = false

    init(partyId: String, client: MarinerClient) {
        self.partyId = partyId
        self.client = client
        _model = State(initialValue: PartyLivePlayerModel(partyId: partyId, client: client))
    }

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerLowest
                .ignoresSafeArea()
            PlayerSurfaceView(player: model.avPlayer) { layer in
                pip.attach(layer: layer)
            }
            .ignoresSafeArea()

            switch model.phase {
            case .loading:
                loadingOverlay
            case .ended:
                endedOverlay
            case let .failed(message):
                errorOverlay(message: message)
            case .ready:
                if model.isBuffering {
                    bufferingOverlay
                }
                if !model.isPlaying && !model.isBuffering {
                    pausedCard
                }
                playerControls
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden(true)
        .task {
            await model.load(viewerId: session.currentSession?.user.id)
        }
        .onDisappear {
            pip.stop()
            Task { await model.leaveAndTearDown() }
        }
        .onChange(of: model.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .sheet(isPresented: $showChat) {
            PartyChatView(model: model)
        }
    }

    private var loadingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(MarinerPalette.accent)
                .controlSize(.large)
            Text(strings.player.starting)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
        }
        .padding(layout.density.screenMargin)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(panelFill)
        )
    }

    private var bufferingOverlay: some View {
        ProgressView()
            .tint(MarinerPalette.onMedia)
            .controlSize(.large)
            .padding(18)
            .background(Circle().fill(panelFill))
            .accessibilityLabel(strings.player.bufferingAccessibility)
    }

    private var pausedCard: some View {
        let myId = session.currentSession?.user.id
        let pausedBy = model.detail?.transport?.pausedBy
        let title: String = {
            guard let pausedBy else { return strings.party.pausedTitle }
            if pausedBy.userId == myId { return strings.party.youPaused }
            return String(format: strings.party.pausedByFormat, pausedBy.displayName)
        }()
        return VStack(spacing: 12) {
            Image(systemName: "pause.circle.fill")
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.onMedia)
            Text(title)
                .font(.headline)
                .foregroundStyle(MarinerPalette.onMedia)
                .multilineTextAlignment(.center)
            Button {
                Task { await model.togglePlayback() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                    Text(strings.party.resumeTogether)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .frame(maxWidth: 220)
        }
        .padding(layout.density.screenMargin)
        .frame(maxWidth: 320)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(panelFill)
        )
        .padding(.horizontal, layout.density.detailSpacing)
    }

    private var endedOverlay: some View {
        VStack(spacing: 12) {
            Text(strings.party.partyEnded)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(strings.party.endedNote)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
            Button(strings.common.close, action: close)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(layout.density.detailSpacing)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(panelFill)
        )
        .padding(.horizontal, layout.density.detailSpacing)
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 12) {
            Text(strings.player.couldNotPlay)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
            Button(strings.common.close, action: close)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(layout.density.detailSpacing)
        .frame(maxWidth: 340)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(panelFill)
        )
        .padding(.horizontal, layout.density.detailSpacing)
    }

    private var playerControls: some View {
        VStack {
            HStack(spacing: 10) {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(MarinerTypography.heading)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(controlFill))
                }
                .accessibilityLabel(strings.player.closePlayer)

                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.party.live)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(MarinerPalette.accent)
                    Text(model.detail?.itemTitle ?? "")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.onMedia)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if pip.isSupported {
                    Button {
                        pip.toggle()
                    } label: {
                        Image(systemName: pip.isActive ? "pip.exit" : "pip.enter")
                            .font(MarinerTypography.bodySemibold)
                            .foregroundStyle(MarinerPalette.onMedia)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(MarinerPalette.overlayScrim))
                    }
                    .accessibilityLabel(strings.player.pictureInPicture)
                }
                AirPlayRouteButton()
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(strings.player.airPlay)
                Button {
                    showChat = true
                } label: {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(controlFill))
                }
                .accessibilityLabel(strings.party.chatTitle)
            }
            .padding(.horizontal, layout.density.screenMargin - 4)
            .padding(.top, MarinerSpacing.md)

            Spacer()

            if let error = model.actionError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .padding(.horizontal, MarinerSpacing.compact)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                            .fill(panelFill)
                    )
            }

            HStack(spacing: 24) {
                Button {
                    Task { await model.skip(by: -10) }
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(MarinerTypography.iconTitle2)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(strings.player.goBack10)

                Button {
                    Task { await model.togglePlayback() }
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(MarinerTypography.iconTitle)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .frame(width: 64, height: 64)
                        .background(Circle().fill(controlFill))
                }
                .accessibilityLabel(model.isPlaying ? strings.common.pause : strings.common.play)

                Button {
                    Task { await model.skip(by: 10) }
                } label: {
                    Image(systemName: "goforward.10")
                        .font(MarinerTypography.iconTitle2)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(strings.player.goForward10)
            }

            Text("\(MediaFormatting.clockText(seconds: model.position)) / \(MediaFormatting.clockText(seconds: model.duration))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(MarinerPalette.onMedia)
                .padding(.horizontal, MarinerSpacing.md)
                .padding(.vertical, 5)
                .background(Capsule().fill(MarinerPalette.overlayScrim))
                .padding(.top, 6)
                .padding(.bottom, MarinerSpacing.xxl)
        }
    }

    private var panelFill: Color {
        layout.chrome.usesSolidChrome ? MarinerPalette.surfaceContainer : MarinerPalette.overlayScrim
    }

    private var controlFill: Color {
        layout.chrome.usesSolidChrome
            ? MarinerPalette.surfaceContainerHigh
            : MarinerPalette.overlayScrim.opacity(0.85)
    }

    private func close() {
        Task {
            await model.leaveAndTearDown()
            dismiss()
        }
    }
}

/// Room chat sheet: message ring, text composer and the server's reaction strip.
private struct PartyChatView: View {
    @MarinerStrings private var strings
    let model: PartyLivePlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @State private var draft = ""
    @State private var isSending = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let reactions = ["❤️", "🔥", "😂", "👍", "😮", "😢", "😍", "🙏", "🎉", "😅"]
    private let columns = [GridItem(.adaptive(minimum: 44), spacing: 8)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(model.detail?.recentChat ?? []) { message in
                                messageRow(message)
                                    .id(message.id)
                            }
                        }
                        .padding(MarinerSpacing.lg)
                    }
                    .onChange(of: model.detail?.recentChat.last?.id) { _, id in
                        if let id {
                            withAnimation(layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion)) {
                                proxy.scrollTo(id, anchor: .bottom)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)

                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(reactions, id: \.self) { emoji in
                        Button(emoji) {
                            Task { await model.sendReaction(emoji) }
                        }
                        .font(.title3)
                        .frame(minHeight: 44)
                        .accessibilityLabel(emoji)
                    }
                }
                .padding(.horizontal, MarinerSpacing.md)
                .padding(.vertical, 6)

                HStack(spacing: 8) {
                    TextField(strings.party.chatPlaceholder, text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, MarinerSpacing.md)
                        .padding(.vertical, MarinerSpacing.ten)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                .fill(MarinerPalette.surfaceContainer)
                        )
                    Button {
                        send()
                    } label: {
                        Text(strings.party.send)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .frame(width: 88)
                    .disabled(isSending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(MarinerSpacing.md)
            }
            .marinerScreenBackground()
            .navigationTitle(strings.party.chatTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func messageRow(_ message: PartyChatMessage) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if message.kind == "reaction" {
                Text(message.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textMuted)
                    .padding(.top, 1)
                Text(message.body)
                    .font(.title3)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MarinerPalette.accent)
                    Text(message.body)
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(MarinerSpacing.ten)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .accessibilityElement(children: .combine)
    }

    private func send() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isSending else { return }
        isSending = true
        draft = ""
        Task {
            await model.sendChat(text)
            isSending = false
        }
    }
}
