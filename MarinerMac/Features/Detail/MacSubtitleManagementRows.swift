import Foundation
import MarinerKit
import SwiftUI

/// Locale-aware presentation for the macOS subtitle manager, sharing the
/// provider ordering, language and preview helpers with the shared stores.
enum MacSubtitleManagementText {
    static func headerLine(
        itemTitle: String,
        itemFps: Double?,
        strings: AppStrings,
        locale: Locale
    ) -> String? {
        let title = itemTitle.trimmedNonEmpty
        guard let itemFps, itemFps.isFinite else { return title }
        let fpsText = "\(formatFps(itemFps, locale: locale)) \(strings.subtitles.fps)"
        let parts = [title, fpsText].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return MacMediaFormatting.metadataLine(parts, locale: locale).trimmedNonEmpty
    }

    static func trackLanguage(_ track: SubtitleTrack, locale: Locale) -> String? {
        SubtitleLanguage.displayName(for: track.language, locale: locale)
    }

    static func trackName(
        _ track: SubtitleTrack,
        strings: AppStrings,
        locale: Locale
    ) -> String {
        if let title = track.title?.trimmedNonEmpty { return title }
        if let language = trackLanguage(track, locale: locale) { return language }
        return track.format.uppercased()
    }

    static func candidateName(
        _ candidate: SubtitleCandidate,
        strings: AppStrings,
        locale: Locale
    ) -> String {
        if let release = candidate.releaseName?.trimmedNonEmpty { return release }
        if let title = candidate.title?.trimmedNonEmpty { return title }
        if let language = SubtitleLanguage.displayName(for: candidate.language, locale: locale) {
            return language
        }
        if let language = candidate.language?.trimmedNonEmpty { return language }
        return candidate.provider
    }

    static func candidateMetadata(
        _ candidate: SubtitleCandidate,
        strings: AppStrings,
        locale: Locale
    ) -> String? {
        var parts: [String] = []
        if let flag = SubtitleLanguage.flag(for: candidate.language),
           let language = SubtitleLanguage.displayName(for: candidate.language, locale: locale) {
            parts.append("\(flag) \(language)")
        } else if let language = SubtitleLanguage.displayName(for: candidate.language, locale: locale) {
            parts.append(language)
        }
        if let downloads = candidate.downloads {
            parts.append("\(formatCount(downloads, locale: locale)) \(strings.subtitles.downloads)")
        }
        if let fps = candidate.fps, fps.isFinite {
            parts.append("\(formatFps(fps, locale: locale)) \(strings.subtitles.fps)")
        }
        if let year = candidate.year {
            parts.append(String(year))
        }
        if let uploader = candidate.uploader?.trimmedNonEmpty {
            parts.append(uploader)
        }
        guard !parts.isEmpty else { return nil }
        return MacMediaFormatting.metadataLine(parts, locale: locale).trimmedNonEmpty
    }

    static func formatCount(_ count: Int, locale: Locale) -> String {
        let value = Double(count)
        if count >= 1_000_000 {
            let formatted = (value / 1_000_000).formatted(
                .number.precision(.fractionLength(1)).locale(locale)
            )
            return formatted + "M"
        }
        if count >= 1_000 {
            let formatted = (value / 1_000).formatted(
                .number.precision(.fractionLength(1)).locale(locale)
            )
            return formatted + "k"
        }
        return count.formatted(.number.locale(locale))
    }

    static func formatFps(_ fps: Double, locale: Locale) -> String {
        fps.formatted(.number.precision(.fractionLength(0...3)).locale(locale))
    }
}

struct MacSubtitleBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(MarinerTypography.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, MarinerSpacing.sm)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(tint.opacity(0.16))
            )
            .overlay(
                Capsule().stroke(tint.opacity(0.35), lineWidth: 1)
            )
    }
}

