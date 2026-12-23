import Foundation
import MarinerKit
import Observation

/// Shell-owned playback session. One `PlayerModel` and its AVPlayer, Now
/// Playing metadata, remote commands, audio session and PiP controller stay
/// alive when the full player is minimized, while the compact mini-player keeps
/// the session reachable from the signed-in tab shell. A new play request
/// replaces the old model and tears it down. The same shell owner also tracks
/// live watch-party presentation: entering live retires any solo session
/// through the normal close path, hides the full/mini-player chrome and blocks
/// solo play or expansion until live playback leaves. Leaving live never
/// resumes the retired solo session.
@MainActor
@Observable
final class PlayerSession {
    enum Presentation: Equatable, Sendable {
        case hidden
        case full
        case minimized
    }

    enum Ownership: Equatable, Sendable {
        case none
        case solo
        case partyLive(partyId: String)
    }

    /// Lifecycle-owned claim token. A token lives only as long as its live
    /// presentation and is retired in place when that presentation is replaced
    /// or released, so stale tasks carrying it cannot reclaim the shell
    /// without the session retaining unbounded historical identifiers.
    @MainActor
    final class LivePartyToken {
        let id: UUID
        private(set) var isRetired = false

        init() {
            id = UUID()
        }

        func retire() {
            isRetired = true
        }
    }

    struct LivePartyLease: Equatable, Sendable {
        let partyId: String
        let viewerNamespace: UUID
        let token: UUID
    }

    private struct LivePartyOwner {
        let lease: LivePartyLease
        let token: LivePartyToken
        let stopLocal: @MainActor () -> Void
        let leaveAsync: @MainActor () -> Void
    }

    struct Request: Equatable, Sendable {
        let itemId: String
        let downloadID: String?
        let preferLocalCopy: Bool

        init(
            itemId: String,
            downloadID: String? = nil,
            preferLocalCopy: Bool = true
        ) {
            self.itemId = itemId
            self.downloadID = downloadID
            self.preferLocalCopy = preferLocalCopy
        }
    }

    private struct TeardownKey: Hashable {
        let account: UUID
        let itemId: String
    }

    private(set) var ownership: Ownership = .none
    private var soloPresentation: Presentation = .hidden
    private(set) var request: Request?
    private(set) var model: PlayerModel
    let pip: PictureInPictureController

