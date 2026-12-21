import MarinerKit
import SwiftUI

/// Native macOS playback settings sheet. Solo quality, speed, audio,
/// subtitles and embedded chapters live in one scrollable panel.
struct MacPlayerSettingsView: View {
    @MarinerStrings private var strings
    let model: MacPlayerModel
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var speedColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: MarinerSpacing.sm)]
        }
        return [
            GridItem(
                .adaptive(minimum: 96),
                spacing: MarinerSpacing.sm
            )
        ]
    }

    var body: some View {
        let state = model.chapterState
        VStack(spacing: 0) {
            HStack {
                Text(strings.player.settings)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(strings.common.close) { dismiss() }
                    .buttonStyle(MacLibrarySecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.vertical, MarinerSpacing.md)
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                    qualitySection
                    if model.supportsAudioTrackSelection {
                        audioSection
                    }
                    if model.supportsPlaybackRate {
                        speedSection
                    }
                    MacPlayerSubtitleSettingsView(model: model, client: client)
                    if !state.chapters.isEmpty {
                        MacPlayerChaptersSection(
                            chapters: state.chapters,
                            activeIndex: state.activeIndex
                        ) { chapter in
                            dismiss()
                            Task { await model.selectChapter(chapter, state: state) }
                        }
                    }
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 480, idealHeight: 620)
        .background(MarinerPalette.background)
    }

    private var qualityExplanation: String {
        if model.didFallBackToHLS {
            return strings.player.qualityFallbackNote
        }
        switch model.qualityPresentation {
        case .direct:
            return strings.player.qualityDirectNote
        case .adaptive:
            return strings.player.qualityAdaptiveNote
        case .offline:
            return strings.player.qualityOfflineNote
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

    private var audioSection: some View {
        let presentations = MediaFormatting.audioOptionPresentations(
            for: model.audioOptions,
            locale: locale
        )
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.audio)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            LazyVStack(spacing: MarinerSpacing.xs + 2) {
                ForEach(model.audioOptions) { option in
                    audioOptionRow(
                        option,
                        presentation: presentations[option.id]
                            ?? MediaFormatting.audioOptionPresentation(option, locale: locale)
                    )
                }
            }
            if model.audioSelectionApplyFailed {
                Text(strings.player.audioSelectionFailed)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(strings.player.audioSelectionFailed)
            }
        }
    }

    private func audioOptionRow(
        _ option: PlaybackAudioOption,
        presentation: PlaybackAudioOptionPresentation
    ) -> some View {
        let selected = model.selectedAudioOptionID == option.id
        let state = model.audioState
        let primary = selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam
        let secondary = selected ? MarinerPalette.onPrimary.opacity(0.9) : MarinerPalette.textMuted
        return Button {
            model.selectAudioOption(option.id, state: state)
        } label: {
            HStack(alignment: .center, spacing: MarinerSpacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(presentation.title)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = presentation.detail {
                        Text(detail)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !presentation.badges.isEmpty {
                        audioBadgeRow(presentation.badges, selected: selected)
                    }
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
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func audioBadgeRow(_ badges: [String], selected: Bool) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 72), alignment: .leading)],
            alignment: .leading,
            spacing: MarinerSpacing.xs
        ) {
            ForEach(badges, id: \.self) { badge in
                Text(badge)
                    .font(MarinerTypography.caption2)
                    .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, MarinerSpacing.xs)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(
                            selected
                                ? MarinerPalette.onPrimary.opacity(0.16)
                                : MarinerPalette.surfaceContainerHigh
                        )
                    )
            }
        }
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

}

/// Shared chapter list for solo and party settings sheets. Selecting a chapter
/// invokes the caller's authority-aware seek and never infers chapter ends.
struct MacPlayerChaptersSection: View {
    @MarinerStrings private var strings
    let chapters: [MediaMarker]
    let activeIndex: Int
    let onSelect: (MediaMarker) -> Void

    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.chapters)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            LazyVStack(spacing: MarinerSpacing.xs + 2) {
                ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                    chapterRow(chapter, index: index)
                }
            }
        }
    }

    private func chapterRow(_ chapter: MediaMarker, index: Int) -> some View {
        let active = index == activeIndex
        let title = chapter.title?.trimmedNonEmpty ?? strings.chapterNumber(index + 1, locale: locale)
        let time = MediaFormatting.clockText(seconds: chapter.startSeconds)
        return Button {
            onSelect(chapter)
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
