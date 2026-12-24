import MarinerKit
import SwiftUI

/// Sea-glass primary action in Mariner's dark palette.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    private var buttonBackground: Color {
        guard isEnabled else { return MarinerPalette.surfaceContainerHigh }
        return MarinerPalette.accent
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MarinerTypography.bodySemibold)
            .foregroundStyle(isEnabled ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
            .frame(maxWidth: .infinity, minHeight: max(50, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(buttonBackground)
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

/// Outline secondary action on dark surfaces.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.marinerLayout) private var layout

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MarinerTypography.subheadlineSemibold)
            .foregroundStyle(MarinerPalette.textFoam)
            .padding(.horizontal, layout.density.rowSpacing + 6)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer.opacity(configuration.isPressed ? 0.7 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        MarinerPalette.outlineVariant.opacity(0.8),
                        lineWidth: layout.focus.borderWidth
                    )
            )
    }
}

/// Labelled field with the dark recessed surface and sea-glass focus ring.
struct MarinerField<Content: View>: View {
    let label: String
    var symbol: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.marinerLayout) private var layout
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            Text(label)
                .font(.caption.weight(.semibold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(MarinerPalette.textMuted)
            HStack(spacing: MarinerSpacing.md) {
                if let symbol {
                    Image(systemName: symbol)
                        .frame(width: 22)
                        .foregroundStyle(isFocused ? MarinerPalette.accent : MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                }
                content().focused($isFocused)
            }
                .font(MarinerTypography.body)
                .foregroundStyle(MarinerPalette.textFoam)
                .tint(MarinerPalette.accent)
                .padding(.horizontal, layout.density.cardPadding)
                .frame(minHeight: max(50, layout.targets.minimumTargetHeight))
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .stroke(
                            isFocused
                                ? MarinerPalette.accent.opacity(layout.focus.ringOpacity)
                                : MarinerPalette.outlineVariant.opacity(0.7),
                            lineWidth: isFocused ? layout.focus.ringWidth : layout.focus.borderWidth
                        )
                )
        }
    }
}

/// Port Light artwork placeholder on a maritime gradient.
struct MissingArtworkView: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [MarinerPalette.maritimeInner, MarinerPalette.surfaceContainerLowest],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 40)
                .opacity(0.45)
        }
    }
}

/// Illustrated empty/error state with one action.
struct MarinerMessageView: View {
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(spacing: layout.density.rowSpacing + 4) {
            PortLightHorizon(markSize: 64)
                .padding(.horizontal, -32)
                .padding(.vertical, -24)
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(SecondaryButtonStyle())
                    .padding(.top, MarinerSpacing.xs)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

/// Screen-level scroll surface for screens that switch between populated
/// content and standalone loading, empty, error or ended states.
///
/// Short standalone states optically center in the available viewport using
/// the iOS 18 alignment scroll anchor. States taller than the viewport and all
/// populated content start at the top. Screens keep one scroll view, so this
/// never nests scrolling or re-creates navigation.
struct MarinerStateScrollView<Content: View>: View {
    let isStandaloneState: Bool
    @ViewBuilder let content: () -> Content

    init(isStandaloneState: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.isStandaloneState = isStandaloneState
        self.content = content
    }

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .marinerStandaloneStateAlignment(isStandaloneState)
    }
}

/// Inline retryable error shared by paginated lists and actions.
struct MarinerInlineErrorView: View {
    @MarinerStrings private var strings
    let message: String
    var retryTitle: String?
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
            Button(retryTitle ?? strings.common.tryAgain, action: retry)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(MarinerSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.error.opacity(0.1))
        )
    }
}

/// Selectable settings row shared by theme and language pickers.
struct SettingsChoiceRow: View {
    @MarinerStrings private var strings
    let title: String
    let description: String?
    let isSelected: Bool
    let isBusy: Bool
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.textFoam)
                    if let description = description?.trimmedNonEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MarinerPalette.accent)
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

