import MarinerKit
import SwiftUI

enum MacAppStorageKeys {
    static let easyReading = "mariner.easyReading"
}

/// SwiftUI's Dynamic Type environment does not resize system fonts on macOS.
/// This fallback maps the resolved text size onto the iOS body point ramp so
/// Easy Reading and the theme type scale produce a real visual change while
/// staying an upward-only, structurally stable transform.
enum MacDynamicTypeScale {
    private static func bodyPointSize(for size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xSmall: 14
        case .small: 15
        case .medium: 16
        case .large: 17
        case .xLarge: 19
        case .xxLarge: 21
        case .xxxLarge: 23
        case .accessibility1: 28
        case .accessibility2: 33
        case .accessibility3: 40
        case .accessibility4: 47
        case .accessibility5: 53
        @unknown default: 17
        }
    }

    static func scale(from systemSize: DynamicTypeSize, to resolvedSize: DynamicTypeSize) -> CGFloat {
        let from = bodyPointSize(for: systemSize)
        let to = bodyPointSize(for: resolvedSize)
        guard from > 0, to > from else { return 1 }
        return to / from
    }
}

/// Easy Reading and theme type scale only raise the system text size. They
/// never clamp a larger macOS accessibility text size.
enum MacEasyReadingPolicy {
    static let floor: DynamicTypeSize = .xxLarge

    static func resolvedSize(systemSize: DynamicTypeSize, enabled: Bool) -> DynamicTypeSize {
        guard enabled, systemSize < floor else { return systemSize }
        return floor
    }

    static func layoutScale(systemSize: DynamicTypeSize, enabled: Bool) -> CGFloat {
        let resolved = resolvedSize(systemSize: systemSize, enabled: enabled)
        return MacDynamicTypeScale.scale(from: systemSize, to: resolved)
    }
}

enum MacTypeScalePolicy {
    static func resolvedSize(
        systemSize: DynamicTypeSize,
        scale: MarinerTypeScaleMode
    ) -> DynamicTypeSize {
        let scaled = scale.scaledDynamicTypeSize(systemSize)
        return scaled > systemSize ? scaled : systemSize
    }

    static func layoutScale(
        systemSize: DynamicTypeSize,
        scale: MarinerTypeScaleMode
    ) -> CGFloat {
        let resolved = resolvedSize(systemSize: systemSize, scale: scale)
        return MacDynamicTypeScale.scale(from: systemSize, to: resolved)
    }
}

/// Combined upward-only resolution for the two root modifiers. Theme type
/// scale advances first, then Easy Reading raises the floor; neither ever
/// lowers a larger system size.
enum MacAppearancePolicy {
    static func resolvedSize(
        systemSize: DynamicTypeSize,
        easyReadingEnabled: Bool,
        typeScale: MarinerTypeScaleMode
    ) -> DynamicTypeSize {
        let themed = MacTypeScalePolicy.resolvedSize(systemSize: systemSize, scale: typeScale)
        return MacEasyReadingPolicy.resolvedSize(systemSize: themed, enabled: easyReadingEnabled)
    }

    static func layoutScale(
        systemSize: DynamicTypeSize,
        easyReadingEnabled: Bool,
        typeScale: MarinerTypeScaleMode
    ) -> CGFloat {
        let resolved = resolvedSize(
            systemSize: systemSize,
            easyReadingEnabled: easyReadingEnabled,
            typeScale: typeScale
        )
        return MacDynamicTypeScale.scale(from: systemSize, to: resolved)
    }
}

/// Layout that renders its content at a larger visual scale while proposing
/// the inverse size, so wrapped text reflows and intrinsic sizing still grows
/// on macOS. Scale is clamped to one or greater: this transform only enlarges.
struct MacScaledLayout: Layout {
    let scale: CGFloat

    private var factor: CGFloat {
        max(1, scale)
    }

    private func divided(_ value: CGFloat?) -> CGFloat? {
        guard let value, value.isFinite else { return nil }
        return max(0, value) / factor
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let inner = subview.sizeThatFits(
            ProposedViewSize(
                width: divided(proposal.width),
                height: divided(proposal.height)
            )
        )
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? inner.width * factor
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? inner.height * factor
        return CGSize(width: width, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(
                width: max(0, bounds.width) / factor,
                height: max(0, bounds.height) / factor
            )
        )
    }
}

/// Applies the macOS visual scale without changing the content's structural
/// identity: the layout and scale effect are always present, with scale one
/// when no enlargement is requested.
struct MacScaledContentModifier: ViewModifier {
    let scale: CGFloat

    func body(content: Content) -> some View {
        MacScaledLayout(scale: scale) {
            content.scaleEffect(max(1, scale), anchor: .topLeading)
        }
    }
}

extension EnvironmentValues {
    /// Set by the outer Easy Reading modifier so the inner theme type scale
    /// modifier does not apply a second, compounding layout scale.
    @Entry var macAppearanceScaleApplied = false
}

/// Easy Reading floor at the app root. Both paths stay structurally identical:
/// the resolved Dynamic Type size and the macOS fallback scale are applied
/// unconditionally so crossing the floor never replaces the view subtree.
struct MacEasyReadingModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.dynamicTypeSize) private var currentSize
    @Environment(\.marinerLayout) private var layout

    func body(content: Content) -> some View {
        let resolved = MacAppearancePolicy.resolvedSize(
            systemSize: currentSize,
            easyReadingEnabled: enabled,
            typeScale: layout.typeScale
        )
        let scale = MacAppearancePolicy.layoutScale(
            systemSize: currentSize,
            easyReadingEnabled: enabled,
            typeScale: layout.typeScale
        )
        return content
            .environment(\.macAppearanceScaleApplied, true)
            .dynamicTypeSize(resolved)
            .modifier(MacScaledContentModifier(scale: scale))
    }
}

/// Maps the active theme's `typeScale` role onto the system text size as an
/// upward-only step, mirroring the iOS shell. Every path applies the resolved
/// size and visual scale unconditionally to keep view identity stable.
struct MacTypeScaleModifier: ViewModifier {
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var currentSize
    @Environment(\.macAppearanceScaleApplied) private var scaleApplied

    func body(content: Content) -> some View {
        let resolved = MacTypeScalePolicy.resolvedSize(
            systemSize: currentSize,
            scale: layout.typeScale
        )
        let scale = scaleApplied
            ? 1
            : MacTypeScalePolicy.layoutScale(systemSize: currentSize, scale: layout.typeScale)
        return content
            .dynamicTypeSize(scaleApplied ? currentSize : resolved)
            .modifier(MacScaledContentModifier(scale: scale))
    }
}
