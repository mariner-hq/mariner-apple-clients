import AppKit
import MarinerKit
import SwiftUI

/// Routes the single library window between sign-in and the signed-in shell.
/// Mirrors the iOS root lifecycle: validates a restored session once per
/// launch, loads server theme and locale for each login, and keys the shell to
/// the login identity so a new account always starts fresh. It also hosts the
/// one persistent solo playback session, switching between the full overlay
/// and the compact bottom mini-player inside the library shell.
struct MacRootView: View {
    @MarinerStrings private var strings
    @Environment(SessionStore.self) private var session
    @Environment(ThemeStore.self) private var theme
    @Environment(LanguageStore.self) private var language
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout
    @State private var playerRoute: MacPlayerRoute

    @MainActor
    init(playerRoute: MacPlayerRoute = MacPlayerRoute()) {
        _playerRoute = State(initialValue: playerRoute)
    }

    private var profileKind: String {
        if case let .signedIn(active) = session.state {
            return active.user.profile.kind
        }
        return "standard"
    }

    private var activeSessionID: UUID? {
        session.currentSession?.id
    }

    private var activePresentation: MacPlayerSession? {
        guard let presentation = playerRoute.presentation,
              case let .signedIn(active) = session.state,
              presentation.sessionID == nil || presentation.sessionID == active.id
        else { return nil }
        return presentation
    }

    private var presentedModel: MacPlayerModel? {
        activePresentation?.model
    }

    private var isFullPlayerPresented: Bool {
        activePresentation?.mode == .full
    }

    var body: some View {
        libraryWindow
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
            .task(id: playerRoute.presentation?.id) {
                await startPresentationIfNeeded()
            }
            .onAppear {
                let route = playerRoute
                session.onSessionTeardown = { [weak route] outgoing in
                    route?.finishForSessionEnd(outgoing.id)
                }
            }
            .onChange(of: activeSessionID) { _, _ in
                playerRoute.reset()
            }
            .onChange(of: presentedModel?.authExpired) { _, expired in
                if expired == true {
                    handleAuthExpiredChange()
                }
            }
            .onChange(of: presentedModel?.phase) { _, _ in
                activePresentation?.phaseDidChange()
            }
            .onChange(of: presentedModel?.finishShouldDismiss) { _, shouldDismiss in
                if shouldDismiss == true {
                    playerRoute.dismiss()
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            ) { _ in
                playerRoute.dismiss()
            }
    }

    private var libraryWindow: some View {
        ZStack {
            VStack(spacing: 0) {
                shellSlot
                miniPlayerSlot
            }
            fullPlayerSlot
        }
        .animation(
            MacMiniPlayerLayout.animation(
                reduceMotion: reduceMotion,
                allowsMotion: layout.motion.allowsMotion
            ),
            value: activePresentation?.mode
        )
        .environment(
            \.marinerShowsRatingText,
            theme.shouldShowRatingText(profileKind: profileKind, snapshot: theme.current)
        )
        .background(MarinerPalette.background)
    }

    private var shellSlot: some View {
        content
            .disabled(isFullPlayerPresented)
            .allowsHitTesting(!isFullPlayerPresented)
            .opacity(isFullPlayerPresented ? 0 : 1)
            .accessibilityHidden(isFullPlayerPresented)
    }

    @ViewBuilder
    private var miniPlayerSlot: some View {
        if let presentation = activePresentation,
           presentation.mode == .minimized {
            MacMiniPlayerView(
                playback: presentation,
                onExpand: { playerRoute.expand() },
                onClose: { playerRoute.dismiss() }
            )
            .transition(
                layout.motion.allowsMotion && !reduceMotion
                    ? .move(edge: .bottom).combined(with: .opacity)
                    : .identity
            )
        }
    }

    @ViewBuilder
    private var fullPlayerSlot: some View {
        if let presentation = activePresentation,
           presentation.mode == .full,
           case let .signedIn(active) = session.state {
            MacPlayerView(
                session: active,
                playback: presentation,
                onClose: { playerRoute.dismiss() },
                onMinimize: { playerRoute.minimize() }
            )
            .id(presentation.id)
            .zIndex(1)
        }
    }

    private func startPresentationIfNeeded() async {
        guard let presentation = playerRoute.presentation,
              case let .signedIn(active) = session.state,
              presentation.sessionID == nil || presentation.sessionID == active.id
        else { return }
        await presentation.start(
            session: active,
            downloads: session.downloads,
            sessionStore: session
        )
    }

    private func handleAuthExpiredChange() {
        guard let active = session.currentSession else { return }
        activePresentation?.handleAuthExpired(sessionStore: session, session: active)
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
            // A play launched from the shell while the mini-player is visible
            // replaces the old session cleanly in the route.
            guard session.currentSession?.id == sessionID else { return }
            route.play(item, sessionID: sessionID)
        }
        let playOffline: @MainActor @Sendable (String, String) -> Void = { itemId, downloadID in
            guard session.currentSession?.id == sessionID else { return }
            route.playOffline(itemId: itemId, downloadID: downloadID, sessionID: sessionID)
        }
        return MacLibraryShell(
            session: active,
            onWillPresentLive: { route.dismiss() }
        )
            .id(active.id)
            .environment(\.macPlay, play)
            .environment(\.macPlayOffline, playOffline)
            .environment(\.macPlayerPresented, route.isFullPresentation)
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
