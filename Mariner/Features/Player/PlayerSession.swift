import Foundation
import MarinerKit
import Observation

/// Shell-owned solo playback session. One `PlayerModel` and its AVPlayer,
/// Now Playing metadata, remote commands, audio session and PiP controller stay
/// alive when the full player is minimized, while the compact mini-player keeps
/// the session reachable from the signed-in tab shell. A new play request
/// replaces the old model and tears it down; closing or removing the shell
/// ends playback and clears the mini-player.
@MainActor
@Observable
final class PlayerSession {
    enum Presentation: Equatable, Sendable {
        case hidden
        case full
        case minimized
    }

    struct Request: Equatable, Sendable {
        let itemId: String
        let downloadID: String?
    }

    private(set) var presentation: Presentation = .hidden
    private(set) var request: Request?
    private(set) var model: PlayerModel
    let pip: PictureInPictureController

    @ObservationIgnored private let downloads: DownloadsStore
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(downloads: DownloadsStore) {
        self.downloads = downloads
        model = PlayerModel()
        pip = PictureInPictureController()
    }

    var isActive: Bool { presentation != .hidden }
    var isMinimized: Bool { presentation == .minimized }
    var isFullPlayerPresented: Bool { presentation == .full }

    /// Starts a play request. Any existing session is stopped and cleaned up
    /// first, so only one PlayerModel, audio session and PiP owner can exist.
    func play(itemId: String, client: MarinerClient, downloadID: String? = nil) {
        let replacing = isActive || request != nil
        loadTask?.cancel()
        loadTask = nil
        generation += 1
        if replacing {
            pip.stop()
            let previous = model
            _ = previous.tearDown()
        }
        let next = Request(itemId: itemId, downloadID: downloadID)
        let nextModel = PlayerModel()
        request = next
        presentation = .full
        model = nextModel
        let revision = generation
        loadTask = Task { [weak self] in
            guard let self else { return }
            await self.load(next, client: client, model: nextModel, revision: revision)
        }
    }

    /// Hides the full player while keeping the same model, AVPlayer, PiP and
    /// system integration running behind the compact mini-player.
    func minimize() {
        guard presentation == .full, request != nil else { return }
        presentation = .minimized
        model.setNextUpSuspended(true)
    }

    /// Shows the full player again on the same live session without reloading
    /// or restarting playback.
    func expand() {
        guard presentation == .minimized, request != nil else { return }
        presentation = .full
        model.setNextUpSuspended(false)
    }

    /// Ends playback from the user-facing Close/End actions, saves the final
    /// position and posts the Home feed refresh once per ended session.
    func close() {
        guard isActive || request != nil || loadTask != nil else { return }
        stopCurrentSession(postHomeRefresh: true)
    }

    /// Stops and clears the session when the signed-in shell disappears, signs
    /// out, switches accounts or its authorization expires.
    func tearDown() {
        guard isActive || request != nil || loadTask != nil else { return }
        stopCurrentSession(postHomeRefresh: false)
    }

    private func stopCurrentSession(postHomeRefresh: Bool) {
        loadTask?.cancel()
        loadTask = nil
        generation += 1
        pip.stop()
        let previous = model
        request = nil
        presentation = .hidden
        _ = previous.tearDown()
        model = PlayerModel()
        if postHomeRefresh {
            NotificationCenter.default.post(name: .homeFeedDidChange, object: nil)
        }
    }

    private func load(
        _ request: Request,
        client: MarinerClient,
        model: PlayerModel,
        revision: Int
    ) async {
        await downloads.restoreLocalCopies()
        guard !Task.isCancelled, isCurrent(revision), !downloads.isInvalidated else { return }
        if let downloadID = request.downloadID {
            let localURL = downloads.localURL(for: request.itemId, downloadID: downloadID)
            await model.loadOffline(
                itemId: request.itemId,
                downloadID: downloadID,
                localURL: localURL,
                downloads: downloads
            )
        } else if let localURL = downloads.localURL(for: request.itemId, downloadID: nil),
                  let copy = downloads.localPlaybackCopy(for: request.itemId, downloadID: nil),
                  copy.url == localURL {
            let offlineItem = MediaItem(
                id: request.itemId,
                libraryId: "downloads",
                title: copy.title,
                favorited: false
            )
            await model.loadOffline(
                item: offlineItem,
                localURL: localURL,
                copy: copy,
                savedState: copy.resume,
                resumeStore: downloads
            )
        } else {
            await model.load(itemId: request.itemId, client: client)
        }
    }

    private func isCurrent(_ revision: Int) -> Bool {
        revision == generation && request != nil && presentation != .hidden
    }
}
