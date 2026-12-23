import Foundation
import MarinerKit
import Observation

/// Owns one solo playback session for the library window. The single
/// `MacPlayerModel` (and its AVPlayer), Picture in Picture controller and
/// `MacPlayerWindowController` live here for the whole session, so minimizing
/// swaps only the presentation (full overlay versus compact bottom bar) and
/// never recreates or restarts playback.
@MainActor
@Observable
final class MacPlayerSession: Identifiable {
    enum Mode: Equatable, Sendable {
        case full
        case minimized
    }

    let id: UUID
    let request: MacPlayerRequest
    let windowController: MacPlayerWindowController
    let sessionID: UUID?
    let model: MacPlayerModel
    let pictureInPicture: MacPictureInPictureController
    private(set) var mode: Mode = .full

    @ObservationIgnored private var started = false
    @ObservationIgnored private var finished = false
    @ObservationIgnored var pendingTeardownProvider: (
        @MainActor @Sendable (UUID, String) -> Task<Void, Never>?
    )?

    convenience init(
        request: MacPlayerRequest,
        windowController: MacPlayerWindowController,
        sessionID: UUID? = nil
    ) {
        self.init(
            request: request,
            windowController: windowController,
            sessionID: sessionID,
            model: MacPlayerModel(),
            pictureInPicture: MacPictureInPictureController()
        )
    }

    init(
        request: MacPlayerRequest,
        windowController: MacPlayerWindowController,
        sessionID: UUID? = nil,
        model: MacPlayerModel,
        pictureInPicture: MacPictureInPictureController
    ) {
        id = UUID()
        self.request = request
        self.windowController = windowController
        self.sessionID = sessionID
        self.model = model
        self.pictureInPicture = pictureInPicture
    }

    /// Starts playback once for this session. Root hosts keep the task alive
    /// across full/minimized transitions, so minimizing during load keeps the
    /// request running and restoring the overlay does not reload the item.
    func start(
        session: SessionStore.Session,
        downloads: DownloadsStore?,
        sessionStore: SessionStore
    ) async {
        guard !started, !finished else { return }
        started = true
        // A model preloaded by a host or harness already owns its item.
        guard model.item == nil, model.phase == .idle, model.resumePromptPosition == nil else {
            return
        }
        if let downloads, !downloads.isInvalidated {
            await downloads.restoreLocalCopies()
        }
        guard isCurrentSession(session, sessionStore: sessionStore) else { return }
        switch request {
        case let .online(item):
            if let downloads, !downloads.isInvalidated {
                await downloads.validatePlaybackIfNeeded(for: item.id)
                guard isCurrentSession(session, sessionStore: sessionStore),
                      !downloads.isInvalidated else { return }
            }
            if let downloads, !downloads.isInvalidated,
               let copy = downloads.playableLocalCopy(for: item.id) {
                let offlineItem = MediaItem(
                    id: item.id,
                    libraryId: "downloads",
                    title: copy.title,
                    favorited: false
                )
                await model.loadOffline(
                    item: offlineItem,
                    localURL: copy.url,
                    copy: copy,
                    savedState: copy.resume,
                    resumeStore: downloads
                )
            } else {
                await awaitPendingTeardown(itemId: item.id, client: session.client)
                guard isCurrentSession(session, sessionStore: sessionStore) else { return }
                await model.load(itemId: item.id, client: session.client)
            }
        case let .onlineServer(item):
            await awaitPendingTeardown(itemId: item.id, client: session.client)
            guard isCurrentSession(session, sessionStore: sessionStore) else { return }
            await model.load(itemId: item.id, client: session.client)
        case let .offline(itemId, downloadID):
            if let downloads, !downloads.isInvalidated {
                await downloads.validatePlaybackIfNeeded(
                    for: itemId,
                    downloadID: downloadID
                )
                guard isCurrentSession(session, sessionStore: sessionStore),
                      !downloads.isInvalidated else { return }
            }
            _ = await model.loadOffline(
                itemId: itemId,
                downloadID: downloadID,
                downloads: downloads
            )
        }
    }

    private func awaitPendingTeardown(itemId: String, client: MarinerClient) async {
        guard let barrier = pendingTeardownProvider?(client.cacheNamespace, itemId) else {
            return
        }
        await barrier.value
    }

    private func isCurrentSession(
        _ session: SessionStore.Session,
        sessionStore: SessionStore
    ) -> Bool {
        !Task.isCancelled && !finished && sessionStore.isCurrent(session.client)
            && !model.engine.isTornDown
    }

    /// The active item after Next Up, falling back to the launch request while
    /// metadata is still resolving. Pending teardown barriers key on this so
    /// reopening the actual episode waits for its final progress and HLS release.
    var teardownItemId: String? {
        if !model.itemId.isEmpty { return model.itemId }
        switch request {
        case let .online(item), let .onlineServer(item):
            return item.id.trimmedNonEmpty
        case let .offline(itemId, _):
            return itemId.trimmedNonEmpty
        }
    }

    @discardableResult
    func minimize() -> Bool {
        guard !finished, mode == .full else { return false }
        model.setNextUpSuspended(true)
        windowController.suspendFullPresentation()
        // Mini-player has no Picture in Picture control. Detach the full
        // surface's controller cleanly; the next full presentation attaches a
        // fresh controller to its new player layer.
        pictureInPicture.detach()
        mode = .minimized
        return true
    }

    @discardableResult
    func expand() -> Bool {
        guard !finished, mode == .minimized else { return false }
        model.setNextUpSuspended(false)
        windowController.resumeFullPresentation()
        mode = .full
        return true
    }

    /// Ends the session exactly once: stops and saves playback through the
    /// model (which posts the home-feed refresh for online sessions), detaches
    /// Picture in Picture and restores/ends the window controller.
    @discardableResult
    func finish() -> Task<Void, Never>? {
        guard !finished else { return nil }
        finished = true
        pictureInPicture.detach()
        windowController.finish()
        return model.finishSession()
    }

    func phaseDidChange() {
        if model.phase != .ready {
            pictureInPicture.stop()
        }
        model.phaseDidChange(model.phase)
    }

    func handleAuthExpired(sessionStore: SessionStore, session: SessionStore.Session) {
        guard model.authExpired, sessionStore.isCurrent(session.client) else { return }
        sessionStore.handleUnauthorized(for: session.client)
    }

    /// Title fallback while an online request is still resolving its metadata.
    var fallbackItem: MediaItem? {
        switch request {
        case let .online(item), let .onlineServer(item):
            return item
        case .offline:
            return nil
        }
    }

    var displayTitle: String? {
        model.item?.displayTitle ?? fallbackItem?.displayTitle
    }

    func contextLabel(locale: Locale) -> String? {
        if let item = model.item {
            return item.contextLabel(locale: locale)
        }
        return fallbackItem?.contextLabel(locale: locale)
    }
}
