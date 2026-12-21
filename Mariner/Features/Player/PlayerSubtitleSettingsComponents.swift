import MarinerKit
import SwiftUI

/// Shared subtitle track presentation helpers used by solo and party settings.
enum PlayerSubtitleTrackPresentation {
    static func detail(for track: SubtitleTrack) -> String? {
        guard track.title?.trimmedNonEmpty != nil,
              let language = track.language?.trimmedNonEmpty
        else { return nil }
        return language.uppercased()
    }

    static func badges(for track: SubtitleTrack, strings: AppStrings) -> [String] {
        var badges: [String] = []
        if track.forced { badges.append(strings.player.subtitleForced) }
        if track.hearingImpaired { badges.append(strings.player.subtitleSdh) }
        return badges
    }

    static func accessibilityLabel(title: String, detail: String?, badges: [String]) -> String {
        var parts = [title]
        if let detail { parts.append(detail) }
        parts.append(contentsOf: badges)
        return parts.joined(separator: ", ")
    }
}

/// Shared selectable/non-interactive subtitle track row. Callers own button
/// wrapping and accessibility traits so selected state stays explicit.
struct PlayerSubtitleTrackRowView: View {
    let title: String
    let detail: String?
    let badges: [String]
    let selected: Bool
    var interactive = true
    @Environment(\.marinerLayout) private var layout
    @Environment(\.layoutDirection) private var layoutDirection

    private var primary: Color {
        selected
            ? MarinerPalette.onPrimary
            : (interactive ? MarinerPalette.textFoam : MarinerPalette.textMuted)
    }

    private var secondary: Color {
        selected ? MarinerPalette.onPrimary.opacity(0.9) : MarinerPalette.textMuted
    }