    @ObservationIgnored private var liveOwner: LivePartyOwner?
    @ObservationIgnored private let currentViewerNamespace: UUID?
    @ObservationIgnored private let downloads: DownloadsStore
    @ObservationIgnored private let makeModel: @MainActor () -> PlayerModel
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var accountNamespace: UUID?
    @ObservationIgnored private var viewerNamespace: UUID?
    @ObservationIgnored private var pendingTeardowns: [TeardownKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingTeardownTokens: [TeardownKey: UUID] = [:]
    @ObservationIgnored private var refreshEpoch = 0

    init(
        downloads: DownloadsStore,
        currentViewer: UUID? = nil,
        makeModel: @escaping @MainActor () -> PlayerModel = { PlayerModel() }
    ) {
        let factory = makeModel
        self.downloads = downloads
        self.currentViewerNamespace = currentViewer
        self.viewerNamespace = currentViewer
        self.makeModel = factory
        self.model = factory()
        self.pip = PictureInPictureController()
    }

    var livePartyLease: LivePartyLease? { liveOwner?.lease }

    /// Solo playback is the only source of the full/mini-player presentation.
    /// A live party owns the shell while it is presented, so any stale solo
    /// presentation can never leak as a mini-player re-expansion target.
    var presentation: Presentation {
        guard ownership == .solo else { return .hidden }
        return soloPresentation
    }

    var isActive: Bool { presentation != .hidden }
    var isMinimized: Bool { presentation == .minimized }
    var isFullPlayerPresented: Bool { presentation == .full }
    var isPartyLiveActive: Bool {
        if case .partyLive = ownership { return true }
        return false
    }
    var livePartyId: String? {
        if case let .partyLive(partyId) = ownership { return partyId }
        return nil
    }

    /// Claims the shell for a live watch-party player and retires any solo
    /// session through the normal close path so final progress, scoped Home
    /// refresh and reader release keep their established behavior. Repeating
    /// the same claim is idempotent. A newer live token synchronously stops the
    /// prior live owner before replacing the lease, suppresses a stale leave
    /// for the same room and keeps the old view's release fenced. Only the
    /// current viewer may claim.
    @discardableResult
    func beginPartyLive(
        partyId: String,
        client: MarinerClient,
        token: LivePartyToken,
        stopLocal: @escaping @MainActor () -> Void,
        leaveAsync: @escaping @MainActor () -> Void
    ) -> Bool {
        guard !Task.isCancelled, !token.isRetired else { return false }
        let viewer = client.cacheNamespace
        guard canClaimPartyLive(viewer: viewer) else { return false }
        viewerNamespace = viewer
        let lease = LivePartyLease(
            partyId: partyId,
            viewerNamespace: viewer,
            token: token.id
        )
        let nextOwner = LivePartyOwner(
            lease: lease,
            token: token,
            stopLocal: stopLocal,
            leaveAsync: leaveAsync
        )
        if let existing = liveOwner {
            if existing.lease == lease {
                ownership = .partyLive(partyId: partyId)
                return true
            }
            // Stop the prior live owner locally before the successor takes
            // over and retire its lifecycle token in place. Leaving the same
            // room is handled by the successor, never by a stale leave from
            // the replaced view.
            existing.stopLocal()
            if existing.lease.token != token.id {
                existing.token.retire()
            }
            liveOwner = nextOwner
            ownership = .partyLive(partyId: partyId)
            soloPresentation = .hidden
            if existing.lease.partyId != partyId {
                existing.leaveAsync()
            }
            return true
        }
        if ownership == .solo || request != nil || loadTask != nil {
            close()
        }
        liveOwner = nextOwner
        ownership = .partyLive(partyId: partyId)
        soloPresentation = .hidden
        return true
    }

    /// Releases only the matching live-party lease. The matching owner is
    /// stopped synchronously before the lease clears, then its network leave is
    /// scheduled asynchronously once. A stale token or viewer cannot stop,
    /// release or leave for the successor.
    @discardableResult
    func endPartyLive(partyId: String, client: MarinerClient, token: LivePartyToken) -> Bool {
        guard let owner = liveOwner,
              owner.lease.partyId == partyId,
              owner.lease.viewerNamespace == client.cacheNamespace,
              owner.lease.token == token.id
        else { return false }
        owner.stopLocal()
        owner.token.retire()
        liveOwner = nil
        if case .partyLive = ownership {
            ownership = .none
            soloPresentation = .hidden
        }
        owner.leaveAsync()
        return true
    }

    private func canClaimPartyLive(viewer: UUID) -> Bool {
        if let currentViewerNamespace, currentViewerNamespace != viewer {
            return false
        }
        if let viewerNamespace, viewerNamespace != viewer {
            return false
        }
        return true
    }

    /// Starts a play request. Any existing session is stopped and cleaned up
    /// first, so only one PlayerModel, audio session and PiP owner can exist.
    /// When the session is bound to a viewer, a stale client namespace is
    /// rejected before any session state or resource is touched.
    func play(
        itemId: String,
        client: MarinerClient,
        downloadID: String? = nil,
        preferLocalCopy: Bool = true
    ) {
        let account = client.cacheNamespace
        guard liveOwner == nil,
              currentViewerNamespace == nil || currentViewerNamespace == account
        else { return }
        viewerNamespace = currentViewerNamespace ?? account
        let replacing = ownership == .solo || request != nil || loadTask != nil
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
        let next = Request(
            itemId: itemId,
            downloadID: downloadID,
            preferLocalCopy: preferLocalCopy
        )
        let nextModel = makeModel()
        request = next
        ownership = .solo
        soloPresentation = .full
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
        guard liveOwner == nil, ownership == .solo, request != nil,
              soloPresentation == .full
        else { return }
        soloPresentation = .minimized
        model.setNextUpSuspended(true)
    }

    /// Shows the full player again on the same live session without reloading
    /// or restarting playback. A live party blocks solo re-expansion.
    func expand() {
        guard liveOwner == nil, ownership == .solo, request != nil,
              soloPresentation == .minimized
        else { return }
        soloPresentation = .full
        model.setNextUpSuspended(false)
    }

    /// Ends playback from the user-facing Close/End actions. UI dismissal is
    /// immediate; the final progress save and HLS release continue in the
    /// background and one account-scoped Home refresh posts after they drain.
    func close() {
        guard liveOwner == nil, ownership == .solo || request != nil || loadTask != nil
        else { return }
        stopCurrentSession(postHomeRefresh: true)
    }

    /// Stops and clears the session when the signed-in shell disappears, signs
    /// out, switches accounts or its authorization expires. The live owner is
    /// stopped synchronously before its lease clears, then its network cleanup
    /// continues asynchronously; the next viewer starts clean. Returns the
    /// completion task for the solo teardown so sign-out can order remote
    /// logout after authenticated reader release and final progress.
    @discardableResult
    func tearDown() -> Task<Void, Never>? {
        refreshEpoch &+= 1
        if let owner = liveOwner {
            owner.stopLocal()
            owner.token.retire()
            liveOwner = nil
            if case .partyLive = ownership {
                ownership = .none
                soloPresentation = .hidden
            }
            owner.leaveAsync()
        } else if case .partyLive = ownership {
            ownership = .none
            soloPresentation = .hidden
        }
        guard ownership == .solo || request != nil || loadTask != nil else { return nil }
        return stopCurrentSession(postHomeRefresh: false)
    }

    @discardableResult
    private func stopCurrentSession(postHomeRefresh: Bool) -> Task<Void, Never>? {
        loadTask?.cancel()
        loadTask = nil
        generation += 1
        pip.stop()
        let previous = model
        let account = accountNamespace
        let requestItemId = request?.itemId
        let itemId = previous.itemId.isEmpty ? requestItemId : previous.itemId
        request = nil
        ownership = .none
        soloPresentation = .hidden
        accountNamespace = nil
        model = makeModel()
        return finish(
            previous,
            account: account,
            itemId: itemId,
            postHomeRefresh: postHomeRefresh
        )
    }

    @discardableResult
    private func finish(
        _ model: PlayerModel,
        account: UUID?,
        itemId: String?,
        postHomeRefresh: Bool
    ) -> Task<Void, Never>? {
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
        guard shouldRefresh, let account else { return completion }
        let scope = account.uuidString
        let epoch = refreshEpoch
        guard let completion else {
            NotificationCenter.default.post(name: .homeFeedDidChange, object: scope)
            return nil
        }
        Task { @MainActor [weak self] in
            await completion.value
            guard let self, self.refreshEpoch == epoch else { return }
            NotificationCenter.default.post(name: .homeFeedDidChange, object: scope)
        }
        return completion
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
        if request.preferLocalCopy {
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
                return
            }
        }
        await progressBarrier?.value
        guard !Task.isCancelled, isCurrent(revision, account: account),
              !downloads.isInvalidated, !model.engine.isTornDown else { return }
        await model.load(itemId: request.itemId, client: client)
    }

    private func isCurrent(_ revision: Int, account: UUID) -> Bool {
        revision == generation && accountNamespace == account
            && ownership == .solo && soloPresentation != .hidden
            && request != nil && liveOwner == nil
    }
}
