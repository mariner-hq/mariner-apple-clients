import MarinerKit
import SwiftUI

/// Hosts the compact mini-player in the bottom safe area above the tab bar.
/// Each tab root shares the shell-owned session, so switching tabs keeps the
/// same model and minimized state continuous.
struct MiniPlayerHost<Content: View>: View {
    let player: PlayerSession
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .miniPlayerInset(
                presentation: player.presentation,
                model: player.model,
                onExpand: { player.expand() },
                onClose: { player.close() }
            )
    }
}

extension View {
    /// Adds the compact mini-player inset above the tab bar for the active
    /// tab root while a session is minimized. Kept as a view modifier so the
    /// hosted rendering tests exercise the same safe-area placement.
    func miniPlayerInset(
        presentation: PlayerSession.Presentation,
        model: PlayerModel,
        onExpand: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) -> some View {
        modifier(
            MiniPlayerInsetModifier(
                presentation: presentation,
                model: model,
                onExpand: onExpand,
                onClose: onClose
            )
        )
    }
}

private struct MiniPlayerInsetModifier: ViewModifier {
    let presentation: PlayerSession.Presentation
    let model: PlayerModel
    let onExpand: () -> Void
    let onClose: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var miniTransition: AnyTransition {
        guard layout.motion.allowsMotion, !reduceMotion else { return .identity }
        return .move(edge: .bottom).combined(with: .opacity)
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if presentation == .minimized {
                    MiniPlayerView(
                        model: model,
                        onExpand: onExpand,
                        onClose: onClose
                    )
                    .padding(.horizontal, max(8, layout.density.screenMargin - 8))
                    .padding(.top, MarinerSpacing.xs)
                    .padding(.bottom, verticalSizeClass == .compact ? MarinerSpacing.xs : 6)
                    .transition(miniTransition)
                }
            }
            .animation(
                layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion),
                value: presentation
            )
    }
}
