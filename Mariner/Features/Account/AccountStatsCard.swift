import MarinerKit
import SwiftUI

/// Watch statistics summary with a six-month bar chart.
struct AccountStatsCard: View {
    @MarinerStrings private var strings
    let stats: UserStats
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.statsTitle)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
            let row = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.lg))
                : AnyLayout(HStackLayout(alignment: .top, spacing: MarinerSpacing.md))
            row {
                statTile(value: "\(stats.totalCompletedItems)", label: strings.account.statsCompleted)
                statTile(value: "\(stats.totalPlays)", label: strings.account.statsPlays)
                statTile(value: stats.watchedHoursText(locale: locale), label: strings.account.statsWatchTime)
            }
            if !stats.monthly.isEmpty {
                monthlyChart(stats.monthly)
            }
        }
        .padding(MarinerSpacing.lg)
        .modifier(ArtworkFrame())
    }

    private func monthlyChart(_ monthly: [MonthlyStat]) -> some View {
        let recent = Array(monthly.suffix(6))
        let maxSeconds = max(recent.map(\.watchedSeconds).max() ?? 1, 1)
        let stack = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: MarinerSpacing.sm))
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let symbols = calendar.shortMonthSymbols
        return stack {
            ForEach(recent) { entry in
                let month = monthLabel(entry.month, symbols: symbols)
                let duration = Duration.seconds(entry.watchedSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds],
                                                                                     width: .abbreviated).locale(locale))
                if typeSize.isAccessibilitySize {
                    Text("\(month) · \(duration)")
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textFoam)
                } else {
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: MarinerRadius.xs, style: .continuous)
                            .fill(LinearGradient(colors: [MarinerPalette.accent, MarinerPalette.accent.opacity(0.35)],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(height: max(0, CGFloat(entry.watchedSeconds) / CGFloat(maxSeconds) * 64))
                        Text(month)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(month): \(duration)")
                }
            }
        }
        .padding(.top, MarinerSpacing.md)
    }

    private func monthLabel(_ raw: String, symbols: [String]) -> String {
        let parts = raw.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]), (1...12).contains(month) else {
            return raw
        }
        return month <= symbols.count ? symbols[month - 1] : raw
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.accent)
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

}
