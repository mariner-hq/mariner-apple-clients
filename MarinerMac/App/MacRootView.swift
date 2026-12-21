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
    @State private var playerRoute = MacPlayerRoute()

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
        ZStack {
            content
                .disabled(playerRoute.presentation != nil)
                .allowsHitTesting(playerRoute.presentation == nil)
                .opacity(playerRoute.presentation == nil ? 1 : 0)
                .accessibilityHidden(playerRoute.presentation != nil)
            if let presentation = playerRoute.presentation,
               case let .signedIn(active) = session.state,
               presentation.sessionID == nil || presentation.sessionID == active.id {
                MacPlayerView(
                    session: active,
                    request: presentation.request,
                    downloads: session.downloads,
                    windowController: presentation.windowController,
                    onClose: { playerRoute.dismiss() }
                )
                .id(presentation.id)
                .zIndex(1)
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
        .onChange(of: activeSessionID) { _, _ in
            playerRoute.reset()
        }
    }

    @ViewBuilder
    private var content: some View {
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
            signedInShell(active)
        }
    }

    private func signedInShell(_ active: SessionStore.Session) -> some View {
        let route = playerRoute
        let sessionID = active.id
        let play: @MainActor @Sendable (MediaItem) -> Void = { item in
            guard session.currentSession?.id == sessionID, route.presentation == nil else { return }
            route.play(item, sessionID: sessionID)
        }
        let playOffline: @MainActor @Sendable (String, String) -> Void = { itemId, downloadID in
            guard session.currentSession?.id == sessionID, route.presentation == nil else { return }
            route.playOffline(itemId: itemId, downloadID: downloadID, sessionID: sessionID)
        }
        return MacLibraryShell(session: active)
            .id(active.id)
            .environment(\.macPlay, play)
            .environment(\.macPlayOffline, playOffline)
            .environment(\.macPlayerPresented, playerRoute.presentation != nil)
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
