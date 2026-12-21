import MarinerKit
import SwiftUI

/// In-party settings: honest read-only quality and speed explanations plus
/// the shared embedded subtitle burn-in picker with explicit clear.
struct MacPartySettingsView: View {
    @MarinerStrings private var strings
    let model: MacPartyLivePlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(strings.player.settings)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(strings.common.close) {
                    dismiss()
                }
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .accessibilityLabel(strings.common.close)
            }
            .padding(.horizontal, MarinerSpacing.lg)
            .padding(.vertical, MarinerSpacing.md)
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                    infoSection(
                        title: strings.player.quality,
                        note: strings.party.qualityNote,
                        symbol: "slider.horizontal.3"
                    )
                    infoSection(
                        title: strings.player.playbackSpeed,
                        note: strings.party.speedNote,
                        symbol: "speedometer"
                    )
                    subtitlesSection
                }
                .padding(.horizontal, MarinerSpacing.lg)
                .padding(.vertical, MarinerSpacing.md)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
        }
        .frame(minWidth: 440, idealWidth: 520, minHeight: 420, idealHeight: 560)
        .background(MarinerPalette.background)
    }

    private func infoSection(title: String, note: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(title)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: MarinerSpacing.sm) {
                Image(systemName: symbol)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .accessibilityHidden(true)
                Text(note)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(layout.density.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
        }
    }

    private var subtitlesSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.subtitles)
                .font(MarinerTypography.heading)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(strings.party.sharedSubtitlesNote)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            switch model.subtitleDiscoveryPhase {
            case .idle, .loading:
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
            case .failed:
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    Text(strings.player.subtitleDiscoveryFailed)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(strings.common.tryAgain) {
                        model.retrySharedSubtitleTracks()
                    }
                    .buttonStyle(MacLibrarySecondaryButtonStyle())
                    .accessibilityLabel("\(strings.common.tryAgain), \(strings.player.subtitleDiscoveryFailed)")
                }
            case .loaded:
                if model.burnableSubtitleTracks.isEmpty {
                    Text(strings.party.sharedSubtitlesNone)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    loadedTracks
                }
            }
        }
    }

    private var loadedTracks: some View {
        let selected = model.effectiveSharedBurnTrackId
        return VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
            Button {
                Task { await model.clearSharedBurn() }
            } label: {
                trackRow(
                    title: strings.player.subtitlesOff,
                    detail: nil,
                    badges: [],
                    selected: selected == nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.player.subtitlesOff)
            .accessibilityAddTraits(selected == nil ? .isSelected : [])
            .disabled(
                !model.burnTracker.shouldSendClear(currentSharedTrackId: model.sharedBurnTrackId)
                    && selected == nil
            )

            ForEach(model.burnableSubtitleTracks) { track in
                let isSelected = selected == track.id
                Button {
                    Task { await model.selectSharedBurnTrack(track.id) }
                } label: {
                    trackRow(
                        title: track.label,
                        detail: trackDetail(track),
                        badges: trackBadges(track),
                        selected: isSelected
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    trackAccessibilityLabel(
                        track: track,
                        detail: trackDetail(track),
                        badges: trackBadges(track)
                    )
                )
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }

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
                MacPartyNoticeView(
                    text: strings.party.sharedSubtitlesFailed,
                    symbol: "exclamationmark.triangle.fill",
                    tint: MarinerPalette.error
                )
            }

            if model.sharedBurnTrackId != nil, !model.burnTracker.isClearing {
                Button(strings.party.sharedSubtitlesClear) {
                    Task { await model.clearSharedBurn() }
                }
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(model.burnTracker.isPending)
                .accessibilityLabel(strings.party.sharedSubtitlesClear)
            }
        }
    }

    private func trackDetail(_ track: SubtitleTrack) -> String? {
        guard track.title?.trimmedNonEmpty != nil,
              let language = track.language?.trimmedNonEmpty
        else { return nil }
        return language.uppercased()
    }

    private func trackBadges(_ track: SubtitleTrack) -> [String] {
        var badges: [String] = []
        if track.forced { badges.append(strings.player.subtitleForced) }
        if track.hearingImpaired { badges.append(strings.player.subtitleSdh) }
        return badges
    }

    private func trackAccessibilityLabel(
        track: SubtitleTrack,
        detail: String?,
        badges: [String]
    ) -> String {
        var parts = [track.label]
        if let detail { parts.append(detail) }
        parts.append(contentsOf: badges)
        return parts.joined(separator: ", ")
    }

    private func trackRow(
        title: String,
        detail: String?,
        badges: [String],
        selected: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: MarinerSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(
                            selected ? MarinerPalette.onPrimary.opacity(0.9) : MarinerPalette.textMuted
                        )
                }
                if !badges.isEmpty {
                    HStack(spacing: MarinerSpacing.xs) {
                        ForEach(badges, id: \.self) { badge in
                            Text(badge)
                                .font(MarinerTypography.caption2)
                                .foregroundStyle(
                                    selected ? MarinerPalette.onPrimary : MarinerPalette.textMuted
                                )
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
}
