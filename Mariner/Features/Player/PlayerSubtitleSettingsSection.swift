import MarinerKit
import SwiftUI

/// Native subtitle controls in the playback settings sheet: explicit Off and
/// text-track selection, honest image-only track notes, and session-only sync
/// and appearance controls.
struct PlayerSubtitleSettingsSection: View {
    @MarinerStrings private var strings
    let model: PlayerModel
    let client: MarinerClient

    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var styleButtonMinimumWidth: CGFloat = 96

    private var textTracks: [SubtitleTrack] {
        model.subtitleTracks.filter(\.servable)
    }

    private var imageTracks: [SubtitleTrack] {
        model.subtitleTracks.filter { !$0.servable }
    }

    private var styleColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: MarinerSpacing.sm)]
        }
        return [
            GridItem(
                .adaptive(minimum: max(88, styleButtonMinimumWidth)),
                spacing: MarinerSpacing.sm
            )
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.subtitles)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            if model.isOfflinePlayback {
                Text(strings.player.subtitlesOfflineNote)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.subtitleTracks.isEmpty {
                Text(strings.player.noSubtitles)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                trackList
                syncSection
                styleSection
            }
        }
    }

    // MARK: - Tracks

    private var trackList: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
            selectionRow(
                title: strings.player.subtitlesOff,
                selected: model.selectedSubtitleId == nil
            ) {
                Task { await model.selectSubtitle(nil, client: client) }
            }
            if model.showsForcedWhileOff {
                Text(strings.player.subtitleForcedWhileOff)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, MarinerSpacing.xs)
            }
            if !textTracks.isEmpty {
                trackGroupHeader(strings.player.subtitleTextGroup)
                ForEach(textTracks) { track in
                    textTrackRow(track)
                }
            }
            if !imageTracks.isEmpty {
                trackGroupHeader(strings.player.subtitleImageGroup)
                Text(strings.player.subtitleImageHint)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(imageTracks) { track in
                    imageTrackRow(track)
                }
            }
        }
    }

    private func trackGroupHeader(_ title: String) -> some View {
        Text(title)
            .font(MarinerTypography.footnoteSemibold)
            .foregroundStyle(MarinerPalette.textMuted)
            .padding(.top, MarinerSpacing.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private func selectionRow(
        title: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            rowContent(
                title: title,
                detail: nil,
                badges: [],
                selected: selected,
                interactive: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func textTrackRow(_ track: SubtitleTrack) -> some View {
        let selected = model.selectedSubtitleId == track.id
        let badges = trackBadges(for: track)
        let detail = trackLanguageDetail(for: track)
        return Button {
            Task { await model.selectSubtitle(track.id, client: client) }
        } label: {
            rowContent(
                title: track.label,
                detail: detail,
                badges: badges,
                selected: selected,
                interactive: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(trackAccessibilityLabel(track.label, detail: detail, badges: badges))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func imageTrackRow(_ track: SubtitleTrack) -> some View {
        let detail = track.burnable
            ? strings.player.subtitleImageOnly
            : strings.player.subtitleNotSupported
        let badges = trackBadges(for: track)
        return rowContent(
            title: track.label,
            detail: detail,
            badges: badges,
            selected: false,
            interactive: false
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(trackAccessibilityLabel(track.label, detail: detail, badges: badges))
    }

    private func rowContent(
        title: String,
        detail: String?,
        badges: [String],
        selected: Bool,
        interactive: Bool
    ) -> some View {
        let primary = selected
            ? MarinerPalette.onPrimary
            : (interactive ? MarinerPalette.textFoam : MarinerPalette.textMuted)
        let secondary = selected
            ? MarinerPalette.onPrimary.opacity(0.9)
            : MarinerPalette.textMuted
        return HStack(alignment: .center, spacing: MarinerSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !badges.isEmpty {
                    badgeRow(badges, selected: selected)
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

    private func badgeRow(_ badges: [String], selected: Bool) -> some View {
        HStack(spacing: MarinerSpacing.xs) {
            ForEach(badges, id: \.self) { badge in
                Text(badge)
                    .font(MarinerTypography.caption2)
                    .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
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

    private func trackBadges(for track: SubtitleTrack) -> [String] {
        var badges: [String] = []
        if track.forced { badges.append(strings.player.subtitleForced) }
        if track.hearingImpaired { badges.append(strings.player.subtitleSdh) }
        return badges
    }

    private func trackLanguageDetail(for track: SubtitleTrack) -> String? {
        guard track.title?.trimmedNonEmpty != nil,
              let language = track.language?.trimmedNonEmpty
        else { return nil }
        return language.uppercased()
    }

    private func trackAccessibilityLabel(
        _ title: String,
        detail: String?,
        badges: [String]
    ) -> String {
        var parts = [title]
        if let detail { parts.append(detail) }
        parts.append(contentsOf: badges)
        return parts.joined(separator: ", ")
    }

    // MARK: - Sync

    private var syncSection: some View {
        let offsetText = MediaFormatting.subtitleOffsetText(model.subtitleSyncOffset, locale: locale)
        let hint = strings.subtitleSyncHint(offsetText)
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.subtitleSync)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(hint)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
                HStack(spacing: MarinerSpacing.xs) {
                    laterButton
                    offsetReadout(offsetText)
                    earlierButton
                }
                resetButton(offsetText: offsetText)
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.5), lineWidth: layout.focus.borderWidth)
        )
    }

    private var laterButton: some View {
        syncButton(systemName: "minus", label: strings.player.subtitleSyncLater) {
            model.adjustSubtitleSyncOffset(by: -SubtitleTiming.step)
        }
    }

    private var earlierButton: some View {
        syncButton(systemName: "plus", label: strings.player.subtitleSyncEarlier) {
            model.adjustSubtitleSyncOffset(by: SubtitleTiming.step)
        }
    }

    private func syncButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainerHigh)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.7), lineWidth: layout.focus.borderWidth)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func offsetReadout(_ text: String) -> some View {
        Text(text)
            .font(MarinerTypography.subheadlineSemibold)
            .monospacedDigit()
            .foregroundStyle(MarinerPalette.textFoam)
            .frame(minWidth: 58)
            .accessibilityLabel(text)
    }

    private func resetButton(offsetText: String) -> some View {
        let isEnabled = model.subtitleSyncOffset != 0
        return Button {
            model.resetSubtitleSyncOffset()
        } label: {
            Text(strings.player.subtitleSyncReset)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(isEnabled ? MarinerPalette.textFoam : MarinerPalette.textMuted)
                .padding(.horizontal, MarinerSpacing.md)
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainerHigh)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.7), lineWidth: layout.focus.borderWidth)
                )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(strings.player.subtitleSyncReset)
        .accessibilityValue(offsetText)
    }

    // MARK: - Style

    private var styleSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            Text(strings.player.subtitleStyle)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
            styleGroup(
                title: strings.player.subtitleSize,
                options: [
                    (SubtitleStyle.Size.small, strings.player.subtitleSizeSmall),
                    (.medium, strings.player.subtitleSizeMedium),
                    (.large, strings.player.subtitleSizeLarge),
                ],
                selected: model.subtitleStyle.size
            ) { size in
                updateStyle { $0.size = size }
            }
            styleGroup(
                title: strings.player.subtitleColor,
                options: [
                    (SubtitleStyle.Color.light, strings.player.subtitleColorWhite),
                    (.yellow, strings.player.subtitleColorYellow),
                ],
                selected: model.subtitleStyle.color
            ) { color in
                updateStyle { $0.color = color }
            }
            styleGroup(
                title: strings.player.subtitleBackground,
                options: [
                    (SubtitleStyle.Background.translucent, strings.player.subtitleBackgroundTranslucent),
                    (.solid, strings.player.subtitleBackgroundSolid),
                    (.none, strings.player.subtitleBackgroundNone),
                ],
                selected: model.subtitleStyle.background
            ) { background in
                updateStyle { $0.background = background }
            }
            styleGroup(
                title: strings.player.subtitlePosition,
                options: [
                    (SubtitleStyle.Position.low, strings.player.subtitlePositionLow),
                    (.high, strings.player.subtitlePositionHigh),
                ],
                selected: model.subtitleStyle.position
            ) { position in
                updateStyle { $0.position = position }
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.5), lineWidth: layout.focus.borderWidth)
        )
    }

    private func updateStyle(_ transform: (inout SubtitleStyle) -> Void) {
        var style = model.subtitleStyle
        transform(&style)
        model.setSubtitleStyle(style)
    }

    private func styleGroup<Value: Hashable>(
        title: String,
        options: [(Value, String)],
        selected: Value,
        onSelect: @escaping (Value) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
            Text(title)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
            LazyVGrid(columns: styleColumns, alignment: .leading, spacing: MarinerSpacing.xs + 2) {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    styleOption(
                        title: title,
                        label: option.1,
                        selected: option.0 == selected
                    ) {
                        onSelect(option.0)
                    }
                }
            }
        }
    }

    private func styleOption(
        title: String,
        label: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: MarinerSpacing.xs) {
                Text(label)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                if selected {
                    Image(systemName: "checkmark")
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(MarinerPalette.onPrimary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, MarinerSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh)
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
        .accessibilityLabel("\(title), \(label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
