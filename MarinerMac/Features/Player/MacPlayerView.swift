import MarinerKit
import SwiftUI

/// Integrated full-bleed macOS solo player shown inside the library window.
/// The shell stays mounted underneath so navigation, scroll and selection are
/// preserved; closing removes only this overlay and restores window focus.
struct MacPlayerView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let request: MacPlayerRequest
    let downloads: DownloadsStore?
    let windowController: MacPlayerWindowController
    let onClose: () -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model = MacPlayerModel()
    @State private var pictureInPicture = MacPictureInPictureController()
    @ScaledMetric(relativeTo: .body) private var subtitleLowClearance: CGFloat = 140

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerLowest
            if let avPlayer = model.avPlayer {
                MacPlayerSurfaceView(player: avPlayer, pictureInPicture: pictureInPicture)
            }

            switch model.phase {
            case .idle, .loading:
                playbackPanel {
                    if let resumePosition = model.resumePromptPosition {
                        resumePromptOverlay(position: resumePosition)
                    } else {
                        loadingOverlay
                    }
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
                    supportsAirPlay: MacPlayerSystemCapabilities.supportsAirPlayRoutes
                )
                skipMarkerOverlay
                nextUpOverlay
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MarinerPalette.surfaceContainerLowest)
        .background(MacPlayerWindowBridge(controller: windowController))
        .clipped()
        .task(id: request) {
            await startPlayback()
        }
        .onAppear {
            configureWindowController()
        }
        .onDisappear {
            finishPlayback()
        }
        .onChange(of: model.authExpired) { _, expired in
            if expired, sessionStore.isCurrent(session.client) {
                sessionStore.handleUnauthorized(for: session.client)
            }
        }
        .onChange(of: model.finishShouldDismiss) { _, shouldDismiss in
            if shouldDismiss {
                close()
            }
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .ready {
                pictureInPicture.stop()
            }
            model.phaseDidChange(phase)
        }
        .onExitCommand(perform: handleEscapeCommand)
    }

    private func startPlayback() async {
        guard !Task.isCancelled else { return }
        if let downloads, !downloads.isInvalidated {
            await downloads.restoreLocalCopies()
        }
        guard !Task.isCancelled, sessionStore.isCurrent(session.client) else { return }
        switch request {
        case let .online(item):
            if let downloads, !downloads.isInvalidated,
               let copy = downloads.localPlaybackCopy(for: item.id, downloadID: nil) {
                let offlineItem = MediaItem(
                    id: item.id,
                    libraryId: "downloads",
                    title: copy.title,
                    favorited: false
                )
                await model.loadOffline(
                    item: offlineItem,
                    localURL: copy.url,
                    copy: copy,
                    savedState: copy.resume,
                    resumeStore: downloads
                )
            } else {
                await model.load(itemId: item.id, client: session.client)
            }
        case let .offline(itemId, downloadID):
            _ = await model.loadOffline(
                itemId: itemId,
                downloadID: downloadID,
                downloads: downloads
            )
        }
    }

    private func configureWindowController() {
        windowController.setWindowCloseHandler { [model, onClose] in
            _ = model.finishSession()
            onClose()
        }
        windowController.installKeyMonitor { [model, pictureInPicture, windowController, onClose] action in
            switch action {
            case .togglePlayback:
                model.togglePlayback()
            case let .seekBackward(seconds):
                Task { await model.skip(by: -seconds) }
            case let .seekForward(seconds):
                Task { await model.skip(by: seconds) }
            case .volumeUp:
                model.adjustVolume(by: MacPlayerKeyboardMap.volumeStepPercent)
            case .volumeDown:
                model.adjustVolume(by: -MacPlayerKeyboardMap.volumeStepPercent)
            case .toggleMute:
                model.toggleMute()
            case .togglePictureInPicture:
                guard pictureInPicture.isAvailable else { return }
                pictureInPicture.toggle()
            case .skipMarker:
                guard model.phase == .ready, !model.isBuffering, !model.authExpired,
                      let marker = model.activeSkipMarker else { return }
                Task { await model.skipMarker(marker) }
            case .toggleFullScreen:
                windowController.toggleFullScreen()
            case .close:
                _ = model.finishSession()
                windowController.finish()
                onClose()
            }
        }
    }

    private func handleEscapeCommand() {
        if windowController.exitFullScreenForEscape() { return }
        close()
    }

    private func finishPlayback() {
        pictureInPicture.detach()
        _ = model.finishSession()
        windowController.finish()
    }

    private func close() {
        finishPlayback()
        onClose()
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
                    Button {
                        Task { await model.skipMarker(marker) }
                    } label: {
                        HStack(spacing: 6) {
                            Text(marker.kind == "intro" ? strings.player.skipIntro : strings.player.skipCredits)
                            Image(systemName: "forward.end.fill")
                                .font(MarinerTypography.caption)
                        }
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .padding(.horizontal, MarinerSpacing.compact)
                        .frame(minHeight: 44)
                        .background(Capsule().fill(panelFill))
                        .overlay(
                            Capsule().stroke(MarinerPalette.onMedia.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        marker.kind == "intro" ? strings.player.skipIntro : strings.player.skipCredits
                    )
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

    private var loadingOverlay: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(MarinerPalette.accent)
                .controlSize(.large)
            Text(model.plan == nil ? strings.player.preparing : strings.player.starting)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strings.player.preparingAccessibility)
    }

    private var bufferingOverlay: some View {
        ProgressView()
            .tint(MarinerPalette.onMedia)
            .controlSize(.large)
            .padding(18)
            .background(Circle().fill(panelFill))
            .accessibilityLabel(strings.player.bufferingAccessibility)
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
