import MarinerKit
import SwiftUI

/// Watch statistics summary with loading, error, empty and six-month chart
/// presentations matching the Web profile activity card.
struct AccountStatsCard: View {
    @MarinerStrings private var strings
    let stats: UserStats?
    let isLoading: Bool
    let errorMessage: String?
    let onRetry: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.statsTitle)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)

            if let stats {
                if stats.isEmpty {
                    Text(strings.account.statsEmpty)
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    metrics(stats)
                    if !stats.monthly.isEmpty {
                        monthlyChart(stats.monthly)
                    }
                }
                if errorMessage != nil {
                    inlineError
                }
            } else if isLoading || errorMessage == nil {
                loadingRow
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(strings.account.statsLoadError)
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(strings.common.tryAgain, action: onRetry)
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .padding(MarinerSpacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ArtworkFrame())
    }

    private var loadingRow: some View {
        HStack(spacing: MarinerSpacing.sm) {
            ProgressView()
                .tint(MarinerPalette.accent)
            Text(strings.account.statsLoading)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, MarinerSpacing.xs)
    }

    private var inlineError: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.account.statsLoadError)
                .font(.footnote)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.common.tryAgain, action: onRetry)
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    private func metrics(_ stats: UserStats) -> some View {
        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.lg))
            : AnyLayout(HStackLayout(alignment: .top, spacing: MarinerSpacing.md))
        return row {
            statTile(value: "\(stats.totalCompletedItems)", label: strings.account.statsCompleted)
            statTile(value: "\(stats.totalPlays)", label: strings.account.statsPlays)
            statTile(value: stats.watchedHoursText(locale: locale), label: strings.account.statsWatchTime)
        }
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
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.account.statsLastSixMonths)
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(MarinerPalette.textMuted)
            stack {
                ForEach(recent) { entry in
                    let month = monthLabel(entry.month, symbols: symbols)
                    let duration = Duration.seconds(entry.watchedSeconds).formatted(
                        .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)
                            .locale(locale)
                    )
                    if typeSize.isAccessibilitySize {
                        Text("\(month) · \(duration)")
                            .font(MarinerTypography.subheadline)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .fixedSize(horizontal: false, vertical: true)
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
                .fixedSize(horizontal: false, vertical: true)
            Text(label)
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
