import MarinerKit
import SwiftUI

/// Titled settings group used by the Account destination.
struct MacAccountSection<Content: View>: View {
    let title: String
    let content: () -> Content
    @Environment(\.marinerLayout) private var layout

    init(title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing + 4) {
            Text(title)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// Recessed palette card wrapping a single settings row.
struct MacAccountCard<Content: View>: View {
    let content: () -> Content
    @Environment(\.marinerLayout) private var layout

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        content()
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

/// Bordered group of selectable settings rows.
struct MacAccountChoiceGroup<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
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

struct MacAccountDivider: View {
    var body: some View {
        Divider()
            .overlay(MarinerPalette.outlineVariant.opacity(0.35))
    }
}

/// Selectable appearance or language option. Selection is conveyed by the
/// localized selected label and checkmark, never colour alone.
struct MacAccountChoiceRow: View {
    @MarinerStrings private var strings
    let title: String
    let description: String?
    let isSelected: Bool
    let isBusy: Bool
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: MarinerSpacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    if let description = description?.trimmedNonEmpty {
                        Text(description)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: MarinerSpacing.sm)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MarinerPalette.accent)
                        .accessibilityHidden(true)
                } else if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                }
            }
            .padding(.horizontal, layout.density.cardPadding)
            .padding(.vertical, layout.density.rowSpacing)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight), alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(isSelected ? strings.selected(title) : title)
    }
}

/// Inline error with one retry action for catalog or settings loads.
struct MacAccountErrorBlock: View {
    @MarinerStrings private var strings
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(message)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.common.tryAgain, action: retry)
                .buttonStyle(MacAccountSecondaryButtonStyle())
        }
    }
}

/// Labeled text field shell matching the macOS sign-in field treatment.
struct MacAccountField<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content
    @Environment(\.marinerLayout) private var layout

    init(_ label: String, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            Text(label)
                .font(MarinerTypography.captionSemibold)
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            content()
                .font(MarinerTypography.body)
                .foregroundStyle(MarinerPalette.textFoam)
                .tint(MarinerPalette.accent)
                .textFieldStyle(.plain)
                .padding(.horizontal, layout.density.cardPadding)
                .frame(minHeight: max(46, layout.targets.minimumTargetHeight))
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainerLowest)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.7), lineWidth: layout.focus.borderWidth)
                )
        }
    }
}

struct MacAccountSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.marinerLayout) private var layout

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MarinerTypography.subheadlineSemibold)
            .foregroundStyle(isEnabled ? MarinerPalette.textFoam : MarinerPalette.textMuted)
            .padding(.horizontal, MarinerSpacing.lg)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer.opacity(configuration.isPressed ? 0.7 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.8), lineWidth: layout.focus.borderWidth)
            )
            .contentShape(Rectangle())
    }
}
