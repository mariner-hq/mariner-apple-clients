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

    private struct TeardownKey: Hashable {
        let account: UUID
        let itemId: String
    }

    private(set) var presentation: Presentation = .hidden
    private(set) var request: Request?
    private(set) var model: PlayerModel
    let pip: PictureInPictureController

    @ObservationIgnored private let downloads: DownloadsStore
    @ObservationIgnored private let makeModel: @MainActor () -> PlayerModel
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var accountNamespace: UUID?
    @ObservationIgnored private var pendingTeardowns: [TeardownKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingTeardownTokens: [TeardownKey: UUID] = [:]
    @ObservationIgnored private var refreshEpoch = 0

    init(
        downloads: DownloadsStore,
        makeModel: @escaping @MainActor () -> PlayerModel = { PlayerModel() }
    ) {
        let factory = makeModel
        self.downloads = downloads
        self.makeModel = factory
        self.model = factory()
        self.pip = PictureInPictureController()
    }

    var isActive: Bool { presentation != .hidden }
    var isMinimized: Bool { presentation == .minimized }
    var isFullPlayerPresented: Bool { presentation == .full }

    /// Starts a play request. Any existing session is stopped and cleaned up
    /// first, so only one PlayerModel, audio session and PiP owner can exist.
    func play(itemId: String, client: MarinerClient, downloadID: String? = nil) {
        let replacing = isActive || request != nil || loadTask != nil
        loadTask?.cancel()
        loadTask = nil
        generation += 1
        let previousModel = model
        let previousAccount = accountNamespace
        let previousRequestItemId = request?.itemId
        let previousActiveItemId = previousModel.itemId.isEmpty
            ? previousRequestItemId
            : previousModel.itemId
        if replacing {
            pip.stop()
        }
        let next = Request(itemId: itemId, downloadID: downloadID)
        let nextModel = makeModel()
        let account = client.cacheNamespace
        request = next
        presentation = .full
        model = nextModel
        accountNamespace = account
        if replacing {
            finish(
                previousModel,
                account: previousAccount,
                itemId: previousActiveItemId,
                postHomeRefresh: true
            )
        }
        let barrier = pendingTeardowns[
            TeardownKey(account: client.cacheNamespace, itemId: itemId)
        ]
        let revision = generation
        loadTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.load(
                next,
                client: client,
                account: account,
                model: nextModel,
                revision: revision,
                progressBarrier: barrier
            )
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

    /// Ends playback from the user-facing Close/End actions. UI dismissal is
    /// immediate; the final progress save and HLS release continue in the
    /// background and one account-scoped Home refresh posts after they drain.
    func close() {
        guard isActive || request != nil || loadTask != nil else { return }
        stopCurrentSession(postHomeRefresh: true)
    }

    /// Stops and clears the session when the signed-in shell disappears, signs
    /// out, switches accounts or its authorization expires.
    func tearDown() {
        refreshEpoch &+= 1
        guard isActive || request != nil || loadTask != nil else { return }
        stopCurrentSession(postHomeRefresh: false)
    }

    private func stopCurrentSession(postHomeRefresh: Bool) {
        loadTask?.cancel()
        loadTask = nil
        generation += 1
        pip.stop()
        let previous = model
        let account = accountNamespace
        let requestItemId = request?.itemId
        let itemId = previous.itemId.isEmpty ? requestItemId : previous.itemId
        request = nil
        presentation = .hidden
        accountNamespace = nil
        model = makeModel()
        finish(
            previous,
            account: account,
            itemId: itemId,
            postHomeRefresh: postHomeRefresh
        )
    }

    private func finish(
        _ model: PlayerModel,
        account: UUID?,
        itemId: String?,
        postHomeRefresh: Bool
    ) {
        let shouldRefresh = postHomeRefresh && model.usedOnlineService
        let key = account.flatMap { account in
            itemId.map { TeardownKey(account: account, itemId: $0) }
        }
        let previousBarrier = key.flatMap { pendingTeardowns[$0] }
        let modelTeardown = model.tearDown()
        let completion = chain(previousBarrier, modelTeardown)
        if let key {
            if let completion {
                let token = UUID()
                pendingTeardowns[key] = completion
                pendingTeardownTokens[key] = token
                Task { @MainActor [weak self] in
                    await completion.value
                    guard let self, self.pendingTeardownTokens[key] == token else {
                        return
                    }
                    self.pendingTeardowns[key] = nil
                    self.pendingTeardownTokens[key] = nil
                }
            } else {
                pendingTeardowns[key] = nil
                pendingTeardownTokens[key] = nil
            }
        }
        guard shouldRefresh, let account else { return }
        let scope = account.uuidString
        let epoch = refreshEpoch
        guard let completion else {
            NotificationCenter.default.post(name: .homeFeedDidChange, object: scope)
            return
        }
        Task { @MainActor [weak self] in
            await completion.value
            guard let self, self.refreshEpoch == epoch else { return }
            NotificationCenter.default.post(name: .homeFeedDidChange, object: scope)
        }
    }

    private func chain(
        _ first: Task<Void, Never>?,
        _ second: Task<Void, Never>?
    ) -> Task<Void, Never>? {
        switch (first, second) {
        case let (first?, second?):
            return Task { @MainActor in
                await first.value
                await second.value
            }
        case let (first?, nil):
            return first
        case let (nil, second?):
            return second
        case (nil, nil):
            return nil
        }
    }

    private func load(
        _ request: Request,
        client: MarinerClient,
        account: UUID,
        model: PlayerModel,
        revision: Int,
        progressBarrier: Task<Void, Never>?
    ) async {
        await downloads.restoreLocalCopies()
        guard !Task.isCancelled, isCurrent(revision, account: account),
              !downloads.isInvalidated else { return }
        if let downloadID = request.downloadID {
            // Explicit offline requests stay offline and validate the exact
            // saved rendition through the shared store probe before loading.
            await downloads.validatePlaybackIfNeeded(
                for: request.itemId,
                downloadID: downloadID
            )
            guard !Task.isCancelled, isCurrent(revision, account: account),
                  !downloads.isInvalidated, !model.engine.isTornDown else { return }
            let localURL = downloads.localURL(for: request.itemId, downloadID: downloadID)
            await model.loadOffline(
                itemId: request.itemId,
                downloadID: downloadID,
                localURL: localURL,
                downloads: downloads
            )
            return
        }
        await downloads.validatePlaybackIfNeeded(for: request.itemId)
        guard !Task.isCancelled, isCurrent(revision, account: account),
              !downloads.isInvalidated, !model.engine.isTornDown else { return }
        if let copy = downloads.playableLocalCopy(for: request.itemId) {
            let offlineItem = MediaItem(
                id: request.itemId,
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
            await progressBarrier?.value
            guard !Task.isCancelled, isCurrent(revision, account: account),
                  !downloads.isInvalidated, !model.engine.isTornDown else { return }
            await model.load(itemId: request.itemId, client: client)
        }
    }

    private func isCurrent(_ revision: Int, account: UUID) -> Bool {
        revision == generation && accountNamespace == account
            && request != nil && presentation != .hidden
    }
}
