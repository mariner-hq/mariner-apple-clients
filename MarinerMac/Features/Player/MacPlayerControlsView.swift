import MarinerKit
import SwiftUI

/// Shared chrome labels and symbols. Pure helpers keep volume, full screen and
/// Picture in Picture labels consistent across locales and states.
enum MacPlayerChromeText {
    static func volumeLabel(_ strings: AppStrings) -> String {
        strings.player.volume
    }

    static func volumeValue(_ strings: AppStrings, percent: Double) -> String {
        String(
            format: strings.preferences.percentFormat,
            Int(percent.rounded())
        )
    }

    static func muteLabel(isMuted: Bool, strings: AppStrings) -> String {
        isMuted ? strings.player.unmute : strings.player.mute
    }

    static func volumeSymbolName(percent: Double, isMuted: Bool = false) -> String {
        if isMuted || percent <= 0 { return "speaker.slash.fill" }
        if percent < 50 { return "speaker.wave.1.fill" }
        if percent < 75 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    static func fullScreenLabel(isFullScreen: Bool, strings: AppStrings) -> String {
        isFullScreen ? strings.player.exitFullScreen : strings.player.enterFullScreen
    }

    static func fullScreenSymbolName(isFullScreen: Bool) -> String {
        isFullScreen
            ? "arrow.down.right.and.arrow.up.left"
            : "arrow.up.left.and.arrow.down.right"
    }

    static func pictureInPictureLabel(isActive: Bool, strings: AppStrings) -> String {
        isActive ? strings.player.exitPictureInPicture : strings.player.pictureInPicture
    }
}

/// Overlay controls for the macOS player: close, title, mode, scrubber with
/// trickplay preview, time, transport, captions, volume, Picture in Picture,
/// AirPlay, native full screen and settings. Chrome auto-hides while playing
/// and reappears on pointer movement or click. The player owns transport and
/// chrome visibility stays local to this view.
struct MacPlayerControlsView: View {
    @MarinerStrings private var strings
    let model: MacPlayerModel
    let client: MarinerClient
    let onClose: () -> Void
    var onExitCommand: (() -> Void)? = nil
    var isFullScreen = false
    var canShowFullScreen = true
    var onToggleFullScreen: () -> Void = {}
    var showsPictureInPicture = false
    var isPictureInPictureActive = false
    var onTogglePictureInPicture: () -> Void = {}
    var supportsAirPlay = false

    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var scrubValue: Double?
    @State private var hidden = false
    @State private var interaction = 0
    @State private var showsSettings = false
    @State private var lastPointerActivity = Date.distantPast
    @State private var trickplayLoader = MacTrickplaySpriteLoader()

    private var canFade: Bool {
        model.phase == .ready && model.isPlaying && !model.isBuffering &&
            scrubValue == nil && !voiceOver && !switchControl &&
            scenePhase == .active && !showsSettings
    }

    private var isAccessibilitySize: Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    private var hasSettings: Bool {
        model.phase == .ready &&
            (model.supportsPlaybackRate
                || !model.chapters.isEmpty
                || model.supportsQualityControls
                || model.supportsAudioTrackSelection
                || !model.isOfflinePlayback)
    }

    private var displayedSeconds: Double {
        scrubValue ?? model.position
    }

    private var volumeSymbolName: String {
        MacPlayerChromeText.volumeSymbolName(
            percent: model.volumePercent,
            isMuted: model.isMuted
        )
    }

    private var volumeAccessibilityValue: String {
        MacPlayerChromeText.volumeValue(strings, percent: model.effectiveVolumePercent)
    }

    private var muteLabel: String {
        MacPlayerChromeText.muteLabel(isMuted: model.isMuted, strings: strings)
    }

    private var fullScreenLabel: String {
        MacPlayerChromeText.fullScreenLabel(isFullScreen: isFullScreen, strings: strings)
    }

    private var pictureInPictureLabel: String {
        MacPlayerChromeText.pictureInPictureLabel(
            isActive: isPictureInPictureActive,
            strings: strings
        )
    }

