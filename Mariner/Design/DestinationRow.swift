import MarinerKit
import SwiftUI

struct DestinationRow: View {
    let title: String
    let icon: String
    var badgeCount: Int = 0
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(spacing: MarinerSpacing.md) {
            Image(systemName: icon)
                .foregroundStyle(MarinerPalette.accent)
                .frame(width: 32)
                .accessibilityHidden(true)
            Text(title)
                .font(MarinerTypography.bodyMedium)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if badgeCount > 0 {
                Text("\(badgeCount)")
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.onPrimary)
                    .padding(.horizontal, MarinerSpacing.sm)
                    .frame(minHeight: 24)
                    .background(Capsule().fill(MarinerPalette.accent))
                    .accessibilityHidden(true)
            }
            Image(systemName: "chevron.forward")
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, MarinerSpacing.sm)
        .frame(minHeight: max(54, layout.targets.minimumTargetHeight))
        .overlay(alignment: .bottom) {
            Rectangle().fill(MarinerPalette.outlineVariant.opacity(0.42))
                .frame(height: 0.5)
                .padding(.leading, 44)
        }
        .contentShape(Rectangle())
    }
}