/// Thin sea-glass progress indicator used on cards and the spotlight.
struct ProgressLine: View {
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

/// Circular initials fallback for people without a headshot.
struct InitialsAvatarView: View {
    let initials: String

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                Circle().fill(MarinerPalette.surfaceContainerHigh)
                Text(initials)
                    .font(MarinerTypography.heading)
                    .minimumScaleFactor(0.45)
                    .lineLimit(1)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .frame(width: side, height: side)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

/// Stable loading state for detail and browse screens.
struct LoadingStateView: View {
    let label: String

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(MarinerPalette.accent)
            Text(label)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
        .accessibilityElement(children: .combine)
    }
}

/// Pill-shaped tag used for genres and metadata.
struct TagChipView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(MarinerPalette.onSurfaceVariant)
            .padding(.horizontal, MarinerSpacing.ten)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(MarinerPalette.surfaceContainerHigh)
            )
            .overlay(
                Capsule().stroke(MarinerPalette.outlineVariant.opacity(0.45), lineWidth: 1)
            )
    }
}

/// Wrapping layout for chips; rows break to the next line as width requires.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    /// Places rows from the trailing edge so right-to-left layouts mirror
    /// naturally without changing the declaration order of chips.
    var mirrorForRightToLeft = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxRowWidth = max(maxRowWidth, x - spacing)
        }
        return CGSize(width: min(maxRowWidth, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var leading: CGFloat = 0
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if leading > 0 && leading + size.width > bounds.width {
                leading = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            let x = mirrorForRightToLeft
                ? bounds.maxX - leading - size.width
                : bounds.minX + leading
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            leading += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Visibility is measured against the enclosing scroll view, including in
/// eager stacks. Recheck a short page without resetting row identity or focus.
struct MarinerPageFooter: View {
    @MarinerStrings private var strings
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    let state: PageFooter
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
        MarinerInlineErrorView(message: message, retryTitle: strings.common.loadMore, retry: action)
            .onAppear {
                if voiceOver {
                    AccessibilityNotification.Announcement("\(message) \(strings.common.loadMore)").post()
                }
            }
    }
}

extension View {
    /// Full-screen Mariner canvas behind a screen's scroll content.
    func marinerScreenBackground() -> some View {
        background(MarinerPalette.background.ignoresSafeArea())
    }

    /// Standard chrome for pushed detail screens: dark nav bar with back.
    func marinerDetailChrome(title: String = "") -> some View {
        modifier(MarinerDetailChromeModifier(title: title))
    }

    /// Applies the active theme's content width role: wide stays full width,
    /// boxed centers the screen content in a readable column.
    func marinerContentWidth() -> some View {
        modifier(MarinerContentWidthModifier())
    }

    /// Centers short standalone states in the available viewport through the
    /// iOS 18 scroll alignment role while keeping tall states and populated
    /// content top aligned. Apply to the screen's existing `ScrollView`.
    func marinerStandaloneStateAlignment(_ isStandaloneState: Bool) -> some View {
        defaultScrollAnchor(isStandaloneState ? .center : .top, for: .alignment)
    }
}

private struct MarinerDetailChromeModifier: ViewModifier {
    let title: String
    @Environment(\.marinerLayout) private var layout

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(
                layout.chrome.usesSolidChrome
                    ? AnyShapeStyle(MarinerPalette.surfaceContainerHigh)
                    : AnyShapeStyle(.ultraThinMaterial),
                for: .navigationBar
            )
            .toolbarBackground(title.isEmpty && !layout.chrome.usesSolidChrome ? .automatic : .visible,
                               for: .navigationBar)
    }
}

private struct MarinerContentWidthModifier: ViewModifier {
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

/// Maps the theme's `typeScale` role onto the viewer's Dynamic Type setting
/// as an upward-only step; Easy Reading and system accessibility sizes are
/// never reduced.
struct MarinerTypeScaleModifier: ViewModifier {
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var currentSize

    @ViewBuilder
    func body(content: Content) -> some View {
        let scaled = layout.typeScale.scaledDynamicTypeSize(currentSize)
        if scaled != currentSize {
            content.dynamicTypeSize(scaled)
        } else {
            content
        }
    }
}
