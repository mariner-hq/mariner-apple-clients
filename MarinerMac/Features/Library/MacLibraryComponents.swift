import MarinerKit
import SwiftUI

/// Outline action on Mariner surfaces, honoring Reduce Motion and the active
/// theme's target height role.
struct MacLibrarySecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MarinerTypography.subheadlineSemibold)
            .foregroundStyle(isEnabled ? MarinerPalette.textFoam : MarinerPalette.textMuted)
            .padding(.horizontal, layout.density.rowSpacing + 6)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainerHigh.opacity(configuration.isPressed ? 0.75 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        MarinerPalette.outlineVariant.opacity(0.8),
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .scaleEffect(
                configuration.isPressed && isEnabled && !reduceMotion && layout.motion.allowsMotion
                    ? 0.985
                    : 1
            )
            .animation(
                layout.motion.animation(.easeOut(duration: 0.12), reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

/// Port Light illustrated empty or error state with an optional next step.
struct MacLibraryMessageView: View {
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(spacing: layout.density.rowSpacing + 4) {
            ZStack {
                RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                    .fill(MarinerPalette.maritimeGradient)
                Image("PortLight")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 56, maxHeight: 56)
                    .padding(MarinerSpacing.lg)
            }
            .frame(width: 112, height: 112)
            .accessibilityHidden(true)
            Text(title)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(MacLibrarySecondaryButtonStyle())
                    .padding(.top, MarinerSpacing.xs)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

/// Stable loading state with an accessible label.
struct MacLibraryLoadingView: View {
    let label: String

    var body: some View {
        VStack(spacing: MarinerSpacing.md) {
            ProgressView()
                .tint(MarinerPalette.accent)
                .accessibilityHidden(true)
            Text(label)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }
}

/// Inline retryable error shared by paginated lists and sheet results.
struct MacLibraryInlineErrorView: View {
    @MarinerStrings private var strings
    let message: String
    var retryTitle: String?
    var retryFocus: FocusState<Bool>.Binding?
    let retry: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(message)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
            let button = Button(retryTitle ?? strings.common.tryAgain, action: retry)
                .buttonStyle(MacLibrarySecondaryButtonStyle())
            if let retryFocus {
                button
                    .focusable(interactions: [.activate, .edit])
                    .focused(retryFocus)
                    .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                        retry()
                        return .handled
                    }
            } else {
                button
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.error.opacity(0.1))
        )
    }
}

/// Pill-shaped tag for badges and metadata.
struct MacLibraryTagChip: View {
    let text: String
    var emphasized = false

    var body: some View {
        Text(text)
            .font(MarinerTypography.footnoteSemibold)
            .foregroundStyle(emphasized ? MarinerPalette.warning : MarinerPalette.onSurfaceVariant)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, MarinerSpacing.sm)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(
                    emphasized
                        ? MarinerPalette.warning.opacity(0.14)
                        : MarinerPalette.surfaceContainerHigh
                )
            )
            .overlay(
                Capsule().stroke(
                    emphasized
                        ? MarinerPalette.warning.opacity(0.45)
                        : MarinerPalette.outlineVariant.opacity(0.8),
                    lineWidth: 1
                )
            )
    }
}

/// Thin progress indicator over poster artwork.
struct MacLibraryProgressLine: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(MarinerPalette.outlineVariant)
                Rectangle()
                    .fill(MarinerPalette.accent)
                    .frame(width: max(0, min(1, value)) * proxy.size.width)
            }
        }
        .frame(height: 3)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

/// Visibility is measured against the enclosing scroll view, including in
/// eager stacks. Recheck a short page without resetting row identity or focus.
struct MacLibraryPageFooter: View {
    @MarinerStrings private var strings
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    let state: PageFooter
    var retryFocus: FocusState<Bool>.Binding?
    let action: () -> Void

    var body: some View {
        switch state {
        case .hidden:
            EmptyView()
        case let .automatic(boundary, isLoading):
            ZStack {
                if !isLoading && (voiceOver || switchControl) {
                    Color.clear.accessibilityRepresentation {
                        Button(strings.common.loadMore, action: action)
                    }
                } else {
                    Color.clear.accessibilityHidden(true)
                }
                if isLoading {
                    HStack {
                        ProgressView().accessibilityHidden(true)
                        Text(strings.common.loadingMore)
                            .font(MarinerTypography.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(MarinerPalette.textFoam)
                    .tint(MarinerPalette.textFoam)
                }
            }
            .frame(minHeight: 44)
            .onScrollVisibilityChange(threshold: 0.1) { visible in
                if visible && !isLoading { action() }
            }
            .id(boundary)
        case let .failed(message):
            fallback(message)
        case .stalled:
            fallback(strings.common.paginationStalled)
        }
    }

    private func fallback(_ message: String) -> some View {
        MacLibraryInlineErrorView(
            message: message,
            retryTitle: strings.common.loadMore,
            retryFocus: retryFocus,
            retry: action
        )
        .onAppear {
            if voiceOver {
                AccessibilityNotification.Announcement("\(message) \(strings.common.loadMore)").post()
            }
        }
    }
}

/// Compact sort menu used in browse and favorites toolbars.
struct MacLibrarySortMenu: View {
    @MarinerStrings private var strings
    let current: BrowseSort
    let onSelect: (BrowseSort) -> Void

    var body: some View {
        Menu {
            ForEach(MacLibrarySortPresets.options, id: \.self) { option in
                Button {
                    onSelect(option)
                } label: {
                    if option == current {
                        Label(MacLibrarySortPresets.title(for: option, in: strings), systemImage: "checkmark")
                    } else {
                        Text(MacLibrarySortPresets.title(for: option, in: strings))
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(strings.browse.sortTitles)
        .accessibilityValue(MacLibrarySortPresets.title(for: current, in: strings))
    }
}

/// Applies the active theme's content width role: wide fills the window,
/// boxed centers a readable column. Shared by every scrolling macOS surface.
extension View {
    func macLibraryContentWidth() -> some View {
        modifier(MacLibraryContentWidthModifier())
    }
}

private struct MacLibraryContentWidthModifier: ViewModifier {
    @Environment(\.marinerLayout) private var layout

    @ViewBuilder
    func body(content: Content) -> some View {
        if let maxWidth = layout.content.maxWidth {
            content
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
        } else {
            content
        }
    }
}
