import SwiftUI

struct MacLibraryToolbarButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .help(title)
    }
}

/// Semantic placement groups for the signed-in macOS library toolbar.
enum MacToolbarGroup: Equatable, Sendable {
    /// Navigation controls that belong beside the sidebar: the detail back
    /// control and the sidebar collapse toggle.
    case navigation
    /// Primary surface actions such as search, refresh, filter, sort and view.
    case primaryAction
}

/// Physical `NSToolbar` slots used by SwiftUI's macOS toolbar bridge.
/// AppKit keeps these slots in physical leading and trailing positions when
/// only SwiftUI's layout direction flips, so the shell must choose the slot
/// explicitly for each semantic group.
enum MacToolbarSlot: Equatable, Sendable {
    case leading
    case trailing
}

/// Small pure policy shared by the macOS library shell and its hosted toolbar
/// regressions. In left-to-right layouts navigation stays on the leading edge
/// beside the left sidebar and primary actions sit on the trailing edge. In
/// right-to-left layouts the sidebar moves to the trailing edge, the toolbar
/// mirrors: navigation moves trailing and primary actions move leading, with
/// declaration order reversed so every group reads in the same mirrored order.
enum MacToolbarLayoutPolicy {
    static func slot(
        for group: MacToolbarGroup,
        layoutDirection: LayoutDirection
    ) -> MacToolbarSlot {
        switch (group, layoutDirection) {
        case (.navigation, .leftToRight), (.primaryAction, .rightToLeft):
            .leading
        case (.navigation, .rightToLeft), (.primaryAction, .leftToRight):
            .trailing
        @unknown default:
            group == .navigation ? .leading : .trailing
        }
    }

    static func placement(
        for group: MacToolbarGroup,
        layoutDirection: LayoutDirection
    ) -> ToolbarItemPlacement {
        slot(for: group, layoutDirection: layoutDirection) == .leading
            ? .navigation
            : .primaryAction
    }

    static func reversesOrder(layoutDirection: LayoutDirection) -> Bool {
        layoutDirection == .rightToLeft
    }

    static func ordered<Value>(
        _ values: [Value],
        layoutDirection: LayoutDirection
    ) -> [Value] {
        reversesOrder(layoutDirection: layoutDirection) ? values.reversed() : values
    }
}

extension View {
    /// Attaches a primary-action toolbar group on the edge opposite the
    /// sidebar. Callers reverse their declared item order in right-to-left
    /// layouts with `MacToolbarLayoutPolicy` so the group mirrors exactly.
    func macPrimaryToolbar<Items: View>(
        @ViewBuilder content: @escaping () -> Items
    ) -> some View {
        modifier(MacPrimaryToolbarModifier(items: content))
    }
}

private struct MacPrimaryToolbarModifier<Items: View>: ViewModifier {
    @Environment(\.layoutDirection) private var layoutDirection
    let items: () -> Items

    func body(content base: Content) -> some View {
        base.toolbar {
            ToolbarItemGroup(placement: MacToolbarLayoutPolicy.placement(
                for: .primaryAction,
                layoutDirection: layoutDirection
            )) {
                items()
            }
        }
    }
}
