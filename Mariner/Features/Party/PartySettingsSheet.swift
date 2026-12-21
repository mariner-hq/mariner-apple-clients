import MarinerKit
import SwiftUI

/// In-party settings: honest read-only quality/speed explanations, personal
/// sidecar text subtitle controls with session-only sync and style, shared
/// embedded subtitle burn-in authority for the room, and embedded chapters.
struct PartySettingsSheet: View {
    @MarinerStrings private var strings
    let model: PartyLivePlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var detents: Set<PresentationDetent> {
        verticalSizeClass == .compact ? [.large] : [.medium, .large]
    }

    var body: some View {
        let chapterState = model.chapterState
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                    PartySettingsInfoSection(
                        title: strings.player.quality,
                        note: strings.party.qualityNote,
                        symbol: "slider.horizontal.3"
                    )
                    PartySettingsInfoSection(
                        title: strings.player.playbackSpeed,
                        note: strings.party.speedNote,
                        symbol: "speedometer"
                    )
                    subtitlesSection
                    if !chapterState.chapters.isEmpty {
                        PlayerChaptersSectionView(
                            chapters: chapterState.chapters,
                            activeIndex: chapterState.activeIndex
                        ) { chapter in
                            dismiss()
                            Task { await model.selectChapter(chapter, state: chapterState) }
                        }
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

    // MARK: - Subtitles

    private var subtitlesSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.subtitles)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            switch model.subtitleDiscoveryPhase {
            case .idle, .loading:
                discoveryLoadingView
            case .failed:
                discoveryFailedView
            case .loaded:
                loadedSubtitleContent
            }
        }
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
            Button(strings.common.tryAgain) {
                model.retrySubtitles()
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityLabel("\(strings.common.tryAgain), \(strings.player.subtitleDiscoveryFailed)")
        }
    }

    @ViewBuilder
    private var loadedSubtitleContent: some View {
        if model.subtitleTracks.isEmpty {
            message(strings.player.noSubtitles)
        } else {
            VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
                if !model.textSubtitleTracks.isEmpty {
                    textSubtitlesContent
                }
                imageSubtitlesContent
                if !model.unsupportedSubtitleTracks.isEmpty {
                    unsupportedSubtitlesContent
                }
            }
            if !model.textSubtitleTracks.isEmpty {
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

    @ViewBuilder
    private var textSubtitlesContent: some View {
        trackGroupHeader(strings.player.subtitleTextGroup)
        message(strings.party.personalSubtitlesNote)
        selectionRow(
            title: strings.player.subtitlesOff,
            selected: model.selectedSubtitleId == nil
        ) {
            Task { await model.selectSidecarSubtitle(nil) }
        }
        if model.showsForcedWhileOff {
            Text(strings.player.subtitleForcedWhileOff)
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, MarinerSpacing.xs)
        }
        ForEach(model.textSubtitleTracks) { track in
            selectableSidecarTrackRow(track)
        }
        cueStatusView
    }

    private var imageSubtitlesContent: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
            trackGroupHeader(strings.player.subtitleImageGroup)
            if model.imageSubtitleTracks.isEmpty {
                message(strings.party.sharedSubtitlesNone)
            } else {
                message(strings.party.sharedSubtitlesNote)
                ForEach(model.imageSubtitleTracks) { track in
                    if model.burnableSubtitleTracks.contains(track) {
                        selectableBurnTrackRow(track)
                    } else {
                        nonTextTrackRow(track, detail: strings.player.subtitleImageOnly)
                    }
                }
            }
            burnStatusView
            if model.sharedBurnTrackId != nil, !model.burnTracker.isClearing {
                Button(strings.party.sharedSubtitlesClear) {
                    Task { await model.clearSharedBurn() }
                }
                .buttonStyle(SecondaryButtonStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(model.burnTracker.isPending)
            }
        }
    }

    private var unsupportedSubtitlesContent: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
            trackGroupHeader(strings.player.subtitleUnsupportedGroup)
            message(strings.player.subtitleUnsupportedHint)
            ForEach(model.unsupportedSubtitleTracks) { track in
                nonTextTrackRow(track, detail: strings.player.subtitleNotSupported)
            }
        }
    }

    @ViewBuilder
    private var burnStatusView: some View {
        if model.burnTracker.isPending {
            HStack(spacing: MarinerSpacing.sm) {
                ProgressView()
                    .tint(MarinerPalette.accent)
                Text(strings.party.sharedSubtitlesUpdating)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, MarinerSpacing.xs)
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(strings.party.sharedSubtitlesUpdating)
        }
        if model.burnRequestFailed {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(MarinerTypography.caption)
                    .accessibilityHidden(true)
                Text(strings.party.sharedSubtitlesFailed)
                    .font(MarinerTypography.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(MarinerPalette.error)
            .padding(.horizontal, MarinerSpacing.xs)
            .accessibilityElement(children: .combine)
        }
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
                Button(strings.common.tryAgain) {
                    model.retrySubtitles()
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityLabel("\(strings.common.tryAgain), \(strings.player.subtitleCueFailed)")
            }
            .padding(.horizontal, MarinerSpacing.xs)
        case .idle, .loaded:
            EmptyView()
        }
    }

    // MARK: - Rows

    private func message(_ text: String) -> some View {
        Text(text)
            .font(MarinerTypography.footnote)
            .foregroundStyle(MarinerPalette.textMuted)
            .fixedSize(horizontal: false, vertical: true)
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

    private func selectableSidecarTrackRow(_ track: SubtitleTrack) -> some View {
        let selected = model.selectedSubtitleId == track.id
        let detail = PlayerSubtitleTrackPresentation.detail(for: track)
        let badges = PlayerSubtitleTrackPresentation.badges(for: track, strings: strings)
        return Button {
            Task { await model.selectSidecarSubtitle(track.id) }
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

    private func selectableBurnTrackRow(_ track: SubtitleTrack) -> some View {
        let selected = model.effectiveSharedBurnTrackId == track.id
        let detail = PlayerSubtitleTrackPresentation.detail(for: track)
        let badges = PlayerSubtitleTrackPresentation.badges(for: track, strings: strings)
        return Button {
            Task { await model.selectSharedBurnTrack(track.id) }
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

/// Read-only explanation card used by the party settings sheet for quality and
/// playback-speed limits. The note always receives the remaining width and
/// wraps vertically instead of truncating in any locale or Dynamic Type size.
struct PartySettingsInfoSection: View {
    let title: String
    let note: String
    let symbol: String
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(title)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: MarinerSpacing.sm) {
                PlayerSymbolView(systemName: symbol, size: 16)
                    .foregroundStyle(MarinerPalette.textMuted)
                Text(note)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
            }
            .padding(layout.density.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
        }
    }
}
