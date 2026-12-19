import MarinerKit
import SwiftUI

enum SubtitleManagementText {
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
        if let fps = candidate.fps {
            parts.append("\(formatFps(fps, locale: locale)) \(strings.subtitles.fps)")
        }
        if let year = candidate.year {
            parts.append(String(year))
        }
        if let uploader = candidate.uploader?.trimmedNonEmpty {
            parts.append(uploader)
        }
        guard !parts.isEmpty else { return nil }
        return MediaFormatting.metadataLine(parts, locale: locale)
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

struct SubtitleBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(MarinerTypography.caption2.weight(.semibold))
            .foregroundStyle(tint)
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

struct SubtitleTrackRow: View {
    @MarinerStrings private var strings
    let track: SubtitleTrack
    let isDeleting: Bool
    let onDelete: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.marinerLayout) private var layout

    private var primaryTitle: String {
        if SubtitleCandidateOrdering.normalizedLanguage(track.language) != nil {
            return SubtitleManagementText.trackLanguage(track, locale: locale)
                ?? SubtitleManagementText.trackName(track, strings: strings, locale: locale)
        }
        return SubtitleManagementText.trackName(track, strings: strings, locale: locale)
    }

    private var secondaryTitle: String? {
        guard SubtitleCandidateOrdering.normalizedLanguage(track.language) != nil else {
            return nil
        }
        return track.title?.trimmedNonEmpty
    }

    private var trackLabel: String {
        SubtitleManagementText.trackName(track, strings: strings, locale: locale)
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
                FlowLayout(spacing: MarinerSpacing.xs + 2) {
                    SubtitleBadge(
                        text: track.format.uppercased(),
                        tint: MarinerPalette.textMuted
                    )
                    if track.forced {
                        SubtitleBadge(
                            text: strings.subtitles.forced,
                            tint: MarinerPalette.warning
                        )
                    }
                    if track.hearingImpaired {
                        SubtitleBadge(
                            text: strings.subtitles.sdH,
                            tint: MarinerPalette.accent
                        )
                    }
                    if !track.servable {
                        SubtitleBadge(
                            text: strings.subtitles.notSupported,
                            tint: MarinerPalette.textMuted
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if track.source == "downloaded" {
                Button(action: onDelete) {
                    Group {
                        if isDeleting {
                            ProgressView()
                                .controlSize(.small)
                                .tint(MarinerPalette.textMuted)
                        } else {
                            Image(systemName: "trash")
                                .font(MarinerTypography.iconBody)
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDeleting)
                .accessibilityLabel(strings.removeTrack(trackLabel))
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
}

struct SubtitleCandidateRow: View {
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
        SubtitleManagementText.candidateName(candidate, strings: strings, locale: locale)
    }

    private var metadata: String? {
        SubtitleManagementText.candidateMetadata(candidate, strings: strings, locale: locale)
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
            FlowLayout(spacing: MarinerSpacing.xs + 2) {
                if perfect {
                    SubtitleBadge(
                        text: strings.subtitles.perfectMatch,
                        tint: MarinerPalette.accent
                    )
                }
                if candidate.hearingImpaired {
                    SubtitleBadge(
                        text: strings.subtitles.sdH,
                        tint: MarinerPalette.accent
                    )
                }
                if candidate.forced {
                    SubtitleBadge(
                        text: strings.subtitles.forced,
                        tint: MarinerPalette.warning
                    )
                }
            }
        }
    }

    private var previewButton: some View {
        Button(action: onPreview) {
            Text(strings.subtitles.preview)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityLabel("\(strings.subtitles.preview), \(name)")
    }

    private var downloadButton: some View {
        Button(action: onDownload) {
            HStack(spacing: MarinerSpacing.xs + 2) {
                if isDownloading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.onPrimary)
                }
                Text(isDownloading ? strings.subtitles.downloading : strings.subtitles.download)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(isDownloading)
        .accessibilityLabel(
            "\(isDownloading ? strings.subtitles.downloading : strings.subtitles.download), \(name)"
        )
    }
}
