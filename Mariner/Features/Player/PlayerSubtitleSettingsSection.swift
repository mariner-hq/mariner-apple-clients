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

    private var textTracks: [SubtitleTrack] {
        model.subtitleTracks.filter { $0.subtitleKind == .text }
    }

    private var imageTracks: [SubtitleTrack] {
        model.subtitleTracks.filter { $0.subtitleKind == .image }
    }

    private var unsupportedTracks: [SubtitleTrack] {
        model.subtitleTracks.filter { $0.subtitleKind == .unsupported }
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
                PlayerSubtitleStyleControls(
                    syncOffset: model.subtitleSyncOffset,
                    style: model.subtitleStyle,
                    onAdjustSync: { model.adjustSubtitleSyncOffset(by: $0) },
                    onResetSync: { model.resetSubtitleSyncOffset() },
                    onStyleChange: { model.setSubtitleStyle($0) }
                )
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
            PlayerSubtitleTrackRowView(
                title: title,
                detail: nil,
                badges: [],
                selected: selected
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func selectableTrackRow(_ track: SubtitleTrack) -> some View {
        let selected = model.selectedSubtitleId == track.id
        let badges = PlayerSubtitleTrackPresentation.badges(for: track, strings: strings)
        let detail = PlayerSubtitleTrackPresentation.detail(for: track)
        return Button {
            selectSubtitle(track.id)
        } label: {
            PlayerSubtitleTrackRowView(
                title: track.label,
                detail: detail,
                badges: badges,
                selected: selected
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            PlayerSubtitleTrackPresentation.accessibilityLabel(
                title: track.label,
                detail: detail,
                badges: badges
            )
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func nonTextTrackRow(_ track: SubtitleTrack, detail: String) -> some View {
        let badges = PlayerSubtitleTrackPresentation.badges(for: track, strings: strings)
        return PlayerSubtitleTrackRowView(
            title: track.label,
            detail: detail,
            badges: badges,
            selected: false,
            interactive: false
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            PlayerSubtitleTrackPresentation.accessibilityLabel(
                title: track.label,
                detail: detail,
                badges: badges
            )
        )
    }
}
