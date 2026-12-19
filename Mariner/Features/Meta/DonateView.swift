import MarinerKit
import SwiftUI

struct DonateView: View {
    @MarinerStrings private var strings
    private static let sponsorsURL = URL(string: "https://github.com/sponsors/mariner-hq")
    private static let sponsorsLabel = "github.com/sponsors/mariner-hq"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MarinerSpacing.md) {
                Text(strings.meta.supportBody)
                    .font(.body)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, MarinerSpacing.xs)
                supportCard(
                    title: strings.meta.supportGitHub,
                    note: strings.meta.supportCodeMonthly,
                    symbol: "curlybraces",
                    url: Self.sponsorsURL,
                    linkText: Self.sponsorsLabel
                )
                supportCard(
                    title: strings.meta.supportOpenCollective,
                    note: strings.meta.supportOpenCollectiveMonthly,
                    symbol: "globe",
                    url: nil,
                    linkText: nil
                )
                supportCard(
                    title: strings.meta.supportKofi,
                    note: strings.meta.supportKofiOneOff,
                    symbol: "cup.and.saucer.fill",
                    url: nil,
                    linkText: nil
                )
            }
            .padding(MarinerSpacing.xl)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.meta.supportTitle)
    }

    @ViewBuilder
    private func supportCard(
        title: String,
        note: String,
        symbol: String,
        url: URL?,
        linkText: String?
    ) -> some View {
        if let url, let linkText {
            Link(destination: url) {
                cardBody(
                    title: title,
                    note: note,
                    symbol: symbol,
                    linkText: linkText,
                    showsLink: true
                )
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(note), \(linkText)")
            .accessibilityAddTraits(.isLink)
        } else {
            cardBody(
                title: title,
                note: note,
                symbol: symbol,
                linkText: nil,
                showsLink: false
            )
            .accessibilityElement(children: .combine)
        }
    }

    private func cardBody(
        title: String,
        note: String,
        symbol: String,
        linkText: String?,
        showsLink: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: MarinerSpacing.md) {
            Image(systemName: symbol)
                .font(MarinerTypography.iconTitle2)
                .foregroundStyle(MarinerPalette.accent)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(MarinerTypography.bodySemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                Text(note)
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if let linkText {
                    Text(linkText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MarinerPalette.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if showsLink {
                Image(systemName: "arrow.up.forward.square")
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
            }
        }
        .padding(MarinerSpacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 60)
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
