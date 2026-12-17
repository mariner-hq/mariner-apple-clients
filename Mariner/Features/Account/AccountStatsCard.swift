import MarinerKit
import SwiftUI

/// Watch statistics summary with a six-month bar chart.
struct AccountStatsCard: View {
    @MarinerStrings private var strings
    let stats: UserStats

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.statsTitle)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
            HStack(spacing: 10) {
                statTile(value: "\(stats.totalCompletedItems)", label: strings.account.statsCompleted)
                statTile(value: "\(stats.totalPlays)", label: strings.account.statsPlays)
                statTile(value: stats.watchedHoursText, label: strings.account.statsWatchTime)
            }
            if !stats.monthly.isEmpty {
                monthlyChart(stats.monthly)
            }
        }
    }

    private func monthlyChart(_ monthly: [MonthlyStat]) -> some View {
        let recent = Array(monthly.suffix(6))
        let maxSeconds = max(recent.map(\.watchedSeconds).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(recent) { entry in
                    VStack(spacing: 4) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: MarinerRadius.xs, style: .continuous)
                            .fill(MarinerPalette.accent)
                            .frame(height: max(4, CGFloat(entry.watchedSeconds) / CGFloat(maxSeconds) * 64))
                        Text(monthLabel(entry.month))
                            .font(.caption2)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(monthLabel(entry.month)): \(MediaFormatting.runtimeText(minutes: max(1, entry.watchedSeconds / 60)) ?? "")")
                }
            }
            .frame(height: 90)
            .padding(MarinerSpacing.md)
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

    private func monthLabel(_ raw: String) -> String {
        let parts = raw.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]), (1...12).contains(month) else {
            return raw
        }
        let symbols = DateFormatter().shortMonthSymbols ?? []
        return month <= symbols.count ? symbols[month - 1] : raw
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(MarinerTypography.itemTitle)
                .foregroundStyle(MarinerPalette.accent)
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MarinerSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

}
