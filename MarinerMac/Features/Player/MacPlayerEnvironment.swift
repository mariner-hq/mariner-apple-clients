import MarinerKit
import Observation
import SwiftUI

/// Shared environment action signatures. The aliases keep the `@Entry`
/// declarations free of the closure-comparability warning while preserving
/// the exact main-actor Sendable handler types at call sites.
typealias MacPlayAction = @MainActor @Sendable (MediaItem) -> Void
typealias MacPlayOfflineAction = @MainActor @Sendable (String, String) -> Void

extension EnvironmentValues {
    /// Presents integrated full-bleed playback for an online (or locally
    /// preferred) media item in the signed-in library window.
    @Entry var macPlay: MacPlayAction? = nil

    /// Presents integrated full-bleed playback from the server even when a
    /// validated local copy exists. Used when the displayed progress came from
    /// a newer server viewing event.
    @Entry var macPlayOnline: MacPlayAction? = nil

    /// Presents integrated full-bleed playback for one exact saved download
    /// rendition. The item id and download id must both match the local copy.
    @Entry var macPlayOffline: MacPlayOfflineAction? = nil
}

/// One playback launch request owned by the shell. Online playback starts from
/// the item's server metadata; offline playback resolves the exact saved copy
/// selected by the download id.
enum MacPlayerRequest: Equatable, Sendable {
    case online(MediaItem)
    case onlineServer(MediaItem)
    case offline(itemId: String, downloadID: String)
}

/// Shell-owned route for the integrated player. Closures injected into the
/// library shell call this main-actor route; navigation state stays untouched
/// underneath the full overlay, and the same session survives as a compact
/// mini-player inside the shell while browsing.
@MainActor
@Observable
final class MacPlayerRoute {
    typealias SessionBuilder = @MainActor @Sendable (
        MacPlayerRequest,
        MacPlayerWindowController,
        UUID?
    ) -> MacPlayerSession

    private let makeSession: SessionBuilder
    private(set) var presentation: MacPlayerSession?

    init(makeSession: @escaping SessionBuilder = MacPlayerRoute.defaultSession) {
        self.makeSession = makeSession
    }

    static func defaultSession(
        request: MacPlayerRequest,
        windowController: MacPlayerWindowController,
        sessionID: UUID?
    ) -> MacPlayerSession {
        MacPlayerSession(
            request: request,
            windowController: windowController,
            sessionID: sessionID
        )
    }

    /// True only while the full player overlay covers the shell. The shell
    /// stays interactive and its commands enabled while the mini-player is
    /// showing.
    var isFullPresentation: Bool {
        presentation?.mode == .full
    }

    var isMinimized: Bool {
        presentation?.mode == .minimized
    }

    func play(_ item: MediaItem, sessionID: UUID? = nil) {
        present(.online(item), sessionID: sessionID)
    }

    func playOnline(_ item: MediaItem, sessionID: UUID? = nil) {
        present(.onlineServer(item), sessionID: sessionID)
    }

    func playOffline(itemId: String, downloadID: String, sessionID: UUID? = nil) {
        present(.offline(itemId: itemId, downloadID: downloadID), sessionID: sessionID)
    }

    func minimize() {
        _ = presentation?.minimize()
    }

    func expand() {
        _ = presentation?.expand()
    }

    @discardableResult
    func dismiss() -> Task<Void, Never>? {
        finishPresentation()
    }

    @discardableResult
    func reset() -> Task<Void, Never>? {
        finishPresentation()
    }

    /// Explicit sign-out starts player teardown synchronously before remote
    /// logout. A presentation owned by another session is never touched.
    @discardableResult
    func finishForSessionEnd(_ sessionID: UUID) -> Task<Void, Never>? {
        guard let presentation else { return nil }
        guard presentation.sessionID == nil || presentation.sessionID == sessionID else {
            return nil
        }
        return finishPresentation()
    }

    @discardableResult
    private func finishPresentation() -> Task<Void, Never>? {
        let current = presentation
        presentation = nil
        return current?.finish()
    }

    private func present(_ request: MacPlayerRequest, sessionID: UUID?) {
        // Launching another play replaces the old session cleanly: finish
        // playback, detach PiP and restore window chrome/focus first.
        finishPresentation()
        let controller = MacPlayerWindowController()
        controller.captureFromKeyWindow()
        let session = makeSession(request, controller, sessionID)
        controller.setWindowCloseHandler { [weak self, weak session] in
            guard let self, let session, self.presentation === session else { return }
            self.finishPresentation()
        }
        presentation = session
    }
}
