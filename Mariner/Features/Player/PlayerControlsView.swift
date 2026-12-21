import MarinerKit
import SwiftUI

/// Overlay controls for the solo video player: title bar, shared timeline,
/// transport, compact local volume, skip pill and play/pause. The player owns
/// transport and records the measured chrome heights so subtitles reserve the
/// same band whether controls are visible or auto-hidden.
struct PlayerControlsView: View {
    @MarinerStrings private var strings
    let model: PlayerModel
    let client: MarinerClient
    let onMinimize: () -> Void
    let onClose: () -> Void
    @Binding var showsSettings: Bool
    @Binding var showsVolumePopover: Bool
    var onTogglePiP: (() -> Void)?
    var isPiPActive = false
    var onChromeHeightsChange: (CGFloat, CGFloat) -> Void = { _, _ in }
    var interactionSignal = 0

    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var chrome = PlayerChromeVisibility()
    @State private var isScrubbing = false
    @State private var topBarHeight: CGFloat = 0
    @State private var bottomBarHeight: CGFloat = 0
    @State private var topBarWidth: CGFloat = .infinity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.locale) private var locale
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var compactHeight: Bool { verticalSizeClass == .compact }

    private var hasSettings: Bool {
        model.phase == .ready &&
            (model.supportsPlaybackRate
                || !model.chapters.isEmpty
                || model.supportsQualityControls
                || !model.isOfflinePlayback)
    }

    private var chromeContext: PlayerChromeVisibility.Context {
        PlayerChromeVisibility.Context(
            isReady: model.phase == .ready,
            isPlaying: model.isPlaying,
            isBuffering: model.isBuffering,
            isScrubbing: isScrubbing,
            presentsSettings: showsSettings,
            presentsVolumePopover: showsVolumePopover,
            voiceOverEnabled: voiceOver,
            switchControlEnabled: switchControl
        )
    }

    private var allowsAutoHide: Bool { chromeContext.allowsAutoHide }
    private var controlsHidden: Bool { chrome.isHidden && allowsAutoHide }

    var body: some View {
        ZStack {
            if allowsAutoHide {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        chrome.toggleByBackgroundTap(canAutoHide: allowsAutoHide)
                    }
                    .accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                topBar
                    .background(chromeBarBackground(isTop: true))
                    .simultaneousGesture(TapGesture().onEnded { noteInteraction() })
                    .onGeometryChange(for: CGSize.self) { proxy in
                        proxy.size
                    } action: { size in
                        if abs(topBarHeight - size.height) > 0.5 {
                            topBarHeight = size.height
                            onChromeHeightsChange(topBarHeight, bottomBarHeight)
                        }
                        if abs(topBarWidth - size.width) > 0.5 {
                            topBarWidth = size.width
                        }
                    }
                Spacer(minLength: 0)
                if !model.isPlaying, !model.isBuffering, case .ready = model.phase {
                    Button {
                        noteInteraction()
                        model.togglePlayback()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(MarinerTypography.iconTitle)
                            .foregroundStyle(MarinerPalette.onMedia)
                            .frame(width: 76, height: 76)
                            .background(Circle().fill(controlFill))
                    }
                    .accessibilityLabel(strings.common.play)
                }
                Spacer(minLength: 0)
                bottomBar
                    .background(chromeBarBackground(isTop: false))
                    .simultaneousGesture(TapGesture().onEnded { noteInteraction() })
            }
            .opacity(controlsHidden ? 0 : 1)
            .allowsHitTesting(!controlsHidden)
            .accessibilityHidden(controlsHidden)
        }
        .foregroundStyle(MarinerPalette.onMedia)
        .animation(
            layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion),
            value: controlsHidden
        )
        .onChange(of: allowsAutoHide) { _, allowed in
            chrome.sync(canAutoHide: allowed)
        }
        .onChange(of: interactionSignal) { _, _ in
            noteInteraction()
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
    }

    private func noteInteraction() {
        chrome.noteInteraction()
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                noteInteraction()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(MarinerTypography.bodySemibold)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(controlFill))
            }
            .accessibilityLabel(strings.player.closePlayer)

            Button {
                noteInteraction()
                onMinimize()
            } label: {
                Image(systemName: "chevron.down")
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(controlFill))
            }
            .accessibilityLabel(strings.player.minimizePlayer)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.item?.displayTitle ?? "")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let context = model.item?.contextLabel(locale: locale) {
                    Text(context)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.onMedia.opacity(0.75))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let modeLabel = model.modeLabel, showsModeLabel {
                Text(modeLabel)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, MarinerSpacing.sm)
                    .padding(.vertical, MarinerSpacing.xs)
                    .background(Capsule().fill(controlFill))
                    .accessibilityLabel(strings.playbackMode(modeLabel))
            }
            if hasSettings {
                Button {
                    noteInteraction()
                    showsSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(MarinerTypography.iconBody)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(controlFill))
                }
                .accessibilityLabel(strings.player.settings)
            }
        }
        .padding(.horizontal, layout.density.screenMargin - 4)
        .padding(.top, compactHeight ? MarinerSpacing.xs : MarinerSpacing.sm)
        .padding(.bottom, compactHeight ? MarinerSpacing.xs : layout.density.detailSpacing)
    }

    /// Keeps both visible player controls and a usable title on compact
    /// widths and accessibility text sizes; the mode chip is secondary.
    private var showsModeLabel: Bool {
        topBarWidth >= 360 && !typeSize.isAccessibilitySize
    }

    private var bottomBar: some View {
        VStack(spacing: compactHeight ? 4 : 10) {
            if let marker = model.activeSkipMarker, let end = marker.endSeconds {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    SkipMarkerPillButton(marker: marker, fill: panelFill) {
                        noteInteraction()
                        Task { await model.skipMarker(marker) }
                    }
                    .id(end)
                }
            }
            PlayerTimelineView(
                position: model.position,
                duration: model.duration,
                client: client,
                trickplay: model.trickplay,
                compactHeight: compactHeight,
                isDisabled: model.duration <= 0,
                onSeek: { target in
                    noteInteraction()
                    Task { await model.seek(to: target) }
                },
                onScrubbingChanged: { editing in
                    isScrubbing = editing
                    noteInteraction()
                },
                onInteraction: { noteInteraction() }
            )
            transportRow
                .padding(.bottom, compactHeight ? MarinerSpacing.xs : MarinerSpacing.md)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, compactHeight ? MarinerSpacing.xs : layout.density.detailSpacing)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            if abs(bottomBarHeight - height) > 0.5 {
                bottomBarHeight = height
                onChromeHeightsChange(topBarHeight, bottomBarHeight)
            }
        }
    }

    /// Volume and primary transport stay together on the leading edge in both
    /// LTR and RTL. Secondary actions move to a trailing line only when the
    /// available width cannot fit the single row.
    private var transportRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                leadingTransportControls
                Spacer(minLength: 4)
                trailingTransportControls
            }
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    leadingTransportControls
                    Spacer(minLength: 0)
                }
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    trailingTransportControls
                }
            }
        }
    }

    private var leadingTransportControls: some View {
        HStack(spacing: 4) {
            PlayerVolumeControlView(
                volumePercent: model.volumePercent,
                isMuted: model.isMuted,
                fill: controlFill,
                onSetVolume: { model.setVolumePercent($0) },
                onToggleMute: { model.toggleMute() },
                onInteraction: { noteInteraction() },
                isPresented: $showsVolumePopover
            )
            transportButton(
                systemName: "gobackward.10",
                label: strings.player.goBack10
            ) {
                Task { await model.skip(by: -10) }
            }
            playPauseButton
            transportButton(
                systemName: "goforward.10",
                label: strings.player.goForward10
            ) {
                Task { await model.skip(by: 10) }
            }
        }
    }

    private var playPauseButton: some View {
        Button {
            noteInteraction()
            model.togglePlayback()
        } label: {
            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                .font(MarinerTypography.itemTitleSemibold)
                .frame(width: 56, height: 56)
                .background(Circle().fill(controlFill))
        }
        .accessibilityLabel(model.isPlaying ? strings.common.pause : strings.common.play)
        .frame(minWidth: 44, minHeight: 44)
    }

    @ViewBuilder
    private var trailingTransportControls: some View {
        HStack(spacing: 4) {
            if model.subtitleTracks.contains(where: \.servable) {
                subtitleMenu
            }
            if let onTogglePiP {
                Button {
                    noteInteraction()
                    onTogglePiP()
                } label: {
                    Image(systemName: isPiPActive ? "pip.exit" : "pip.enter")
                        .font(MarinerTypography.iconBody)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(strings.player.pictureInPicture)
                .frame(minWidth: 44, minHeight: 44)
            }
            AirPlayRouteButton()
                .frame(width: 44, height: 44)
                .accessibilityLabel(strings.player.airPlay)
                .simultaneousGesture(TapGesture().onEnded { noteInteraction() })
        }
    }

    @ViewBuilder
    private func chromeBarBackground(isTop: Bool) -> some View {
        if layout.chrome.usesSolidChrome || reduceTransparency {
            MarinerPalette.mediaControlBacking
        } else {
            LinearGradient(
                colors: isTop
                    ? [MarinerPalette.overlayScrim, MarinerPalette.overlayScrim.opacity(0)]
                    : [MarinerPalette.overlayScrim.opacity(0), MarinerPalette.overlayScrim],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private var panelFill: Color {
        layout.chrome.usesSolidChrome || reduceTransparency
            ? MarinerPalette.mediaControlBacking : MarinerPalette.overlayScrim
    }

    private var controlFill: Color {
        layout.chrome.usesSolidChrome || reduceTransparency
            ? MarinerPalette.mediaControlBacking
            : MarinerPalette.overlayScrim.opacity(0.75)
    }

    private var subtitleMenu: some View {
        Menu {
            Button {
                selectSubtitle(nil)
            } label: {
                if model.selectedSubtitleId == nil {
                    Label(strings.player.subtitlesOff, systemImage: "checkmark")
                } else {
                    Text(strings.player.subtitlesOff)
                }
            }
            ForEach(model.subtitleTracks.filter(\.servable)) { track in
                Button {
                    selectSubtitle(track.id)
                } label: {
                    if model.selectedSubtitleId == track.id {
                        Label(track.label, systemImage: "checkmark")
                    } else {
                        Text(track.label)
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(strings.player.subtitles)
        .simultaneousGesture(TapGesture().onEnded { noteInteraction() })
    }

    private func selectSubtitle(_ id: String?) {
        noteInteraction()
        let state = model.subtitleState
        Task { await model.selectSubtitle(id, client: client, state: state) }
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
                .font(MarinerTypography.iconBody)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
        .frame(minWidth: 44, minHeight: 44)
    }
}