    var body: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.md) {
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
                    FlowLayout(
                        spacing: MarinerSpacing.xs,
                        mirrorForRightToLeft: layoutDirection == .rightToLeft
                    ) {
                        ForEach(badges, id: \.self) { badge in
                            Text(badge)
                                .font(MarinerTypography.caption2)
                                .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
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
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if selected {
                PlayerSymbolView(systemName: "checkmark", size: 14)
                    .foregroundStyle(MarinerPalette.onPrimary)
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

/// Session-only subtitle sync and style controls shared by solo and party
/// settings sheets. Sync steps clamp to +/-30 seconds; style uses the WebUI
/// options with semantic Dynamic Type tokens.
struct PlayerSubtitleStyleControls: View {
    @MarinerStrings private var strings
    let syncOffset: Double
    let style: SubtitleStyle
    let onAdjustSync: (Double) -> Void
    let onResetSync: () -> Void
    let onStyleChange: (SubtitleStyle) -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @ScaledMetric(relativeTo: .subheadline) private var styleButtonMinimumWidth: CGFloat = 88

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            syncSection
            styleSection
        }
    }

    // MARK: - Sync

    private var syncSection: some View {
        let offsetText = MediaFormatting.subtitleOffsetText(syncOffset, locale: locale)
        let hint = strings.subtitleSyncHint(offsetText)
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.player.subtitleSync)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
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
            isEnabled: syncOffset > SubtitleTiming.offsetRange.lowerBound
        ) {
            onAdjustSync(-SubtitleTiming.step)
        }
    }

    private var earlierButton: some View {
        syncButton(
            systemName: "plus",
            label: strings.player.subtitleSyncEarlier,
            isEnabled: syncOffset < SubtitleTiming.offsetRange.upperBound
        ) {
            onAdjustSync(SubtitleTiming.step)
        }
    }

    private func syncButton(
        systemName: String,
        label: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            PlayerSymbolView(systemName: systemName, size: 20)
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
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .layoutPriority(1)
            .frame(minWidth: 58)
            .accessibilityLabel(text)
    }

    private func resetButton(offsetText: String) -> some View {
        let isEnabled = syncOffset != 0
        return Button {
            onResetSync()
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
                .fixedSize(horizontal: false, vertical: true)
            styleGroup(
                title: strings.player.subtitleSize,
                options: [
                    (SubtitleStyle.Size.small, strings.player.subtitleSizeSmall),
                    (.medium, strings.player.subtitleSizeMedium),
                    (.large, strings.player.subtitleSizeLarge),
                ],
                selected: style.size
            ) { size in
                updateStyle { $0.size = size }
            }
            styleGroup(
                title: strings.player.subtitleColor,
                options: [
                    (SubtitleStyle.Color.light, strings.player.subtitleColorWhite),
                    (.yellow, strings.player.subtitleColorYellow),
                ],
                selected: style.color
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
                selected: style.background
            ) { background in
                updateStyle { $0.background = background }
            }
            styleGroup(
                title: strings.player.subtitlePosition,
                options: [
                    (SubtitleStyle.Position.low, strings.player.subtitlePositionLow),
                    (.high, strings.player.subtitlePositionHigh),
                ],
                selected: style.position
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
        var updated = style
        transform(&updated)
        onStyleChange(updated)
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
                .fixedSize(horizontal: false, vertical: true)
            SubtitleStyleOptionLayout(
                spacing: MarinerSpacing.sm,
                minimumItemWidth: max(88, styleButtonMinimumWidth),
                mirrorForRightToLeft: layoutDirection == .rightToLeft
            ) {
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
                    .multilineTextAlignment(.center)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.6 : 0.75)
                if selected {
                    PlayerSymbolView(systemName: "checkmark", size: 14)
                        .foregroundStyle(MarinerPalette.onPrimary)
                }
            }
            .frame(
                maxWidth: .infinity,
                minHeight: max(44, layout.targets.minimumTargetHeight)
            )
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

/// Pure sizing for the wrapping subtitle-style option layout. Labels keep
/// their natural width when they fit the card, wrap to another row when they
/// do not, and clamp to the available width at large Dynamic Type sizes so a
/// single long localized word never truncates with an ellipsis.
enum SubtitleStyleOptionSizing {
    static func itemWidths(
        idealWidths: [CGFloat],
        minimumItemWidth: CGFloat,
        availableWidth: CGFloat
    ) -> [CGFloat] {
        let finiteAvailable = availableWidth.isFinite ? max(0, availableWidth) : .greatestFiniteMagnitude
        return idealWidths.map { ideal in
            let floored = max(ideal, minimumItemWidth)
            return finiteAvailable.isFinite ? min(floored, finiteAvailable) : floored
        }
    }

    static func rows(
        widths: [CGFloat],
        spacing: CGFloat,
        availableWidth: CGFloat
    ) -> [[Int]] {
        let available = availableWidth.isFinite ? max(0, availableWidth) : .greatestFiniteMagnitude
        var rows: [[Int]] = []
        var current: [Int] = []
        var used: CGFloat = 0
        for (index, width) in widths.enumerated() {
            let next = current.isEmpty ? width : used + spacing + width
            if !current.isEmpty, next > available + 0.5 {
                rows.append(current)
                current = [index]
                used = width
            } else {
                current.append(index)
                used = next
            }
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }
}

/// Adaptive flow layout for subtitle style options. It preserves 44pt touch
/// targets, mirrors reading order in RTL layouts and lets every option size to
/// its localized label instead of forcing equal columns that truncate.
struct SubtitleStyleOptionLayout: Layout {
    var spacing: CGFloat = MarinerSpacing.sm
    var minimumItemWidth: CGFloat = 88
    var mirrorForRightToLeft = false

    private struct Metrics {
        let sizes: [CGSize]
        let rows: [[Int]]
        let rowHeights: [CGFloat]
        let totalWidth: CGFloat
        let totalHeight: CGFloat
    }

    private func metrics(availableWidth: CGFloat, subviews: Subviews) -> Metrics {
        let finiteWidth = availableWidth.isFinite ? max(0, availableWidth) : .greatestFiniteMagnitude
        let idealWidths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let widths = SubtitleStyleOptionSizing.itemWidths(
            idealWidths: idealWidths,
            minimumItemWidth: minimumItemWidth,
            availableWidth: finiteWidth
        )
        let sizes = zip(subviews, widths).map { subview, width in
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            return CGSize(width: width, height: max(size.height, 0))
        }
        let productRows = SubtitleStyleOptionSizing.rows(
            widths: widths,
            spacing: spacing,
            availableWidth: finiteWidth
        )
        let rowHeights = productRows.map { row in
            row.map { sizes[$0].height }.max() ?? 0
        }
        let rowWidths = productRows.map { row in
            row.reduce(CGFloat(0)) { $0 + sizes[$1].width }
                + spacing * CGFloat(max(0, row.count - 1))
        }
        let maxRowWidth = rowWidths.max() ?? 0
        let totalHeight = rowHeights.reduce(0, +)
            + spacing * CGFloat(max(0, productRows.count - 1))
        return Metrics(
            sizes: sizes,
            rows: productRows,
            rowHeights: rowHeights,
            totalWidth: min(maxRowWidth, finiteWidth),
            totalHeight: totalHeight
        )
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let measured = metrics(availableWidth: width, subviews: subviews)
        return CGSize(width: measured.totalWidth, height: measured.totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = metrics(availableWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for (rowIndex, row) in measured.rows.enumerated() {
            let rowHeight = measured.rowHeights[rowIndex]
            let rowWidth = row.reduce(CGFloat(0)) { $0 + measured.sizes[$1].width }
                + spacing * CGFloat(max(0, row.count - 1))
            var x = mirrorForRightToLeft ? bounds.maxX - rowWidth : bounds.minX
            for index in row {
                let size = measured.sizes[index]
                let itemY = y + max(0, (rowHeight - size.height) / 2)
                subviews[index].place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += rowHeight + spacing
        }
    }
}
