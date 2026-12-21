import MarinerKit
import SwiftUI

/// Embedded chapter list shared by solo and party settings sheets. Chapters
/// appear in start order with the current chapter highlighted; selection seeks
/// through the owning transport and is never inferred from chapter ends.
struct PlayerChaptersSectionView: View {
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
