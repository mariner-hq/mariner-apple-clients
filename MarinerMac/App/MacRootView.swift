import MarinerKit
import SwiftUI

/// Routes the single library window between sign-in and the signed-in shell.
/// Mirrors the iOS root lifecycle: validates a restored session once per
/// launch, loads server theme and locale for each login, and keys the shell to
/// the login identity so a new account always starts fresh.
struct MacRootView: View {
    @MarinerStrings private var strings
    @Environment(SessionStore.self) private var session
    @Environment(ThemeStore.self) private var theme
    @Environment(LanguageStore.self) private var language

    private var profileKind: String {
        if case let .signedIn(active) = session.state {
            return active.user.profile.kind
        }
        return "standard"
    }

    private var activeSessionID: UUID? {
        session.currentSession?.id
    }

    var body: some View {
        Group {
            switch session.state {
            case .signedOut:
                MacLoginView()
                    .overlay(alignment: .bottom) {
                        if session.offlineRemovalFailed {
                            MacOfflineRemovalRetry {
                                session.retryOfflineRemoval()
                            }
                            .padding(MarinerSpacing.md)
                        }
                    }
            case let .signedIn(active):
                MacLibraryShell(session: active)
                    .id(active.id)
            }
        }
        .environment(
            \.marinerShowsRatingText,
            theme.shouldShowRatingText(profileKind: profileKind, snapshot: theme.current)
        )
        .background(MarinerPalette.background)
        .task {
            await session.validateRestoredSession()
        }
        .task(id: activeSessionID) {
            guard let active = session.currentSession else { return }
            await theme.load(client: active.client)
        }
        .task(id: activeSessionID) {
            guard let active = session.currentSession else { return }
            await language.load(client: active.client)
        }
    }
}

/// Retry affordance shown on sign-in when a local sign-out could not remove
/// all offline copies. Mirrors the iOS root's safe local-first cleanup notice.
private struct MacOfflineRemovalRetry: View {
    @MarinerStrings private var strings
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout

    private var label: String {
        "\(strings.more.downloads): \(strings.downloads.retry) (\(strings.downloads.delete))"
    }

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: "exclamationmark.triangle")
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.warning)
                .padding(.horizontal, MarinerSpacing.md)
                .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainerHigh)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .stroke(MarinerPalette.warning.opacity(0.45), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
