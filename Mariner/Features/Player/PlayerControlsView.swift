import MarinerKit
import SwiftUI

/// Overlay controls for the video player: title bar, scrubber, skip and
/// play/pause. The player owns transport; chrome visibility is local to this view.
struct PlayerControlsView: View {
    @MarinerStrings private var strings
    let model: PlayerModel
    let client: MarinerClient
    let onClose: () -> Void
    var onTogglePiP: (() -> Void)?
    var isPiPActive = false

    @Environment(\.marinerLayout) private var layout
    @State private var scrubValue: Double?
    @State private var hidden = false
    @State private var interaction = 0
    @State private var showsSettings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var compactHeight: Bool { verticalSizeClass == .compact }
    private var hasSettings: Bool {
        model.phase == .ready &&
            (model.supportsPlaybackRate || !model.chapters.isEmpty || model.supportsQualityControls)
    }

    private var canFade: Bool {
        model.phase == .ready && model.isPlaying && !model.isBuffering &&
            scrubValue == nil && !voiceOver && !switchControl && scenePhase == .active &&
            !showsSettings
    }

    private var displayedSeconds: Double {
        scrubValue ?? model.position
    }

    var body: some View {
        ZStack {
            if canFade {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { hidden.toggle() }
                    .accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                topBar
                    .background(chromeBarBackground(isTop: true))
                Spacer(minLength: 0)
                if !model.isPlaying, !model.isBuffering, case .ready = model.phase {
                    Button {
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
            }
            .simultaneousGesture(TapGesture().onEnded { interaction += 1 })
            .opacity(hidden && canFade ? 0 : 1)
            .allowsHitTesting(!hidden || !canFade)
            .accessibilityHidden(hidden && canFade)
        }
        .foregroundStyle(MarinerPalette.onMedia)
        .animation(layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion), value: hidden)
        .onChange(of: canFade) { _, allowed in
            if !allowed { hidden = false }
        }
        .task(id: canFade && !hidden ? interaction : nil) {
            guard canFade, !hidden else { return }
            do {
                try await Task.sleep(for: .seconds(4))
                hidden = true
            } catch { return }
        }
        .sheet(isPresented: $showsSettings) {
            PlayerSettingsSheet(model: model)
        }
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(MarinerTypography.bodySemibold)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(controlFill))
            }
            .accessibilityLabel(strings.player.closePlayer)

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
            if let modeLabel = model.modeLabel {
                Text(modeLabel)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, MarinerSpacing.sm)
                    .padding(.vertical, MarinerSpacing.xs)
                    .background(Capsule().fill(controlFill))
                    .accessibilityLabel(strings.playbackMode(modeLabel))
            }
            if hasSettings {
                Button {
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

    private var bottomBar: some View {
        VStack(spacing: compactHeight ? 4 : 10) {
            if let manifest = model.trickplay, let scrubValue {
                TrickplayPreviewView(manifest: manifest, client: client, seconds: scrubValue)
                    .frame(width: compactHeight ? 96 : 160, height: compactHeight ? 54 : 90)
                    .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                            .stroke(MarinerPalette.onMedia.opacity(0.3), lineWidth: 1)
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                    } else {
                        let target = scrubValue ?? model.position
                        scrubValue = nil
                        Task { await model.seek(to: target) }
                    }
                }
            )
            .tint(MarinerPalette.accent)
            .disabled(model.duration <= 0)
            .accessibilityLabel(strings.player.seek)

            HStack {
                Text(MediaFormatting.clockText(seconds: displayedSeconds))
                    .font(.caption.monospacedDigit())
                Spacer()
                Text(MediaFormatting.clockText(seconds: model.duration))
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(MarinerPalette.onMedia.opacity(0.85))

            HStack(spacing: 4) {
                transportButton(
                    systemName: "gobackward.10",
                    label: strings.player.goBack10
                ) {
                    Task { await model.skip(by: -10) }
                }
                Button {
                    model.togglePlayback()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(MarinerTypography.itemTitleSemibold)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(controlFill))
                }
                .accessibilityLabel(model.isPlaying ? strings.common.pause : strings.common.play)
                transportButton(
                    systemName: "goforward.10",
                    label: strings.player.goForward10
                ) {
                    Task { await model.skip(by: 10) }
                }
                if model.subtitleTracks.contains(where: \.servable) {
                    subtitleMenu
                }
                if let onTogglePiP {
                    Button(action: onTogglePiP) {
                        Image(systemName: isPiPActive ? "pip.exit" : "pip.enter")
                            .font(MarinerTypography.iconBody)
                            .foregroundStyle(MarinerPalette.onMedia)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(strings.player.pictureInPicture)
                }
                AirPlayRouteButton()
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(strings.player.airPlay)
            }
            .padding(.bottom, compactHeight ? MarinerSpacing.xs : MarinerSpacing.md)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, compactHeight ? MarinerSpacing.xs : layout.density.detailSpacing)
    }

    @ViewBuilder
    private func chromeBarBackground(isTop: Bool) -> some View {
        if layout.chrome.usesSolidChrome {
            MarinerPalette.surfaceContainerLowest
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
        layout.chrome.usesSolidChrome
            ? MarinerPalette.surfaceContainerHigh
            : MarinerPalette.overlayScrim.opacity(0.75)
    }

    private var subtitleMenu: some View {
        Menu {
            Button {
                Task { await model.selectSubtitle(nil, client: client) }
            } label: {
                if model.selectedSubtitleId == nil {
                    Label(strings.player.subtitlesOff, systemImage: "checkmark")
                } else {
                    Text(strings.player.subtitlesOff)
                }
            }
            ForEach(model.subtitleTracks.filter(\.servable)) { track in
                Button {
                    Task { await model.selectSubtitle(track.id, client: client) }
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
    }

    private func transportButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(MarinerTypography.iconBody)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }
}

/// Native playback settings panel. Solo speed and embedded chapters live here;
/// quality and subtitle follow-ups extend the same scrollable sections.
struct PlayerSettingsSheet: View {
    @MarinerStrings private var strings
    let model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var speedButtonMinimumWidth: CGFloat = 96

    private var detents: Set<PresentationDetent> {
        verticalSizeClass == .compact ? [.large] : [.medium, .large]
    }

    private var speedColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: MarinerSpacing.sm)]
        }
        return [
            GridItem(
                .adaptive(minimum: max(96, speedButtonMinimumWidth)),
                spacing: MarinerSpacing.sm
            )
        ]
    }

    var body: some View {
        let state = model.chapterState
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                    qualitySection
                    if model.supportsPlaybackRate {
                        speedSection
                    }
                    if !state.chapters.isEmpty {
                        chaptersSection(state)
                    }
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .marinerScreenBackground()
            .navigationTitle(strings.player.settings)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
    }

    private var qualityExplanation: String {
        switch model.qualityPresentation {
        case .direct:
            strings.player.qualityDirectNote
        case .adaptive:
            strings.player.qualityAdaptiveNote
        case .offline:
            strings.player.qualityOfflineNote
        }
    }

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.quality)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            Text(qualityExplanation)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if model.supportsQualityControls {
                LazyVStack(spacing: MarinerSpacing.xs + 2) {
                    qualityOption(cap: nil)
                    ForEach(model.availableQualityCaps) { cap in
                        qualityOption(cap: cap)
                    }
                }
            } else if model.qualityPresentation == .adaptive {
                Text(strings.player.qualityUnavailableNote)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func qualityOption(cap: PlaybackQualityCap?) -> some View {
        let selected = model.selectedQualityCap == cap
        let title = cap.map { MediaFormatting.qualityCapTitle($0, locale: locale) }
            ?? strings.player.qualityAutomatic
        let detail = cap.map { MediaFormatting.qualityCapDetail($0, locale: locale) }
            ?? strings.player.qualityAutomaticDescription
        return Button {
            _ = model.setQualityCap(cap)
        } label: {
            HStack(alignment: .center, spacing: MarinerSpacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if selected {
                    Image(systemName: "checkmark")
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(MarinerPalette.onPrimary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, layout.density.cardPadding)
            .padding(.vertical, MarinerSpacing.xs)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.7),
                        lineWidth: layout.focus.borderWidth
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var speedSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.playbackSpeed)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(
                columns: speedColumns,
                alignment: .leading,
                spacing: MarinerSpacing.sm
            ) {
                ForEach(PlaybackSpeed.choices, id: \.self) { rate in
                    speedButton(rate)
                }
            }
        }
    }

    private func speedButton(_ rate: Double) -> some View {
        let selected = abs(model.playbackRate - rate) < 0.001
        let label = MediaFormatting.playbackSpeedText(rate, locale: locale)
        return Button {
            model.setPlaybackRate(rate)
        } label: {
            HStack(spacing: MarinerSpacing.xs) {
                Text(label)
                    .font(MarinerTypography.subheadlineSemibold)
                    .monospacedDigit()
                if selected {
                    Image(systemName: "checkmark")
                        .font(MarinerTypography.captionSemibold)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, MarinerSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.7),
                        lineWidth: layout.focus.borderWidth
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(strings.player.playbackSpeed), \(label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chaptersSection(_ state: PlayerModel.ChapterState) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.chapters)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            LazyVStack(spacing: MarinerSpacing.xs + 2) {
                ForEach(Array(state.chapters.enumerated()), id: \.offset) { index, chapter in
                    chapterRow(chapter, index: index, state: state)
                }
            }
        }
    }

    private func chapterRow(
        _ chapter: MediaMarker,
        index: Int,
        state: PlayerModel.ChapterState
    ) -> some View {
        let active = index == state.activeIndex
        let title = chapter.title?.trimmedNonEmpty ?? strings.chapterNumber(index + 1, locale: locale)
        let time = MediaFormatting.clockText(seconds: chapter.startSeconds)
        return Button {
            dismiss()
            Task { await model.selectChapter(chapter, state: state) }
        } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                        chapterTitle(title, active: active)
                        chapterMeta(time: time, active: active)
                    }
                } else {
                    HStack(alignment: .center, spacing: MarinerSpacing.md) {
                        chapterTitle(title, active: active)
                        chapterMeta(time: time, active: active)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .padding(.horizontal, layout.density.cardPadding)
            .padding(.vertical, MarinerSpacing.xs)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(active ? MarinerPalette.accent.opacity(0.16) : MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        active ? MarinerPalette.accent.opacity(0.6) : MarinerPalette.outlineVariant.opacity(0.5),
                        lineWidth: layout.focus.borderWidth
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(time)")
        .accessibilityValue(active ? strings.player.currentChapter : "")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func chapterTitle(_ title: String, active: Bool) -> some View {
        Text(title)
            .font(active ? MarinerTypography.subheadlineSemibold : MarinerTypography.subheadline)
            .foregroundStyle(MarinerPalette.textFoam)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func chapterMeta(time: String, active: Bool) -> some View {
        HStack(spacing: MarinerSpacing.xs) {
            Text(time)
                .font(MarinerTypography.caption.monospacedDigit())
                .foregroundStyle(MarinerPalette.textMuted)
            if active {
                Image(systemName: "checkmark")
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
            }
        }
    }
}