/// One discoverable subtitle track with source flags and confirmed deletion
/// for provider-downloaded tracks only.
struct MacSubtitleTrackRow: View {
    @MarinerStrings private var strings
    let track: SubtitleTrack
    let isDeleting: Bool
    let onDelete: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.marinerLayout) private var layout

    private var primaryTitle: String {
        if SubtitleCandidateOrdering.normalizedLanguage(track.language) != nil {
            return MacSubtitleManagementText.trackLanguage(track, locale: locale)
                ?? MacSubtitleManagementText.trackName(
                    track,
                    strings: strings,
                    locale: locale
                )
        }
        return MacSubtitleManagementText.trackName(track, strings: strings, locale: locale)
    }

    private var secondaryTitle: String? {
        guard SubtitleCandidateOrdering.normalizedLanguage(track.language) != nil else {
            return nil
        }
        return track.title?.trimmedNonEmpty
    }

    private var trackLabel: String {
        MacSubtitleManagementText.trackName(track, strings: strings, locale: locale)
    }

    var body: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.sm) {
            VStack(alignment: .leading, spacing: MarinerSpacing.xs + 2) {
                HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.xs) {
                    if let flag = SubtitleLanguage.flag(for: track.language) {
                        Text(flag)
                            .accessibilityHidden(true)
                    }
                    Text(primaryTitle)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let secondaryTitle {
                    Text(secondaryTitle)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                MacBrowseFlowLayout(spacing: MarinerSpacing.xs + 2) {
                    MacSubtitleBadge(
                        text: track.format.uppercased(),
                        tint: MarinerPalette.textMuted
                    )
                    if track.forced {
                        MacSubtitleBadge(
                            text: strings.subtitles.forced,
                            tint: MarinerPalette.warning
                        )
                    }
                    if track.hearingImpaired {
                        MacSubtitleBadge(
                            text: strings.subtitles.sdH,
                            tint: MarinerPalette.accent
                        )
                    }
                    if !track.servable {
                        MacSubtitleBadge(
                            text: strings.subtitles.notSupported,
                            tint: MarinerPalette.textMuted
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if track.source == "downloaded" {
                deleteButton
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
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
    }

    private var deleteButton: some View {
        let label = strings.removeTrack(trackLabel)
        let target = max(44, layout.targets.minimumTargetHeight)
        return MacHomeFocusableButton(
            accessibilityLabel: label,
            cornerRadius: target / 2,
            action: onDelete
        ) {
            Group {
                if isDeleting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "trash")
                        .font(MarinerTypography.iconBody)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: target, height: target)
            .contentShape(Rectangle())
        }
        .disabled(isDeleting)
        .help(label)
    }
}

/// One provider subtitle candidate with timing-aware badges and explicit
/// preview/download actions. Buttons stack at accessibility text sizes.
struct MacSubtitleCandidateRow: View {
    @MarinerStrings private var strings
    let candidate: SubtitleCandidate
    let itemFps: Double?
    let isDownloading: Bool
    let onPreview: () -> Void
    let onDownload: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    private var name: String {
        MacSubtitleManagementText.candidateName(candidate, strings: strings, locale: locale)
    }

    private var metadata: String? {
        MacSubtitleManagementText.candidateMetadata(candidate, strings: strings, locale: locale)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                Text(name)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let metadata {
                    Text(metadata)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                badges
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    previewButton
                    downloadButton
                }
            } else {
                HStack(spacing: MarinerSpacing.sm) {
                    previewButton
                    downloadButton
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
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var badges: some View {
        let perfect = SubtitleCandidateOrdering.isPerfectMatch(candidate, itemFps: itemFps)
        if perfect || candidate.hearingImpaired || candidate.forced {
            MacBrowseFlowLayout(spacing: MarinerSpacing.xs + 2) {
                if perfect {
                    MacSubtitleBadge(
                        text: strings.subtitles.perfectMatch,
                        tint: MarinerPalette.accent
                    )
                }
                if candidate.hearingImpaired {
                    MacSubtitleBadge(
                        text: strings.subtitles.sdH,
                        tint: MarinerPalette.accent
                    )
                }
                if candidate.forced {
                    MacSubtitleBadge(
                        text: strings.subtitles.forced,
                        tint: MarinerPalette.warning
                    )
                }
            }
        }
    }

    private var previewButton: some View {
        let label = "\(strings.subtitles.preview), \(name)"
        return MacHomeFocusableButton(accessibilityLabel: label, action: onPreview) {
            MacHomeButtonLabel(title: strings.subtitles.preview, primary: false)
        }
        .help(label)
    }

    private var downloadButton: some View {
        let title = isDownloading ? strings.subtitles.downloading : strings.subtitles.download
        let label = "\(title), \(name)"
        return MacHomeFocusableButton(accessibilityLabel: label, action: onDownload) {
            MacHomeButtonLabel(
                title: title,
                symbol: "arrow.down.circle",
                primary: true,
                busy: isDownloading
            )
        }
        .disabled(isDownloading)
        .help(label)
    }
}

/// Language filter control for provider results with a visible selection
/// state, flag badge and full-width accessible row at large text sizes.
struct MacSubtitleLanguageChip: View {
    let title: String
    let flag: String?
    let selected: Bool
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        MacHomeFocusableButton(
            accessibilityLabel: title,
            cornerRadius: MarinerRadius.chip,
            action: action
        ) {
            HStack(spacing: MarinerSpacing.xs) {
                if let flag {
                    Text(flag)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(
                        selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam
                    )
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, MarinerSpacing.md)
            .frame(
                minHeight: max(44, layout.targets.minimumTargetHeight),
                alignment: .leading
            )
            .frame(
                maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
                alignment: .leading
            )
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(
                        selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .stroke(
                        selected
                            ? MarinerPalette.accent
                            : MarinerPalette.outlineVariant.opacity(0.6),
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous))
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
