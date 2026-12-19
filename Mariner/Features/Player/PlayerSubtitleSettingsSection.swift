import MarinerKit
import SwiftUI

/// Native subtitle controls in the playback settings sheet: discovery and cue
/// loading states with retry, explicit Off and text-track selection, honest
/// image-only and unsupported track notes, and session-only sync and style
/// controls for text tracks.
struct PlayerSubtitleSettingsSection: View {
    @MarinerStrings private var strings
    let model: PlayerModel
    let client: MarinerClient

    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var styleButtonMinimumWidth: CGFloat = 96

    private var textTracks: [SubtitleTrack] {
        model.subtitleTracks.filter { $0.subtitleKind == .text }
    }

    private var imageTracks: [SubtitleTrack] {
        model.subtitleTracks.filter { $0.subtitleKind == .image }
    }

    private var unsupportedTracks: [SubtitleTrack] {
        model.subtitleTracks.filter { $0.subtitleKind == .unsupported }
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
                message(strings.player.subtitlesOfflineNote)
            } else {
                switch model.subtitleDiscoveryState {
                case .idle, .loading:
                    discoveryLoadingView
                case .failed:
                    discoveryFailedView
                case .loaded:
                    loadedContent
                }
            }
        }
    }

    @ViewBuilder
    private var loadedContent: some View {
        if model.subtitleTracks.isEmpty {
            message(strings.player.noSubtitles)
        } else {
            trackList
            if !textTracks.isEmpty {
                syncSection
                styleSection
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var discoveryLoadingView: some View {
        HStack(spacing: MarinerSpacing.sm) {
            ProgressView()
                .tint(MarinerPalette.accent)
            Text(strings.player.subtitleLoading)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strings.player.subtitleLoading)
    }

    private var discoveryFailedView: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            message(strings.player.subtitleDiscoveryFailed)
            retryButton(
                accessibilityLabel: "\(strings.common.tryAgain), \(strings.player.subtitleDiscoveryFailed)"
            ) {
                retrySubtitles()
            }
        }
    }

    // MARK: - Tracks

    private var trackList: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
            if showsOffRow {
                selectionRow(
                    title: strings.player.subtitlesOff,
                    selected: model.selectedSubtitleId == nil
                ) {
                    selectSubtitle(nil)
                }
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
                    selectableTrackRow(track)
                }
                cueStatusView
            }
            if !imageTracks.isEmpty {
                trackGroupHeader(strings.player.subtitleImageGroup)
                message(
                    model.canBurnInImageSubtitles
                        ? strings.player.subtitleImageBurnHint
                        : strings.player.subtitleImageHint
                )
                ForEach(imageTracks) { track in
                    if model.canSelectSubtitleTrack(track) {
                        selectableTrackRow(track)
                    } else {
                        nonTextTrackRow(
                            track,
                            detail: strings.player.subtitleImageOnly
                        )
                    }
                }
                subtitleBurnStatusView
            }
            if !unsupportedTracks.isEmpty {
                trackGroupHeader(strings.player.subtitleUnsupportedGroup)
                message(strings.player.subtitleUnsupportedHint)
                ForEach(unsupportedTracks) { track in
                    nonTextTrackRow(
                        track,
                        detail: strings.player.subtitleNotSupported
                    )
                }
            }
        }
    }

    private var showsOffRow: Bool {
        !textTracks.isEmpty
            || imageTracks.contains(where: { model.canSelectSubtitleTrack($0) })
            || model.requestedBurnSubtitleTrackId != nil
    }

    @ViewBuilder
    private var subtitleBurnStatusView: some View {
        if model.isSubtitleBurnInPending {
            let label = model.pendingBurnSubtitleTrackId == nil
                ? strings.player.subtitleBurnClearing
                : strings.player.subtitleBurnRequesting
            HStack(spacing: MarinerSpacing.sm) {
                ProgressView()
                    .tint(MarinerPalette.accent)
                Text(label)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, MarinerSpacing.xs)
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
        } else if let failure = model.subtitleBurnFailure {
            subtitleBurnFailureView(failure)
        } else if let requested = model.requestedBurnSubtitleTrackId,
                  requested == model.selectedSubtitleId {
            Text(strings.player.subtitleBurnRequested)
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, MarinerSpacing.xs)
                .accessibilityLabel(strings.player.subtitleBurnRequested)
        }
    }

    private func subtitleBurnFailureView(_ failure: SubtitleBurnInFailure) -> some View {
        let headline = failure.desiredBurnTrackId == nil
            ? strings.player.subtitleBurnClearFailed
            : strings.player.subtitleBurnFailed
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(headline)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
            if !failure.message.isEmpty {
                Text(failure.message)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: MarinerSpacing.sm) {
                    burnRetryButton(headline: headline)
                    burnRevertButton(headline: headline)
                }
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    burnRetryButton(headline: headline)
                    burnRevertButton(headline: headline)
                }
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

    private func burnRetryButton(headline: String) -> some View {
        retryButton(accessibilityLabel: "\(strings.common.tryAgain), \(headline)") {
            retryBurn()
        }
    }

    private func burnRevertButton(headline: String) -> some View {
        Button(strings.player.subtitleBurnRevert) {
            revertBurn()
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityLabel("\(strings.player.subtitleBurnRevert), \(headline)")
    }

    @ViewBuilder
    private var cueStatusView: some View {
        switch model.subtitleCueLoadState {
        case .loading:
            HStack(spacing: MarinerSpacing.sm) {
                ProgressView()
                    .tint(MarinerPalette.accent)
                Text(strings.player.subtitleCueLoading)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, MarinerSpacing.xs)
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(strings.player.subtitleCueLoading)
        case .failed:
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                message(strings.player.subtitleCueFailed)
                retryButton(
                    accessibilityLabel: "\(strings.common.tryAgain), \(strings.player.subtitleCueFailed)"
                ) {
                    retrySubtitles()
                }
            }
            .padding(.horizontal, MarinerSpacing.xs)
        case .idle, .loaded:
            EmptyView()
        }
    }

    private func retryButton(
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(strings.common.tryAgain, action: action)
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityLabel(accessibilityLabel)
    }

    private func selectSubtitle(_ id: String?) {
        let state = model.subtitleState
        Task { await model.selectSubtitle(id, client: client, state: state) }
    }

    private func retrySubtitles() {
        let state = model.subtitleState
        Task { await model.retrySubtitles(client: client, state: state) }
    }

    private func retryBurn() {
        let state = model.subtitleState
        Task { await model.retrySubtitleBurn(client: client, state: state) }
    }

    private func revertBurn() {
        let state = model.subtitleState
        Task { await model.revertSubtitleBurn(client: client, state: state) }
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

    private func selectableTrackRow(_ track: SubtitleTrack) -> some View {
        let selected = model.selectedSubtitleId == track.id
        let badges = trackBadges(for: track)
        let detail = trackLanguageDetail(for: track)
        return Button {
            selectSubtitle(track.id)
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

    private func nonTextTrackRow(_ track: SubtitleTrack, detail: String) -> some View {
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
        syncButton(
            systemName: "minus",
            label: strings.player.subtitleSyncLater,
            isEnabled: model.subtitleSyncOffset > SubtitleTiming.offsetRange.lowerBound
        ) {
            model.adjustSubtitleSyncOffset(by: -SubtitleTiming.step)
        }
    }

    private var earlierButton: some View {
        syncButton(
            systemName: "plus",
            label: strings.player.subtitleSyncEarlier,
            isEnabled: model.subtitleSyncOffset < SubtitleTiming.offsetRange.upperBound
        ) {
            model.adjustSubtitleSyncOffset(by: SubtitleTiming.step)
        }
    }

    private func syncButton(
        systemName: String,
        label: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(MarinerTypography.iconBody)
                .foregroundStyle(isEnabled ? MarinerPalette.textFoam : MarinerPalette.textMuted)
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
        .disabled(!isEnabled)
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
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.8)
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
