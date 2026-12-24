import MarinerKit
import SwiftUI

/// Full-bleed solo player presentation for the shell-owned `PlayerSession`.
/// The model, AVPlayer, system integration and PiP controller live above this
/// view, so minimizing removes this surface without interrupting playback and
/// expanding reuses the same session at the current position. Playback starts
/// automatically from the saved resume position when one exists.
struct PlayerView: View {
    @MarinerStrings private var strings
    let model: PlayerModel
    let client: MarinerClient
    let pip: PictureInPictureController
    let onMinimize: () -> Void
    let onClose: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize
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
                model.observeDisplay(layer)
                pip.attach(layer: layer)
            }
            .ignoresSafeArea()

            switch model.presentationPhase {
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
                PlayerControlsView(
                    model: model,
                    client: client,
                    onMinimize: onMinimize,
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
        .marinerPlayerFullScreenChrome()
        .focusable()
        .focused($receivesKeyPresses)
        .onAppear { receivesKeyPresses = true }
        .onKeyPress(phases: .down) { press in
            handleKey(press)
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

    @ViewBuilder
    private var panelActions: some View {
        let actions = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(spacing: MarinerSpacing.sm))
        actions {
            Button(strings.player.minimizePlayer, action: onMinimize)
                .buttonStyle(SecondaryButtonStyle())
            Button(strings.player.closePlayer, action: close)
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
        }
    }

    private func playbackPanel<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        MarinerStateScrollView(isStandaloneState: true) {
            VStack(spacing: MarinerSpacing.md) {
                content()
                panelActions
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
            PlayerLoadingView(
                label: strings.player.preparing,
                accessibilityLabel: strings.player.preparingAccessibility
            )
            .padding(.horizontal, layout.density.screenMargin)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: MarinerSpacing.sm) {
                loadingAction("xmark", label: strings.player.closePlayer, action: close)
                    .keyboardShortcut(.cancelAction)
                loadingAction("chevron.down", label: strings.player.minimizePlayer, action: onMinimize)
                Spacer()
            }
            .padding(.horizontal, layout.density.screenMargin - 4)
            .padding(.vertical, MarinerSpacing.sm)
        }
        .background(MarinerPalette.surfaceContainerLowest.ignoresSafeArea())
    }

    private func loadingAction(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PlayerSymbolView(systemName: symbol, size: MarinerSpacing.md)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(width: 44, height: 44)
                .background(Circle().fill(MarinerPalette.surfaceContainerHigh))
        }
        .accessibilityLabel(label)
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

    var keyboardContext: PlayerKeyboardMap.Context {
        PlayerKeyboardMap.Context(
            isReady: model.presentationPhase == .ready,
            hasModalPresentation: showsSettings || showsVolumePopover,
            hasActiveSkipMarker: model.activeSkipMarker != nil,
            isPictureInPictureSupported: pip.isSupported
        )
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard let shortcut = PlayerKeyboardMap.guardedShortcut(
            for: press.key,
            characters: press.characters,
            modifiers: press.modifiers,
            context: keyboardContext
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
        onClose()
    }
}
