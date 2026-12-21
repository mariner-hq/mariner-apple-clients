import MarinerKit
import SwiftUI

/// Live watch-party player shown as a shell-level full-window overlay. The
/// server owns the timeline: controls post to the party control endpoint and
/// room SSE transport events steer AVPlayer.
struct MacPartyLivePlayerView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let onClose: () -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var model: MacPartyLivePlayerModel
    @State private var chrome: MacPlayerChromeVisibility
    @State private var showChat = false
    @State private var showSettings = false
    @State private var showLeaveConfirm = false
    @State private var isLeaving = false
    @State private var volumePanelState = MacPlayerVolumePanelState()
    @State private var scrubValue: Double?
    @State private var retryTask: Task<Void, Never>?
    @State private var pictureInPicture = MacPictureInPictureController()
    @State private var windowController = MacPlayerWindowController()
    @State private var trickplayLoader = MacTrickplaySpriteLoader()

    init(
        partyId: String,
        session: SessionStore.Session,
        model: MacPartyLivePlayerModel? = nil,
        pictureInPicture: MacPictureInPictureController? = nil,
        windowController: MacPlayerWindowController? = nil,
        chrome: MacPlayerChromeVisibility? = nil,
        onClose: @escaping () -> Void
    ) {
        self.session = session
        self.onClose = onClose
        _model = State(
            initialValue: model ?? MacPartyLivePlayerModel(
                partyId: partyId,
                client: session.client
            )
        )
        _chrome = State(initialValue: chrome ?? MacPlayerChromeVisibility())
        _pictureInPicture = State(
            initialValue: pictureInPicture ?? MacPictureInPictureController()
        )
        _windowController = State(
            initialValue: windowController ?? MacPlayerWindowController()
        )
    }

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerLowest
            if let avPlayer = model.avPlayer {
                MacPlayerSurfaceView(player: avPlayer, pictureInPicture: pictureInPicture)
            }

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
                if !model.isPlaying && !model.isBuffering && !isLeaving {
                    pausedCard
                }
                playerControls
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MarinerPalette.surfaceContainerLowest)
        .background(MacPlayerWindowBridge(controller: windowController))
        .clipped()
        .task {
            guard sessionStore.isCurrent(session.client) else { return }
            await model.load(viewerId: session.user.id)
        }
        .onAppear {
            configureWindowController()
        }
        .onDisappear {
            retryTask?.cancel()
            retryTask = nil
            pictureInPicture.detach()
            model.tearDown()
            windowController.finish()
        }
        .onChange(of: showChat) { _, open in
            model.setChatOpen(open)
        }
        .onChange(of: model.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .ready {
                pictureInPicture.stop()
            }
            model.phaseDidChange(phase)
        }
        .sheet(isPresented: $showChat) {
            MacPartyChatView(model: model, myUserId: session.user.id)
        }
        .sheet(isPresented: $showSettings) {
            MacPartySettingsView(model: model)
        }
        .alert(strings.party.leaveConfirmTitle, isPresented: $showLeaveConfirm) {
            Button(strings.party.leave, role: .destructive) {
                closePlayer()
            }
            Button(strings.party.cancel, role: .cancel) {}
        } message: {
            Text(strings.party.leaveConfirmBody)
        }
    }

    private var loadingOverlay: some View {
        VStack(spacing: MarinerSpacing.md) {
            MacPlayerLoadingMark(phase: .starting)
            Button(strings.common.close, action: closePlayer)
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .disabled(isLeaving)
                .accessibilityLabel(strings.common.close)
        }
        .padding(layout.density.screenMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private var bufferingOverlay: some View {
        MacPlayerLoadingMark(phase: .buffering, compact: true)
            .allowsHitTesting(false)
    }

    private var pausedCard: some View {
        let pausedBy = model.detail?.transport?.pausedBy
        let title: String = {
            guard let pausedBy else { return strings.party.pausedTitle }
            if pausedBy.userId == session.user.id { return strings.party.youPaused }
            return String(format: strings.party.pausedByFormat, pausedBy.displayName)
        }()
        return VStack(spacing: MarinerSpacing.md) {
            if let pausedBy {
                MacPartyAvatarView(
                    name: pausedBy.displayName,
                    avatarKey: pausedBy.avatarKey,
                    client: session.client,
                    size: 44
                )
            } else {
                Image(systemName: "pause.circle.fill")
                    .font(MarinerTypography.iconHero)
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await model.togglePlayback() }
            } label: {
                HStack(spacing: 6) {
                    if model.controlPending {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MarinerPalette.onPrimary)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "play.fill")
                            .accessibilityHidden(true)
                    }
                    Text(strings.party.resumeTogether)
                }
            }
            .buttonStyle(MacPlayerPrimaryButtonStyle())
            .disabled(model.controlPending)
            .accessibilityLabel(strings.party.resumeTogether)
        }
        .padding(layout.density.screenMargin)
        .frame(maxWidth: 340)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .padding(.horizontal, layout.density.detailSpacing)
    }

    private var endedOverlay: some View {
        VStack(spacing: MarinerSpacing.md) {
            Text(strings.party.partyEnded)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            Text(strings.party.endedNote)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.common.close, action: closePlayer)
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .disabled(isLeaving)
                .accessibilityLabel(strings.common.close)
        }
        .padding(layout.density.detailSpacing)
        .frame(maxWidth: 360)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .padding(.horizontal, layout.density.detailSpacing)
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: MarinerSpacing.md) {
            Text(strings.player.couldNotPlay)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: MarinerSpacing.sm) {
                Button(strings.common.tryAgain) {
                    retry()
                }
                .buttonStyle(MacPlayerPrimaryButtonStyle())
                .disabled(isLeaving)
                .accessibilityLabel(strings.common.tryAgain)
                Button(strings.common.close, action: closePlayer)
                    .buttonStyle(MacLibrarySecondaryButtonStyle())
                    .disabled(isLeaving)
                    .accessibilityLabel(strings.common.close)
            }
        }
        .padding(layout.density.detailSpacing)
        .frame(maxWidth: 380)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .padding(.horizontal, layout.density.detailSpacing)
    }

    private var playerControls: some View {
        MacPlayerChromeSurface(
            visibility: chrome,
            canAutoHide: canAutoHide,
            onToggleFullScreen: windowController.fullScreenAvailable ? {
                noteInteraction()
                windowController.toggleFullScreen()
            } : nil
        ) { isChromeHidden in
            playerControlsContent(isChromeHidden: isChromeHidden)
        }
    }

    private func playerControlsContent(isChromeHidden: Bool) -> some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, layout.density.screenMargin - 4)
                .padding(.top, MarinerSpacing.md)
                .macPlayerChromeHidden(isChromeHidden)

            Spacer(minLength: 0)

            if !reduceMotion && layout.motion.allowsMotion && !model.visibleReactions.isEmpty {
                MacPartyReactionFlyOver(reactions: model.visibleReactions)
                    .padding(.bottom, MarinerSpacing.sm)
            }

            if !model.toasts.isEmpty {
                VStack(alignment: .trailing, spacing: MarinerSpacing.sm) {
                    ForEach(model.toasts) { toast in
                        Button {
                            noteInteraction()
                            model.dismissToast(id: toast.id)
                            showChat = true
                        } label: {
                            HStack(spacing: MarinerSpacing.sm) {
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
                                Capsule().stroke(
                                    MarinerPalette.outlineVariant.opacity(0.5),
                                    lineWidth: 1
                                )
                            )
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: 300, alignment: .trailing)
                        .accessibilityLabel(
                            strings.partyChatPreview(toast.displayName, toast.body)
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.bottom, MarinerSpacing.sm)
            }

            if let error = model.actionError {
                Text(error)
                    .font(MarinerTypography.footnote)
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
                    .accessibilityLabel(error)
            }

            if !model.isBuffering,
               let marker = model.activeSkipMarker,
               let end = marker.endSeconds {
                HStack {
                    Spacer(minLength: 0)
                    MacPlayerSkipMarkerPill(marker: marker, fill: panelFill) {
                        noteInteraction()
                        Task { await model.skipMarker(marker) }
                    }
                }
                .id(end)
                .padding(.horizontal, layout.density.screenMargin - 4)
                .padding(.bottom, MarinerSpacing.sm)
            }

            bottomControls
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.bottom, MarinerSpacing.xxl)
                .macPlayerChromeHidden(isChromeHidden)
        }
    }

    private var topBar: some View {
        HStack(spacing: MarinerSpacing.ten) {
            Button {
                noteInteraction()
                showLeaveConfirm = true
            } label: {
                Group {
                    if isLeaving {
                        ProgressView()
                            .tint(MarinerPalette.onMedia)
                    } else {
                        Image(systemName: "xmark")
                            .font(MarinerTypography.heading)
                            .foregroundStyle(MarinerPalette.onMedia)
                    }
                }
                .frame(width: 44, height: 44)
                .background(Circle().fill(controlFill))
            }
            .buttonStyle(.plain)
            .disabled(isLeaving)
            .accessibilityLabel(strings.party.leaveParty)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(strings.party.live)
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(MarinerPalette.accent)
                    if model.isSynced {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(MarinerPalette.accent)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(strings.party.synced)
                                .font(MarinerTypography.captionSemibold)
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
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)

            participantCluster

            Button {
                noteInteraction()
                showChat = true
            } label: {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(controlFill))
                    .overlay(alignment: .topTrailing) {
                        if model.unreadChatCount > 0 {
                            Text("\(min(model.unreadChatCount, 99))")
                                .font(MarinerTypography.caption2)
                                .fontWeight(.bold)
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

            if windowController.fullScreenAvailable {
                MacPlayerFullScreenButton(
                    isFullScreen: windowController.isFullScreen,
                    fill: controlFill
                ) {
                    noteInteraction()
                    windowController.toggleFullScreen()
                }
            }

            Button {
                noteInteraction()
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(controlFill))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.player.settings)
        }
    }

    @ViewBuilder
    private var participantCluster: some View {
        if let detail = model.detail, detail.isLive {
            HStack(spacing: 5) {
                HStack(spacing: -8) {
                    ForEach(Array(model.connectedSeats.prefix(4))) { seat in
                        MacPartyAvatarView(
                            name: seat.displayName,
                            avatarKey: seat.avatarKey,
                            client: session.client,
                            size: 26
                        )
                        .overlay(
                            Circle().stroke(MarinerPalette.surfaceContainerLowest, lineWidth: 1.5)
                        )
                    }
                }
                HStack(spacing: 3) {
                    Image(systemName: "person.2.fill")
                        .font(MarinerTypography.caption2)
                        .accessibilityHidden(true)
                    Text("\(model.watchingCount)")
                        .font(MarinerTypography.captionSemibold)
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
        VStack(spacing: MarinerSpacing.sm) {
            timelineAndPreview
                .macPlayerVolumePanelOverlay(
                    isPresented: isVolumePanelExpanded,
                    panelState: volumePanelState,
                    volumePercent: model.volumePercent,
                    effectiveVolumePercent: model.effectiveVolumePercent,
                    isMuted: model.isMuted,
                    fill: controlFill,
                    onSetVolumePercent: { model.setVolumePercent($0) },
                    onToggleMute: { model.toggleMute() },
                    onInteraction: { noteInteraction() }
                )

            HStack(spacing: MarinerSpacing.sm) {
                volumeControl
                transportControls
            }
        }
    }

    private var timelineAndPreview: some View {
        VStack(spacing: MarinerSpacing.sm) {
            if let manifest = model.trickplay, let scrubValue {
                MacPlayerTrickplayPreview(
                    manifest: manifest,
                    client: session.client,
                    seconds: scrubValue,
                    loader: trickplayLoader,
                    fill: controlFill,
                    onUnauthorized: { model.markAuthExpired() }
                )
            }
            MacPlayerTimelineView(
                scrubValue: $scrubValue,
                positionSeconds: model.position,
                durationSeconds: model.duration,
                isDisabled: isLeaving,
                onInteraction: { noteInteraction() },
                onSeek: { target in
                    Task { await model.seek(to: target) }
                }
            )
        }
    }

    private var transportControls: some View {
        HStack(spacing: MarinerSpacing.sm) {
            transportButton(systemName: "gobackward.10", label: strings.player.goBack10) {
                Task { await model.skip(by: -10) }
            }

            Button {
                noteInteraction()
                Task { await model.togglePlayback() }
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(MarinerTypography.iconTitle)
            }
            .buttonStyle(MacPlayerChromeIconButtonStyle(fill: controlFill, size: 60))
            .disabled(isLeaving || model.phase != .ready)
            .accessibilityLabel(model.isPlaying ? strings.common.pause : strings.common.play)
            .help(model.isPlaying ? strings.common.pause : strings.common.play)

            transportButton(systemName: "goforward.10", label: strings.player.goForward10) {
                Task { await model.skip(by: 10) }
            }

            Spacer(minLength: MarinerSpacing.sm)

            if pictureInPicture.isAvailable {
                MacPlayerPictureInPictureButton(
                    isActive: pictureInPicture.isActive,
                    fill: controlFill
                ) {
                    noteInteraction()
                    pictureInPicture.toggle()
                }
            }
            if MacPlayerSystemCapabilities.supportsAirPlayRoutes {
                MacPlayerAirPlayControl(player: model.avPlayer, fill: controlFill)
            }
        }
    }

    private var volumeControl: some View {
        MacPlayerVolumeControl(
            panelState: volumePanelState,
            volumePercent: model.volumePercent,
            effectiveVolumePercent: model.effectiveVolumePercent,
            isMuted: model.isMuted,
            fill: controlFill,
            onSetVolumePercent: { model.setVolumePercent($0) },
            onToggleMute: { model.toggleMute() },
            onInteraction: { noteInteraction() }
        )
    }

    private var isVolumePanelExpanded: Bool {
        volumePanelState.isPresented || voiceOver || switchControl
    }

    private var canAutoHide: Bool {
        MacPlayerChromePolicy.canAutoHide(
            isReady: model.phase == .ready,
            isPlaying: model.isPlaying,
            isBuffering: model.isBuffering,
            isScrubbing: scrubValue != nil,
            isChromePinned: showChat || showSettings || showLeaveConfirm || isLeaving
                || isVolumePanelExpanded,
            isVoiceOverEnabled: voiceOver,
            isSwitchControlEnabled: switchControl,
            isSceneActive: scenePhase == .active
        )
    }

    private func noteInteraction() {
        chrome.noteInteraction()
    }

    private func transportButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            noteInteraction()
            action()
        } label: {
            Image(systemName: systemName)
                .flipsForRightToLeftLayoutDirection(layoutDirection == .rightToLeft)
                .font(MarinerTypography.iconTitle2)
        }
        .buttonStyle(MacPlayerChromeIconButtonStyle(fill: controlFill, size: 44))
        .disabled(isLeaving)
        .accessibilityLabel(label)
        .help(label)
    }

    private func configureWindowController() {
        windowController.setWindowCloseHandler { [model, onClose] in
            _ = model.beginLeaveAndTearDown()
            onClose()
        }
        windowController.installKeyMonitor { [model, pictureInPicture, windowController, chrome] action in
            switch action {
            case .togglePlayback:
                chrome.noteInteraction()
                Task { await model.togglePlayback() }
            case let .seekBackward(seconds):
                chrome.noteInteraction()
                Task { await model.skip(by: -seconds) }
            case let .seekForward(seconds):
                chrome.noteInteraction()
                Task { await model.skip(by: seconds) }
            case .volumeUp:
                chrome.noteInteraction()
                model.adjustVolume(by: MacPlayerKeyboardMap.volumeStepPercent)
            case .volumeDown:
                chrome.noteInteraction()
                model.adjustVolume(by: -MacPlayerKeyboardMap.volumeStepPercent)
            case .toggleMute:
                chrome.noteInteraction()
                model.toggleMute()
            case .togglePictureInPicture:
                guard pictureInPicture.isAvailable else { return }
                chrome.noteInteraction()
                pictureInPicture.toggle()
            case .skipMarker:
                guard model.phase == .ready, !model.isBuffering, !model.authExpired,
                      let marker = model.activeSkipMarker else { return }
                chrome.noteInteraction()
                Task { await model.skipMarker(marker) }
            case .toggleFullScreen:
                chrome.noteInteraction()
                windowController.toggleFullScreen()
            case .close:
                chrome.noteInteraction()
                requestCloseFromShortcut()
            }
        }
    }

    private func requestCloseFromShortcut() {
        guard !isLeaving else { return }
        if model.phase == .ready {
            showLeaveConfirm = true
        } else {
            closePlayer()
        }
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

    private func retry() {
        guard !isLeaving, sessionStore.isCurrent(session.client) else { return }
        scrubValue = nil
        retryTask?.cancel()
        retryTask = Task {
            await model.retry(viewerId: session.user.id)
        }
    }

    private func closePlayer() {
        guard !isLeaving else { return }
        isLeaving = true
        retryTask?.cancel()
        retryTask = nil
        pictureInPicture.detach()
        _ = model.beginLeaveAndTearDown()
        windowController.finish()
        onClose()
    }
}
