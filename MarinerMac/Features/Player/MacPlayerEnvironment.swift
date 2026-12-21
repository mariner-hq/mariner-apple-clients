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

    /// Presents integrated full-bleed playback for one exact saved download
    /// rendition. The item id and download id must both match the local copy.
    @Entry var macPlayOffline: MacPlayOfflineAction? = nil
}

/// One playback launch request owned by the shell. Online playback starts from
/// the item's server metadata; offline playback resolves the exact saved copy
/// selected by the download id.
enum MacPlayerRequest: Equatable, Sendable {
    case online(MediaItem)
    case offline(itemId: String, downloadID: String)
}

/// One open player presentation. A fresh id keeps successive opens distinct
/// while a resize or full-screen change keeps the same presentation identity.
struct MacPlayerPresentation: Identifiable {
    let id: UUID
    let request: MacPlayerRequest
    let windowController: MacPlayerWindowController
    let sessionID: UUID?

    init(
        request: MacPlayerRequest,
        windowController: MacPlayerWindowController,
        sessionID: UUID? = nil
    ) {
        id = UUID()
        self.request = request
        self.windowController = windowController
        self.sessionID = sessionID
    }
}

/// Shell-owned route for the integrated player. Closures injected into the
/// library shell call this main-actor route; navigation state stays untouched
/// underneath the player overlay.
@MainActor
@Observable
final class MacPlayerRoute {
    private(set) var presentation: MacPlayerPresentation?

    func play(_ item: MediaItem, sessionID: UUID? = nil) {
        present(.online(item), sessionID: sessionID)
    }

    func playOffline(itemId: String, downloadID: String, sessionID: UUID? = nil) {
        present(.offline(itemId: itemId, downloadID: downloadID), sessionID: sessionID)
    }

    func dismiss() {
        let current = presentation
        presentation = nil
        current?.windowController.finish()
    }

    func reset() {
        let current = presentation
        presentation = nil
        current?.windowController.finish()
    }

    private func present(_ request: MacPlayerRequest, sessionID: UUID?) {
        // Restore any previous window chrome before capturing the next
        // presentation, even if its view never got a chance to disappear.
        presentation?.windowController.finish()
        let controller = MacPlayerWindowController()
        controller.captureFromKeyWindow()
        presentation = MacPlayerPresentation(
            request: request,
            windowController: controller,
            sessionID: sessionID
        )
    }
}
