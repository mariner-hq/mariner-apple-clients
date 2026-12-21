import MarinerKit
import SwiftUI

/// Native navigation link with a visible theme focus ring so keyboard users
/// can traverse season and episode detail links on macOS.
struct MacLibraryFocusableNavigationLink<Value: Hashable, Label: View>: View {
    let value: Value
    let accessibilityLabel: String
    var cornerRadius: CGFloat = MarinerRadius.medium
    @ViewBuilder let label: () -> Label
    @FocusState private var isFocused: Bool
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        NavigationLink(value: value) {
            label()
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(MacHomePressButtonStyle())
        .focused($isFocused)
        .focusEffectDisabled()
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                        lineWidth: layout.focus.ringWidth
                    )
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Season episode entry: the row opens episode detail, and a separate
/// accessible Play control starts playback only when a handler is installed
/// and the episode source is present.
struct MacLibraryEpisodeEntry: View {
    @MarinerStrings private var strings
    let episode: MediaItem
    let client: MarinerClient
    let showsRating: Bool
    let macPlay: (@MainActor @Sendable (MediaItem) -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale

    private var canPlay: Bool {
        MacDetailActionPolicy.episodeCanPlay(episode, hasPlayHandler: macPlay != nil)
    }

    private var detailAccessibilityLabel: String {
        MacDetailActionPolicy.episodeDetailAccessibilityLabel(
            episode,
            showsRating: showsRating,
            strings: strings,
            locale: locale
        )
    }

    var body: some View {
        let stack = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: layout.density.rowSpacing))
            : AnyLayout(HStackLayout(alignment: .center, spacing: layout.density.rowSpacing))
        stack {
            MacLibraryFocusableNavigationLink(
                value: MacMediaTarget.item(episode.id),
                accessibilityLabel: detailAccessibilityLabel
            ) {
                MacLibraryEpisodeRow(
                    episode: episode,
                    client: client,
                    showsRating: showsRating,
                    showsPlayBadge: canPlay
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            playButton
        }
    }

    @ViewBuilder
    private var playButton: some View {
        if canPlay, let macPlay {
            MacHomeFocusableButton(
                accessibilityLabel: strings.playNamed(episode.displayTitle),
                cornerRadius: 24,
                action: { macPlay(episode) }
            ) {
                Image(systemName: "play.fill")
                    .font(MarinerTypography.iconHeadline)
                    .foregroundStyle(MarinerPalette.onPrimary)
                    .frame(width: 48, height: 48)
                    .background(MarinerPalette.accent, in: Circle())
                    .contentShape(Circle())
            }
            .help(strings.playNamed(episode.displayTitle))
        }
    }
}

/// Trailer links with a safe external URL check; empty sections stay hidden.
struct MacLibraryTrailersSection: View {
    @MarinerStrings private var strings
    let trailers: [TrailerSummary]
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    private var playable: [(url: URL, title: String)] {
        trailers.compactMap { trailer in
            guard let raw = trailer.url?.trimmedNonEmpty,
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else { return nil }
            let title = trailer.name?.trimmedNonEmpty
                ?? trailer.kind?.trimmedNonEmpty
                ?? strings.detail.trailers
            return (url, title)
        }
    }

    var body: some View {
        if !playable.isEmpty {
            MacLibraryDetailSection(title: strings.detail.trailers) {
                MacLibraryDetailCard {
                    VStack(alignment: .leading, spacing: MarinerSpacing.ten) {
                        ForEach(Array(playable.enumerated()), id: \.offset) { index, item in
                            if index > 0 {
                                Divider()
                                    .overlay(MarinerPalette.outlineVariant.opacity(0.35))
                            }
                            Link(destination: item.url) {
                                HStack(spacing: MarinerSpacing.sm) {
                                    Image(systemName: "play.rectangle.fill")
                                        .foregroundStyle(MarinerPalette.accent)
                                        .accessibilityHidden(true)
                                    Text(item.title)
                                        .font(MarinerTypography.subheadlineSemibold)
                                        .foregroundStyle(MarinerPalette.textFoam)
                                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.up.right.square")
                                        .font(MarinerTypography.caption)
                                        .foregroundStyle(MarinerPalette.textMuted)
                                        .accessibilityHidden(true)
                                }
                                .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                            }
                            .accessibilityLabel(item.title)
                        }
                    }
                }
            }
        }
    }
}

/// Presentational episode card with localized metadata, progress, overview
/// and an honest missing-source status. The entry above owns navigation and
/// playback controls.
struct MacLibraryEpisodeRow: View {
    @MarinerStrings private var strings
    let episode: MediaItem
    let client: MarinerClient
    let showsRating: Bool
    let showsPlayBadge: Bool
    @Environment(\.locale) private var locale
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                stackedLayout
            } else {
                ViewThatFits(in: .horizontal) {
                    sideBySideLayout
                        .frame(
                            minWidth: MacDetailActionPolicy.episodeRowSideBySideMinimumWidth,
                            alignment: .leading
                        )
                    stackedLayout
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
                .stroke(
                    MarinerPalette.outlineVariant.opacity(
                        layout.chrome.usesSolidChrome ? 0.65 : 0.35
                    ),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            MacDetailActionPolicy.episodeAccessibilityLabel(
                episode,
                showsRating: showsRating,
                strings: strings,
                locale: locale
            )
        )
    }

    private var sideBySideLayout: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.md) {
            artwork(fullWidth: false)
            episodeText
        }
    }

    private var stackedLayout: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            artwork(fullWidth: true)
            episodeText
        }
    }

    private var episodeText: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let number = episode.episodeNumber {
                Text(strings.episodeNumber(number, locale: locale))
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(episode.displayTitle)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if let metadata = MacDetailActionPolicy.episodeMetadata(
                episode,
                showsRating: showsRating,
                locale: locale
            ) {
                Text(metadata)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if episode.missingSince != nil {
                missingStatus
            }
            if let overview = episode.overview?.trimmedNonEmpty {
                Text(overview)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func artwork(fullWidth: Bool) -> some View {
        Rectangle()
            .fill(MarinerPalette.surfaceContainerHigh)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                MacArtwork(
                    client: client,
                    path: MacDetailActionPolicy.heroArtworkPath(
                        backdrop: episode.backdropUrl,
                        poster: episode.posterUrl
                    )
                )
            }
            .overlay(alignment: .bottom) {
                if let progress = episode.progressFraction {
                    MacLibraryProgressLine(value: progress)
                        .padding(.horizontal, MarinerSpacing.xs)
                        .padding(.bottom, MarinerSpacing.xs)
                }
            }
            .overlay {
                if showsPlayBadge {
                    Image(systemName: "play.fill")
                        .font(MarinerTypography.iconBody)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .padding(MarinerSpacing.ten)
                        .background(MarinerPalette.overlayScrim, in: Circle())
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: fullWidth ? .infinity : 146)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
            )
            .accessibilityHidden(true)
    }

    private var missingStatus: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.xs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.warning)
                .accessibilityHidden(true)
            Text(strings.detail.sourceUnavailable)
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
