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
    @Environment(PlayerSession.self) private var player
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var receivesKeyPresses: Bool
    @State private var model: PartyLivePlayerModel
    @State private var ownershipToken = PlayerSession.LivePartyToken()
    @State private var pip = PictureInPictureController()
    @State private var showChat = false
    @State private var showSettings = false
    @State private var showLeaveConfirm = false
    @State private var isLeaving = false
    @State private var showsVolumePopover = false
    @State private var chrome = PlayerChromeVisibility()
    @State private var isScrubbing = false
    @State private var bottomChromeHeight: CGFloat = 0
    @State private var topBarHeight: CGFloat = 0

    private var compactHeight: Bool { verticalSizeClass == .compact }

    private var chromeContext: PlayerChromeVisibility.Context {
        PlayerChromeVisibility.Context(
            isReady: model.phase == .ready,
            isPlaying: model.isPlaying,
            isBuffering: model.isBuffering,
            isScrubbing: isScrubbing,
            presentsSettings: showSettings,
            presentsChat: showChat,
            confirmsLeave: showLeaveConfirm,
            isLeaving: isLeaving,
            presentsVolumePopover: showsVolumePopover,
            voiceOverEnabled: voiceOver,
            switchControlEnabled: switchControl
        )
    }

    private var allowsAutoHide: Bool { chromeContext.allowsAutoHide }
    private var controlsHidden: Bool { chrome.isHidden && allowsAutoHide }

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
                if model.isBuffering && !model.hasStartedPlayback {
                    bufferingOverlay
                } else {
                    if allowsAutoHide {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                chrome.toggleByBackgroundTap(canAutoHide: allowsAutoHide)
                                receivesKeyPresses = true
                            }
                            .accessibilityHidden(true)
                    }
                    subtitleOverlay
                    if !model.isPlaying && !model.isBuffering && !isLeaving {
                        pausedCard
                    }
                    if model.isBuffering {
                        bufferingOverlay
                    }
                    playerControls
                }
            }
        }
        .marinerPlayerFullScreenChrome()
        .focusable()
        .focused($receivesKeyPresses)
        .onAppear { receivesKeyPresses = true }
        .onKeyPress(phases: .down) { press in
            handleKey(press)
        }
        .onChange(of: allowsAutoHide) { _, allowed in
            chrome.sync(canAutoHide: allowed)
        }
        .task(id: chrome.hideTaskToken(canAutoHide: allowsAutoHide)) {
            guard allowsAutoHide, !chrome.isHidden else { return }
            do {
                try await Task.sleep(for: PlayerChromeVisibility.autoHideDelay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            chrome.hideAfterDelay(canAutoHide: allowsAutoHide)
        }
        .animation(
            layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion),
            value: controlsHidden
        )
        .task {
            guard !Task.isCancelled else { return }
            guard beginOwnedPartyLive() else { return }
            guard !Task.isCancelled else {
                _ = endOwnedPartyLive()
                return
            }
            await model.load(viewerId: session.currentSession?.user.id)
        }
        .onDisappear {
            _ = endOwnedPartyLive()
        }
        .onChange(of: showChat) { _, open in
            model.setChatOpen(open)
            if !open { receivesKeyPresses = true }
        }
        .onChange(of: showSettings) { _, open in
            if !open { receivesKeyPresses = true }
        }
        .onChange(of: showLeaveConfirm) { _, open in
            if !open { receivesKeyPresses = true }
        }
        .onChange(of: showsVolumePopover) { _, open in
            if !open { receivesKeyPresses = true }
        }
        .onChange(of: model.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .sheet(isPresented: $showChat) {
            PartyChatView(
                model: model,
                myUserId: session.currentSession?.user.id ?? ""
            )
        }
        .sheet(isPresented: $showSettings) {
            PartySettingsSheet(model: model)
        }
        .confirmationDialog(
            strings.party.leaveConfirmTitle,
            isPresented: $showLeaveConfirm,
            titleVisibility: .visible
        ) {
            Button(strings.party.leave, role: .destructive) {
                leave()
            }
            Button(strings.party.cancel, role: .cancel) {}
        } message: {
            Text(strings.party.leaveConfirmBody)
        }
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if let text = model.activeSubtitleText {
            SubtitleOverlayView(
                text: text,
                style: model.subtitleStyle,
                reservedTop: topBarHeight + MarinerSpacing.sm,
                reservedBottom: bottomChromeHeight + MarinerSpacing.sm
            )
        }
    }

    private var loadingOverlay: some View {
        PlayerLoadingView(
            label: strings.player.starting,
            accessibilityLabel: strings.player.preparingAccessibility
        )
        .padding(layout.density.screenMargin)
    }

    private var bufferingOverlay: some View {
        PlayerLoadingView(
            label: strings.player.bufferingAccessibility,
            accessibilityLabel: strings.player.bufferingAccessibility,
            compact: true
        )
        .padding(layout.density.screenMargin)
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
            if let pausedBy {
                PartyAvatarView(
                    name: pausedBy.displayName,
                    avatarKey: pausedBy.avatarKey,
                    client: client,
                    size: 44
                )
            } else {
                Image(systemName: "pause.circle.fill")
                    .font(MarinerTypography.iconHero)
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                chrome.noteInteraction()
                Task { await model.togglePlayback() }
            } label: {
                HStack(spacing: 6) {
                    if model.controlPending {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MarinerPalette.onPrimary)
                    } else {
                        Image(systemName: "play.fill")
                            .accessibilityHidden(true)
                    }
                    Text(strings.party.resumeTogether)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .frame(maxWidth: 240)
            .disabled(model.controlPending)
        }
        .padding(layout.density.screenMargin)
        .frame(maxWidth: 320)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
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
            Button(strings.common.close, action: closeWithoutLeave)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(layout.density.detailSpacing)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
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
            Button(strings.common.close, action: closeWithoutLeave)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(layout.density.detailSpacing)
        .frame(maxWidth: 340)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .padding(.horizontal, layout.density.detailSpacing)
    }

    private var playerControls: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, layout.density.screenMargin - 4)
                .padding(.top, MarinerSpacing.md)
                .opacity(controlsHidden ? 0 : 1)
                .allowsHitTesting(!controlsHidden)
                .accessibilityHidden(controlsHidden)
                .simultaneousGesture(TapGesture().onEnded { chrome.noteInteraction() })
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    if abs(topBarHeight - height) > 0.5 {
                        topBarHeight = height
                    }
                }

            Spacer(minLength: 0)

            if !reduceMotion && !model.visibleReactions.isEmpty {
                PartyReactionFlyOver(reactions: model.visibleReactions)
                    .padding(.bottom, MarinerSpacing.sm)
            }

            if !model.toasts.isEmpty {
                VStack(alignment: .trailing, spacing: MarinerSpacing.sm) {
                    ForEach(model.toasts) { toast in
                        Button {
                            chrome.noteInteraction()
                            model.dismissToast(id: toast.id)
                            showChat = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "bubble.left.fill")
                                    .font(MarinerTypography.captionSemibold)
                                    .foregroundStyle(MarinerPalette.accent)
                                    .accessibilityHidden(true)
                                Text(strings.partyChatPreview(toast.displayName, toast.body))
                                    .font(MarinerTypography.footnoteSemibold)
                                    .foregroundStyle(MarinerPalette.textFoam)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, MarinerSpacing.md)
                            .padding(.vertical, MarinerSpacing.sm)
                            .background(Capsule().fill(MarinerPalette.surfaceContainer))
                            .overlay(
                                Capsule().stroke(MarinerPalette.outlineVariant.opacity(0.5), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: 300, alignment: .trailing)
                        .accessibilityLabel(strings.partyChatPreview(toast.displayName, toast.body))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.bottom, MarinerSpacing.sm)
            }

            if let error = model.actionError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, MarinerSpacing.compact)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                            .fill(MarinerPalette.surfaceContainer)
                    )
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.bottom, MarinerSpacing.sm)
            }

            bottomChrome
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.bottom, MarinerSpacing.xxl)
                .opacity(controlsHidden ? 0 : 1)
                .allowsHitTesting(!controlsHidden)
                .accessibilityHidden(controlsHidden)
                .simultaneousGesture(TapGesture().onEnded { chrome.noteInteraction() })
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    if abs(bottomChromeHeight - height) > 0.5 {
                        bottomChromeHeight = height
                    }
                }
        }
    }

    /// Skip marker pill and transport controls occupy one measured bottom
    /// band, so the pill follows Dynamic Type height, never collides with the
    /// volume/transport row and lets low subtitles reserve the exact space.
    private var bottomChrome: some View {
        VStack(spacing: compactHeight ? MarinerSpacing.xs : MarinerSpacing.sm) {
            if let marker = model.activeSkipMarker, let end = marker.endSeconds {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    SkipMarkerPillButton(marker: marker, fill: panelFill) {
                        chrome.noteInteraction()
                        Task { await model.skipMarker(marker) }
                    }
                }
                .id(end)
            }
            bottomControls
        }
    }

    @ViewBuilder
    private var topBar: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                HStack(spacing: MarinerSpacing.sm) {
                    leaveButton
                    Spacer(minLength: 0)
                    participantCluster
                    chatButton
                    settingsButton
                }
                topBarLiveTitle
            }
        } else {
            HStack(spacing: MarinerSpacing.sm) {
                leaveButton
                topBarLiveTitle
                Spacer(minLength: 6)
                participantCluster
                chatButton
                settingsButton
            }
        }
    }

    private var leaveButton: some View {
        Button {
            chrome.noteInteraction()
            showLeaveConfirm = true
        } label: {
            Group {
                if isLeaving {
                    ProgressView()
                        .tint(MarinerPalette.onMedia)
                } else {
                    PlayerSymbolView(systemName: "xmark", size: 20)
                        .foregroundStyle(MarinerPalette.onMedia)
                }
            }
            .frame(width: 44, height: 44)
            .background(Circle().fill(controlFill))
        }
        .buttonStyle(.plain)
        .disabled(isLeaving)
        .accessibilityLabel(strings.party.leaveParty)
    }

    private var topBarLiveTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(strings.party.live)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(MarinerPalette.accent)
                if model.isSynced {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(MarinerPalette.accent)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(strings.party.synced)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MarinerPalette.onMedia)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(controlFill))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(strings.party.synced)
                }
            }
            Text(model.detail?.itemTitle ?? "")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MarinerPalette.onMedia)
                .lineLimit(2)
                .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.65 : 0.85)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chatButton: some View {
        Button {
            chrome.noteInteraction()
            showChat = true
        } label: {
            PlayerSymbolView(systemName: "bubble.left.and.bubble.right.fill", size: 20)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
                .background(Circle().fill(controlFill))
                .overlay(alignment: .topTrailing) {
                    if model.unreadChatCount > 0 {
                        Text("\(min(model.unreadChatCount, 99))")
                            .font(MarinerTypography.caption2.weight(.bold))
                            .foregroundStyle(MarinerPalette.onPrimary)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 18, minHeight: 18)
                            .background(Capsule().fill(MarinerPalette.accent))
                            .offset(x: 2, y: -2)
                            .accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            model.unreadChatCount > 0
                ? strings.partyChatOpenUnread(model.unreadChatCount)
                : strings.party.chatOpen
        )
    }

    private var settingsButton: some View {
        Button {
            chrome.noteInteraction()
            showSettings = true
        } label: {
            PlayerSymbolView(systemName: "gearshape", size: 20)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
                .background(Circle().fill(controlFill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.player.settings)
    }

    @ViewBuilder
    private var participantCluster: some View {
        if let detail = model.detail, detail.isLive {
            HStack(spacing: 5) {
                if horizontalSizeClass == .regular, !typeSize.isAccessibilitySize {
                    HStack(spacing: -8) {
                        ForEach(Array(model.connectedSeats.prefix(4))) { seat in
                            PartyAvatarView(
                                name: seat.displayName,
                                avatarKey: seat.avatarKey,
                                client: client,
                                size: 26
                            )
                            .overlay(Circle().stroke(MarinerPalette.surfaceContainerLowest, lineWidth: 1.5))
                        }
                    }
                }
                HStack(spacing: 3) {
                    PlayerSymbolView(systemName: "person.2.fill", size: 12)
                    Text("\(model.watchingCount)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(MarinerPalette.onMedia)
                .padding(.horizontal, 7)
                .frame(minHeight: 26)
                .background(Capsule().fill(controlFill))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(strings.partyWatching(model.watchingCount))
        }
    }

    private var bottomControls: some View {
        PartyLiveTransportControlsView(
            model: model,
            client: client,
            pip: pip,
            compactHeight: compactHeight,
            isLeaving: isLeaving,
            isScrubbing: $isScrubbing,
            showsVolumePopover: $showsVolumePopover,
            onInteraction: { chrome.noteInteraction() }
        )
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let context = PlayerKeyboardMap.Context(
            isReady: model.phase == .ready,
            isLeaving: isLeaving,
            hasModalPresentation: showChat || showSettings || showLeaveConfirm || showsVolumePopover,
            hasActiveSkipMarker: model.activeSkipMarker != nil,
            isPictureInPictureSupported: pip.isSupported
        )
        guard let shortcut = PlayerKeyboardMap.guardedShortcut(
            for: press.key,
            characters: press.characters,
            modifiers: press.modifiers,
            context: context
        ) else { return .ignored }
        switch shortcut {
        case .togglePlayback:
            Task { await model.togglePlayback() }
        case let .seekBackward(seconds):
            Task { await model.skip(by: -seconds) }
        case let .seekForward(seconds):
            Task { await model.skip(by: seconds) }
        case .volumeUp:
            model.adjustVolume(by: PlayerKeyboardMap.volumeStepPercent)
        case .volumeDown:
            model.adjustVolume(by: -PlayerKeyboardMap.volumeStepPercent)
        case .toggleMute:
            model.toggleMute()
        case .skipMarker:
            guard let marker = model.activeSkipMarker else { return .ignored }
            Task { await model.skipMarker(marker) }
        case .togglePictureInPicture:
            guard pip.isSupported else { return .ignored }
            pip.toggle()
        case .toggleFullScreen:
            // The live player is already full-bleed; never fake fullscreen.
            return .ignored
        case .close:
            chrome.noteInteraction()
            showLeaveConfirm = true
            return .handled
        }
        chrome.noteInteraction()
        receivesKeyPresses = true
        return .handled
    }

    private var panelFill: Color {
        layout.chrome.usesSolidChrome || reduceTransparency
            ? MarinerPalette.mediaControlBacking
            : MarinerPalette.overlayScrim
    }

    private var controlFill: Color {
        layout.chrome.usesSolidChrome || reduceTransparency
            ? MarinerPalette.mediaControlBacking
            : MarinerPalette.overlayScrim.opacity(0.85)
    }

    @discardableResult
    private func beginOwnedPartyLive() -> Bool {
        let model = model
        let pip = pip
        return player.beginPartyLive(
            partyId: partyId,
            client: client,
            token: ownershipToken,
            stopLocal: {
                pip.stop()
                model.tearDown()
            },
            leaveAsync: {
                _ = model.beginLeaveAfterTearDown()
            }
        )
    }

    /// Stops this view's local live audio, PiP and remote integration
    /// synchronously before the shell lease clears. Only the current owner
    /// schedules one asynchronous room leave; stale or unclaimed views clean
    /// up locally and never leave for the successor.
    @discardableResult
    private func endOwnedPartyLive() -> Bool {
        let released = player.endPartyLive(
            partyId: partyId,
            client: client,
            token: ownershipToken
        )
        if !released {
            pip.stop()
            model.tearDown()
        }
        return released
    }

    private func closeWithoutLeave() {
        _ = endOwnedPartyLive()
        dismiss()
    }

    private func leave() {
        guard !isLeaving else { return }
        isLeaving = true
        _ = endOwnedPartyLive()
        dismiss()
    }
}
