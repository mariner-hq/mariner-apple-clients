import MarinerKit
import SwiftUI

/// Full-bleed player pushed outside the tab chrome. Playback starts
/// automatically from the saved resume position when one exists.
struct PlayerView: View {
    @MarinerStrings private var strings
    let itemId: String
    let client: MarinerClient
    var downloadID: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var downloads
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model = PlayerModel()
    @State private var pip = PictureInPictureController()
    @State private var showsSettings = false
    @State private var showsVolumePopover = false
    @State private var topChromeHeight: CGFloat = 0
    @State private var bottomChromeHeight: CGFloat = 0
    @State private var interactionSignal = 0
    @FocusState private var receivesKeyPresses: Bool

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerLowest
                .ignoresSafeArea()
            PlayerSurfaceView(player: model.avPlayer) { layer in
                pip.attach(layer: layer)
            }
            .ignoresSafeArea()

            switch model.phase {
            case .idle, .loading:
                if let resumePosition = model.resumePromptPosition {
                    playbackPanel {
                        resumePromptOverlay(position: resumePosition)
                    }
                } else {
                    loadingPanel
                }
            case let .failed(message):
                playbackPanel { errorOverlay(message: message) }
            case let .unavailable(message):
                playbackPanel { unavailableOverlay(message: message) }
            case .ready:
                subtitleOverlay
                if model.isBuffering && !model.hasStartedPlayback {
                    bufferingOverlay
                } else {
                    PlayerControlsView(
                        model: model,
                        client: client,
                        onClose: close,
                        showsSettings: $showsSettings,
                        showsVolumePopover: $showsVolumePopover,
                        onTogglePiP: pip.isSupported ? { pip.toggle() } : nil,
                        isPiPActive: pip.isActive,
                        onChromeHeightsChange: { top, bottom in
                            if abs(topChromeHeight - top) > 0.5 {
                                topChromeHeight = top
                            }
                            if abs(bottomChromeHeight - bottom) > 0.5 {
                                bottomChromeHeight = bottom
                            }
                        },
                        interactionSignal: interactionSignal
                    )
                    if model.isBuffering {
                        bufferingOverlay
                    }
                    nextUpOverlay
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
        .task(id: itemId) {
            await downloads.restoreLocalCopies()
            guard !Task.isCancelled, !downloads.isInvalidated else { return }
            if let downloadID {
                let localURL = downloads.localURL(for: itemId, downloadID: downloadID)
                await model.loadOffline(
                    itemId: itemId,
                    downloadID: downloadID,
                    localURL: localURL,
                    downloads: downloads
                )
            } else if let localURL = downloads.localURL(for: itemId, downloadID: nil),
                      let copy = downloads.localPlaybackCopy(for: itemId, downloadID: nil),
                      copy.url == localURL {
                let offlineItem = MediaItem(
                    id: itemId,
                    libraryId: "downloads",
                    title: copy.title,
                    favorited: false
                )
                await model.loadOffline(
                    item: offlineItem,
                    localURL: localURL,
                    copy: copy,
                    savedState: copy.resume,
                    resumeStore: downloads
                )
            } else {
                await model.load(itemId: itemId, client: client)
            }
        }
        .onDisappear {
            pip.stop()
            model.tearDown()
            NotificationCenter.default.post(name: .homeFeedDidChange, object: nil)
        }
        .onChange(of: model.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
            }
        }
        .onChange(of: model.finishShouldDismiss) { _, shouldDismiss in
            if shouldDismiss { close() }
        }
        .onChange(of: showsSettings) { _, open in
            if !open { receivesKeyPresses = true }
        }
        .onChange(of: showsVolumePopover) { _, open in
            if !open { receivesKeyPresses = true }
        }
        .sheet(isPresented: $showsSettings) {
            PlayerSettingsSheet(model: model, client: client)
        }
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if let text = model.activeSubtitleText {
            SubtitleOverlayView(
                text: text,
                style: model.subtitleStyle,
                reservedTop: topChromeHeight + MarinerSpacing.sm,
                reservedBottom: bottomChromeHeight + MarinerSpacing.sm
            )
        }
    }

    @ViewBuilder
    private var nextUpOverlay: some View {
        if let offer = model.nextOffer, offer.remaining != 0 {
            ScrollView {
                NextUpCardView(
                    offer: offer,
                    client: client,
                    onAutoplay: { model.setAutoplay($0, for: offer) },
                    onPlay: { Task { await model.playNext(offer) } },
                    onDismiss: { model.dismissNextUp(offer) },
                    onClose: close
                )
                .frame(maxWidth: 480)
                .padding(layout.density.screenMargin)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .background(MarinerPalette.surfaceContainerLowest.opacity(reduceTransparency ? 1 : 0.72))
            .accessibilityAddTraits(.isModal)
            .transition(layout.motion.allowsMotion && !reduceMotion ? .opacity : .identity)
        }
    }

    private func playbackPanel<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        MarinerStateScrollView(isStandaloneState: true) {
            VStack(spacing: MarinerSpacing.md) {
                content()
                Button(strings.player.closePlayer, action: close)
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .multilineTextAlignment(.center)
            .padding(layout.density.detailSpacing)
            .frame(maxWidth: 380)
            .background(MarinerPalette.surfaceContainer, in: RoundedRectangle(
                cornerRadius: MarinerRadius.large, style: .continuous
            ))
            .padding(layout.density.detailSpacing)
        }
    }

    private var loadingPanel: some View {
        MarinerStateScrollView(isStandaloneState: true) {
            VStack(spacing: MarinerSpacing.md) {
                PlayerLoadingView(
                    label: model.plan == nil ? strings.player.preparing : strings.player.starting,
                    accessibilityLabel: strings.player.preparingAccessibility
                )
                Button(strings.player.closePlayer, action: close)
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .multilineTextAlignment(.center)
            .padding(layout.density.detailSpacing)
            .frame(maxWidth: 380)
        }
    }

    private func resumePromptOverlay(position: Double) -> some View {
        let actions = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(spacing: MarinerSpacing.sm))
        return VStack(spacing: 14) {
            Text(strings.common.play)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(MediaFormatting.clockText(seconds: position))
                .font(MarinerTypography.clock)
                .foregroundStyle(MarinerPalette.accent)
                .monospacedDigit()
            actions {
                Button(strings.player.startOver) {
                    Task { await model.restartFromPrompt() }
                }
                .buttonStyle(SecondaryButtonStyle())
                Button(strings.player.resume) {
                    Task { await model.resumeFromPrompt() }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    private var bufferingOverlay: some View {
        PlayerLoadingView(
            label: strings.player.bufferingAccessibility,
            accessibilityLabel: strings.player.bufferingAccessibility,
            compact: true
        )
        .padding(layout.density.screenMargin)
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.warning)
            Text(strings.player.couldNotPlay)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.common.tryAgain) {
                Task { await model.retry(client: client) }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    private func unavailableOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.warning)
            Text(strings.player.couldNotPlay)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let context = PlayerKeyboardMap.Context(
            isReady: model.phase == .ready,
            hasModalPresentation: showsSettings || showsVolumePopover,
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
            model.togglePlayback()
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
            // The player is already full-bleed; never fake a fullscreen mode.
            return .ignored
        case .close:
            close()
            return .handled
        }
        interactionSignal &+= 1
        receivesKeyPresses = true
        return .handled
    }

    private func close() {
        pip.stop()
        model.tearDown()
        dismiss()
    }
}
