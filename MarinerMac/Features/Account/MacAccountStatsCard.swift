import MarinerKit
import SwiftUI

/// Watch statistics card for the macOS Account destination with loading,
/// error, retry, empty and six-month chart states matching iOS and the Web.
struct MacAccountStatsCard: View {
    @MarinerStrings private var strings
    let stats: UserStats?
    let isLoading: Bool
    let errorMessage: String?
    let onRetry: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    var body: some View {
        MacAccountSection(title: strings.account.statsTitle) {
            MacAccountCard {
                content
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let stats {
            VStack(alignment: .leading, spacing: MarinerSpacing.md) {
                if stats.isEmpty {
                    Text(strings.account.statsEmpty)
                        .font(MarinerTypography.subheadline)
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
            }
        } else if isLoading || errorMessage == nil {
            loadingRow
        } else {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                Text(strings.account.statsLoadError)
                    .font(MarinerTypography.subheadline)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
                Button(strings.common.tryAgain, action: onRetry)
                    .buttonStyle(MacAccountSecondaryButtonStyle())
                    .accessibilityLabel(strings.common.tryAgain)
            }
        }
    }

    private var loadingRow: some View {
        HStack(spacing: MarinerSpacing.sm) {
            ProgressView()
                .controlSize(.small)
                .tint(MarinerPalette.accent)
                .accessibilityHidden(true)
            Text(strings.account.statsLoading)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, MarinerSpacing.xs)
        .accessibilityElement(children: .combine)
    }

    private var inlineError: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.account.statsLoadError)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.common.tryAgain, action: onRetry)
                .buttonStyle(MacAccountSecondaryButtonStyle())
                .accessibilityLabel(strings.common.tryAgain)
        }
    }

    private func metrics(_ stats: UserStats) -> some View {
        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.lg))
            : AnyLayout(HStackLayout(alignment: .top, spacing: MarinerSpacing.md))
        return row {
            statTile(value: "\(stats.totalCompletedItems)", label: strings.account.statsCompleted)
            statTile(value: "\(stats.totalPlays)", label: strings.account.statsPlays)
            statTile(
                value: stats.watchedHoursText(locale: locale),
                label: strings.account.statsWatchTime
            )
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
                .font(MarinerTypography.captionSemibold)
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            stack {
                ForEach(recent) { entry in
                    let month = monthLabel(entry.month, symbols: symbols)
                    let duration = Duration.seconds(entry.watchedSeconds).formatted(
                        .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)
                            .locale(locale)
                    )
                    if typeSize.isAccessibilitySize {
                        Text("\(month), \(duration)")
                            .font(MarinerTypography.subheadline)
                            .foregroundStyle(MarinerPalette.textFoam)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        VStack(spacing: MarinerSpacing.xs) {
                            RoundedRectangle(cornerRadius: MarinerRadius.xs, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            MarinerPalette.accent,
                                            MarinerPalette.accent.opacity(0.35),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(
                                    height: max(
                                        0,
                                        CGFloat(entry.watchedSeconds) / CGFloat(maxSeconds) * 64
                                    )
                                )
                            Text(month)
                                .font(MarinerTypography.caption)
                                .foregroundStyle(MarinerPalette.textMuted)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(month): \(duration)")
                    }
                }
            }
            .padding(.top, MarinerSpacing.xs)
        }
    }

    private func monthLabel(_ raw: String, symbols: [String]) -> String {
        let parts = raw.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]), (1...12).contains(month) else {
            return raw
        }
        return month <= symbols.count ? symbols[month - 1] : raw
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
            Text(value)
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.accent)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            Text(label)
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