    var body: some View {
        ZStack {
            if canFade {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        hidden.toggle()
                        interaction &+= 1
                    }
                    .accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                topBar
                    .background(chromeBarBackground(isTop: true))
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
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.common.play)
                    .help(strings.common.play)
                }
                Spacer(minLength: 0)
                bottomBar
                    .background(chromeBarBackground(isTop: false))
            }
            .opacity(hidden && canFade ? 0 : 1)
            .allowsHitTesting(!hidden || !canFade)
            .disabled(hidden && canFade)
            .accessibilityHidden(hidden && canFade)
        }
        .foregroundStyle(MarinerPalette.onMedia)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active = phase {
                notePointerActivity()
            }
        }
        .simultaneousGesture(TapGesture().onEnded { noteInteraction() })
        .onExitCommand(perform: onExitCommand ?? onClose)
        .animation(
            layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion),
            value: hidden
        )
        .onChange(of: canFade) { _, allowed in
            if !allowed { hidden = false }
        }
        .task(id: canFade && !hidden ? interaction : nil) {
            guard canFade, !hidden else { return }
            do {
                try await Task.sleep(for: .seconds(4))
                hidden = true
            } catch {
                return
            }
        }
        .sheet(isPresented: $showsSettings) {
            MacPlayerSettingsView(model: model, client: client)
        }
    }

    private func notePointerActivity() {
        let now = Date()
        guard now.timeIntervalSince(lastPointerActivity) > 0.2 else { return }
        lastPointerActivity = now
        hidden = false
        interaction &+= 1
    }

    private func noteInteraction() {
        hidden = false
        interaction &+= 1
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(MarinerTypography.bodySemibold)
            }
            .buttonStyle(MacPlayerChromeIconButtonStyle(fill: controlFill, size: 44))
            .accessibilityLabel(strings.player.closePlayer)
            .help(strings.player.closePlayer)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.item?.displayTitle ?? "")
                    .font(MarinerTypography.subheadlineSemibold)
                    .lineLimit(isAccessibilitySize ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                if let context = model.item?.contextLabel(locale: locale) {
                    Text(context)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.onMedia.opacity(0.75))
                        .lineLimit(isAccessibilitySize ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isAccessibilitySize, let modeLabel = model.modeLabel {
                    modeCapsule(modeLabel)
                }
            }
            .shadow(
                color: MarinerPalette.mediaSubtitleBackingOpaque.opacity(0.7),
                radius: 3,
                x: 0,
                y: 1
            )
            .layoutPriority(1)

            Spacer(minLength: 0)
            if !isAccessibilitySize, let modeLabel = model.modeLabel {
                modeCapsule(modeLabel)
            }
            if canShowFullScreen {
                Button {
                    noteInteraction()
                    onToggleFullScreen()
                } label: {
                    Image(systemName: MacPlayerChromeText.fullScreenSymbolName(isFullScreen: isFullScreen))
                        .font(MarinerTypography.iconBody)
                }
                .buttonStyle(MacPlayerChromeIconButtonStyle(fill: controlFill, size: 44))
                .accessibilityLabel(fullScreenLabel)
                .help(fullScreenLabel)
            }
            if hasSettings {
                Button {
                    noteInteraction()
                    showsSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(MarinerTypography.iconBody)
                }
                .buttonStyle(MacPlayerChromeIconButtonStyle(fill: controlFill, size: 44))
                .accessibilityLabel(strings.player.settings)
                .help(strings.player.settings)
            }
        }
        .padding(.horizontal, layout.density.screenMargin - 4)
        .padding(.top, MarinerSpacing.sm)
        .padding(.bottom, layout.density.detailSpacing)
    }

    private func modeCapsule(_ label: String) -> some View {
        Text(label)
            .font(MarinerTypography.captionSemibold)
            .padding(.horizontal, MarinerSpacing.sm)
            .padding(.vertical, MarinerSpacing.xs)
            .background(Capsule().fill(controlFill))
            .accessibilityLabel(strings.playbackMode(label))
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if let manifest = model.trickplay, let scrubValue {
                trickplayPreview(manifest: manifest, seconds: scrubValue)
            }
            Slider(
                value: Binding(
                    get: { scrubValue ?? model.position },
                    set: { scrubValue = $0 }
                ),
                in: 0...max(model.duration, 1),
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = model.position
                        noteInteraction()
                    } else {
                        let target = scrubValue ?? model.position
                        scrubValue = nil
                        noteInteraction()
                        Task { await model.seek(to: target) }
                    }
                }
            )
            .tint(MarinerPalette.onMedia)
            .disabled(model.duration <= 0)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(controlFill))
            .accessibilityLabel(strings.player.seek)
            .accessibilityValue(
                "\(MediaFormatting.clockText(seconds: displayedSeconds)) / \(MediaFormatting.clockText(seconds: model.duration))"
            )

            HStack {
                Text(MediaFormatting.clockText(seconds: displayedSeconds))
                    .font(MarinerTypography.caption.monospacedDigit())
                Spacer()
                Text(MediaFormatting.clockText(seconds: model.duration))
                    .font(MarinerTypography.caption.monospacedDigit())
            }
            .foregroundStyle(MarinerPalette.onMedia)
            .padding(.horizontal, MarinerSpacing.sm)
            .padding(.vertical, 3)
            .background(Capsule().fill(controlFill))

            if isAccessibilitySize {
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    primaryTransportControls
                    volumeControl
                }
                .padding(.bottom, MarinerSpacing.md)
            } else {
                HStack(spacing: MarinerSpacing.md) {
                    primaryTransportControls
                    volumeControl
                }
                .padding(.bottom, MarinerSpacing.md)
            }
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, layout.density.detailSpacing)
    }

    private func trickplayPreview(manifest: TrickplayManifest, seconds: Double) -> some View {
        HStack(alignment: .bottom, spacing: MarinerSpacing.sm) {
            MacTrickplayPreviewView(
                manifest: manifest,
                client: client,
                seconds: seconds,
                loader: trickplayLoader,
                onUnauthorized: { model.markAuthExpired() }
            )
            .frame(width: isAccessibilitySize ? 128 : 160, height: isAccessibilitySize ? 72 : 90)
            .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                    .stroke(MarinerPalette.onMedia.opacity(0.35), lineWidth: 1)
            )
            Text(MediaFormatting.clockText(seconds: seconds))
                .font(MarinerTypography.caption.monospacedDigit())
                .foregroundStyle(MarinerPalette.onMedia)
                .padding(.horizontal, MarinerSpacing.sm)
                .padding(.vertical, MarinerSpacing.xs)
                .background(Capsule().fill(controlFill))
                .accessibilityHidden(true)
            Spacer(minLength: 0)
        }
    }

    private var primaryTransportControls: some View {
        HStack(spacing: MarinerSpacing.sm) {
            transportButton(
                systemName: "gobackward.10",
                label: strings.player.goBack10,
                flipsInRTL: true
            ) {
                noteInteraction()
                Task { await model.skip(by: -10) }
            }
            Button {
                noteInteraction()
                model.togglePlayback()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(MarinerTypography.itemTitleSemibold)
            }
            .buttonStyle(MacPlayerChromeIconButtonStyle(fill: controlFill, size: 52))
            .accessibilityLabel(model.isPlaying ? strings.common.pause : strings.common.play)
            .help(model.isPlaying ? strings.common.pause : strings.common.play)
            transportButton(
                systemName: "goforward.10",
                label: strings.player.goForward10,
                flipsInRTL: true
            ) {
                noteInteraction()
                Task { await model.skip(by: 10) }
            }
            if model.subtitleTracks.contains(where: \.servable) {
                subtitleMenu
            }
            Spacer(minLength: MarinerSpacing.sm)
            if showsPictureInPicture {
                Button {
                    noteInteraction()
                    onTogglePictureInPicture()
                } label: {
                    Image(systemName: isPictureInPictureActive ? "pip.exit" : "pip.enter")
                        .font(MarinerTypography.iconBody)
                }
                .buttonStyle(MacPlayerChromeIconButtonStyle(fill: controlFill, size: 44))
                .accessibilityLabel(pictureInPictureLabel)
                .help(pictureInPictureLabel)
            }
            if supportsAirPlay {
                airPlayControl
            }
        }
    }

    private var airPlayControl: some View {
        ZStack {
            Circle().fill(controlFill)
            MacAirPlayRouteButton(player: model.avPlayer, label: strings.player.airPlay)
                .frame(width: 44, height: 44)
        }
        .frame(width: 44, height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.player.airPlay)
        .accessibilityAddTraits(.isButton)
        .help(strings.player.airPlay)
    }

    private var volumeControl: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Button {
                noteInteraction()
                model.toggleMute()
            } label: {
                Image(systemName: volumeSymbolName)
                    .font(MarinerTypography.iconBody)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(muteLabel)
            .accessibilityValue(volumeAccessibilityValue)
            .help(muteLabel)
            Slider(
                value: Binding(
                    get: { model.effectiveVolumePercent },
                    set: { newValue in
                        model.setVolumePercent(newValue)
                        noteInteraction()
                    }
                ),
                in: 0...100
            )
            .frame(minWidth: 100, idealWidth: 140, maxWidth: 180)
            .tint(MarinerPalette.onMedia)
            .accessibilityLabel(MacPlayerChromeText.volumeLabel(strings))
            .accessibilityValue(volumeAccessibilityValue)
        }
        .padding(.horizontal, MarinerSpacing.sm)
        .padding(.vertical, 6)
        .background(Capsule().fill(controlFill))
        .help(MacPlayerChromeText.volumeLabel(strings))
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
                .background(Circle().fill(controlFill))
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(strings.player.subtitles)
        .accessibilityValue(selectedSubtitleLabel)
        .help(strings.player.subtitles)
    }

    private var selectedSubtitleLabel: String {
        guard let id = model.selectedSubtitleId,
              let track = model.subtitleTracks.first(where: { $0.id == id })
        else { return strings.player.subtitlesOff }
        return track.label
    }

    private func selectSubtitle(_ id: String?) {
        let state = model.subtitleState
        Task { await model.selectSubtitle(id, client: client, state: state) }
    }

    private func transportButton(
        systemName: String,
        label: String,
        flipsInRTL: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .flipsForRightToLeftLayoutDirection(flipsInRTL && layoutDirection == .rightToLeft)
                .font(MarinerTypography.iconBody)
        }
        .buttonStyle(MacPlayerChromeIconButtonStyle(fill: controlFill, size: 44))
        .accessibilityLabel(label)
        .help(label)
    }
}
