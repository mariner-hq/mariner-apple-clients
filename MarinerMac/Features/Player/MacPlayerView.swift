import MarinerKit
import SwiftUI

/// Integrated full-bleed macOS solo player shown inside the library window.
/// The shell stays mounted underneath so navigation, scroll and selection are
/// preserved; minimizing removes only this overlay and leaves the same
/// playback session running in the mini-player, while closing ends the session
/// and restores window focus.
struct MacPlayerView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let playback: MacPlayerSession
    let onClose: () -> Void
    let onMinimize: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var chrome = MacPlayerChromeVisibility()
    @ScaledMetric(relativeTo: .body) private var subtitleLowClearance: CGFloat = 140

    private var model: MacPlayerModel { playback.model }
    private var pictureInPicture: MacPictureInPictureController { playback.pictureInPicture }
    private var windowController: MacPlayerWindowController { playback.windowController }

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerLowest
            if let avPlayer = model.avPlayer {
                MacPlayerSurfaceView(player: avPlayer, pictureInPicture: pictureInPicture) { layer in
                    model.observeDisplay(layer)
                }
            }

            switch model.presentationPhase {
            case .idle, .loading:
                if let resumePosition = model.resumePromptPosition {
                    playbackPanel {
                        resumePromptOverlay(position: resumePosition)
                    }
                } else {
                    initialLoadingOverlay
                }
            case let .failed(message):
                playbackPanel { errorOverlay(message: message) }
            case let .unavailable(message):
                playbackPanel { unavailableOverlay(message: message) }
            case .ready:
                subtitleOverlay
                if model.isBuffering {
                    bufferingOverlay
                }
                MacPlayerControlsView(
                    model: model,
                    client: session.client,
                    onClose: close,
                    onExitCommand: handleEscapeCommand,
                    isFullScreen: windowController.isFullScreen,
                    canShowFullScreen: windowController.fullScreenAvailable,
                    onToggleFullScreen: { windowController.toggleFullScreen() },
                    showsPictureInPicture: pictureInPicture.isAvailable,
                    isPictureInPictureActive: pictureInPicture.isActive,
                    onTogglePictureInPicture: { pictureInPicture.toggle() },
                    supportsAirPlay: MacPlayerSystemCapabilities.supportsAirPlayRoutes,
                    onMinimize: minimize,
                    chrome: chrome
                )
                skipMarkerOverlay
                nextUpOverlay
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MarinerPalette.surfaceContainerLowest)
        .background(MacPlayerWindowBridge(controller: windowController))
        .clipped()
        .onAppear {
            configureWindowController()
        }
        .onExitCommand(perform: handleEscapeCommand)
    }

    private func configureWindowController() {
        windowController.installKeyMonitor { [model, pictureInPicture, windowController, chrome, onClose] action in
            guard action.isAvailable(in: model.presentationPhase) else { return }
            switch action {
            case .togglePlayback:
                chrome.noteInteraction()
                model.togglePlayback()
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
                guard !model.isBuffering, !model.authExpired,
                      let marker = model.activeSkipMarker else { return }
                chrome.noteInteraction()
                Task { await model.skipMarker(marker) }
            case .toggleFullScreen:
                chrome.noteInteraction()
                windowController.toggleFullScreen()
            case .close:
                onClose()
            }
        }
    }

    private func handleEscapeCommand() {
        if windowController.exitFullScreenForEscape() {
            chrome.noteInteraction()
            return
        }
        close()
    }

    private func close() {
        onClose()
    }

    private func minimize() {
        onMinimize()
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if let text = model.activeSubtitleText {
            let style = model.subtitleStyle
            GeometryReader { proxy in
                let geometry = SubtitleOverlayGeometry(
                    containerWidth: Double(proxy.size.width),
                    containerHeight: Double(proxy.size.height),
                    position: style.position,
                    preferredLowClearance: Double(subtitleLowClearance),
                    horizontalMargin: Double(layout.density.detailSpacing),
                    topMargin: Double(max(layout.density.rowSpacing, 12))
                )
                let maxWidth = CGFloat(geometry.maxTextWidth)
                let maxHeight = CGFloat(geometry.availableTextHeight)
                ViewThatFits(in: .vertical) {
                    subtitleCueText(text, style: style, step: 0)
                    subtitleCueText(text, style: style, step: 1)
                    subtitleCueText(text, style: style, step: 2)
                }
                .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: .bottom)
                .clipped()
                .padding(.bottom, CGFloat(geometry.bottomInset))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .allowsHitTesting(false)
        }
    }

    private func subtitleCueText(
        _ text: String,
        style: SubtitleStyle,
        step: Int
    ) -> some View {
        let backing = style.background.backing(reduceTransparency: reduceTransparency)
        return Text(text)
            .font(subtitleFont(style.size, step: step))
            .foregroundStyle(subtitleTextColor(style.color))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: step < 2)
            .minimumScaleFactor(step == 2 ? 0.75 : 1)
            .padding(.horizontal, backing == nil ? 0 : layout.density.rowSpacing)
            .padding(.vertical, backing == nil ? 0 : 6)
            .background {
                if let backing {
                    RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                        .fill(subtitleBacking(backing))
                }
            }
            .shadow(
                color: MarinerPalette.mediaSubtitleBackingOpaque.opacity(0.85),
                radius: backing == nil ? 4 : 2,
                x: 0,
                y: 1
            )
    }

    private func subtitleFont(_ size: SubtitleStyle.Size, step: Int) -> Font {
        switch (size, step) {
        case (.large, 0): return MarinerTypography.sectionTitle
        case (.large, 1): return MarinerTypography.bodySemibold
        case (.large, _): return MarinerTypography.subheadlineSemibold
        case (.medium, 0): return MarinerTypography.bodySemibold
        case (.medium, 1): return MarinerTypography.subheadlineSemibold
        case (.medium, _): return MarinerTypography.footnoteSemibold
        case (.small, 0): return MarinerTypography.subheadlineSemibold
        case (.small, 1): return MarinerTypography.footnoteSemibold
        case (.small, _): return MarinerTypography.captionSemibold
        }
    }

    private func subtitleTextColor(_ color: SubtitleStyle.Color) -> Color {
        switch color {
        case .light:
            return MarinerPalette.mediaSubtitleLight
        case .yellow:
            return MarinerPalette.mediaSubtitleYellow
        }
    }

    private func subtitleBacking(_ backing: SubtitleStyle.Backing) -> Color {
        switch backing {
        case .translucent:
            return MarinerPalette.mediaSubtitleBackingTranslucent
        case .opaque:
            return MarinerPalette.mediaSubtitleBackingOpaque
        }
    }

    @ViewBuilder
    private var skipMarkerOverlay: some View {
        if let marker = model.activeSkipMarker, let end = marker.endSeconds {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    MacPlayerSkipMarkerPill(marker: marker, fill: panelFill) {
                        Task { await model.skipMarker(marker) }
                    }
                }
                .padding(.trailing, layout.density.screenMargin - 4)
                .padding(.bottom, 150)
            }
            .id(end)
        }
    }

    @ViewBuilder
    private var nextUpOverlay: some View {
        if let offer = model.nextOffer, offer.remaining != 0 {
            ScrollView {
                MacPlayerNextUpView(
                    offer: offer,
                    client: session.client,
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

    private func playbackPanel<Content: View>(
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        ScrollView {
            VStack(spacing: MarinerSpacing.md) {
                content()
                Button(strings.player.closePlayer, action: close)
                    .buttonStyle(MacLibrarySecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .multilineTextAlignment(.center)
            .padding(layout.density.detailSpacing)
            .frame(maxWidth: 380)
            .background(
                MarinerPalette.surfaceContainer,
                in: RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
            )
            .padding(layout.density.detailSpacing)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func resumePromptOverlay(position: Double) -> some View {
        let actions = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(spacing: MarinerSpacing.sm))
        return VStack(spacing: 14) {
            Text(strings.common.play)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(MediaFormatting.clockText(seconds: position))
                .font(MarinerTypography.clock)
                .foregroundStyle(MarinerPalette.accent)
                .monospacedDigit()
            actions {
                Button(strings.player.startOver) {
                    Task { await model.restartFromPrompt() }
                }
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                Button(strings.player.resume) {
                    Task { await model.resumeFromPrompt() }
                }
                .buttonStyle(MacPlayerPrimaryButtonStyle())
            }
        }
    }

    private var initialLoadingOverlay: some View {
        MacPlayerLoadingMark(phase: model.loadingPhase)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MarinerPalette.mediaControlBacking)
            .overlay(alignment: .topLeading) {
                HStack(spacing: layout.density.rowSpacing) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(strings.player.closePlayer)
                    .help(strings.player.closePlayer)
                    Button(action: minimize) {
                        Image(systemName: "rectangle.compress.vertical")
                    }
                    .accessibilityLabel(strings.player.minimizePlayer)
                    .help(strings.player.minimizePlayer)
                }
                .buttonStyle(MacPlayerChromeIconButtonStyle(fill: MarinerPalette.onMedia.opacity(0.14), size: 44))
                .padding(layout.density.detailSpacing)
            }
            .accessibilityElement(children: .contain)
    }

    private var bufferingOverlay: some View {
        MacPlayerLoadingMark(phase: .buffering, compact: true)
            .allowsHitTesting(false)
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.warning)
            Text(strings.player.couldNotPlay)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(message)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.common.tryAgain) {
                Task { await model.retry(client: session.client) }
            }
            .buttonStyle(MacPlayerPrimaryButtonStyle())
        }
    }

    private func unavailableOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.warning)
            Text(strings.player.couldNotPlay)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(message)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var panelFill: Color {
        layout.chrome.usesSolidChrome || reduceTransparency
            ? MarinerPalette.mediaControlBacking
            : MarinerPalette.overlayScrim
    }
}
