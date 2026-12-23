import Foundation
import Observation

/// Presentation chosen for the compact Home watch-together spotlight, mirroring
/// the WebUI `selectHomeRoom` and `canStartRoom` rules.
public enum HomeTogetherSpotlight: Sendable, Equatable {
    case hidden
    case room(PartySummary)
    case invite(itemId: String, title: String, posterUrl: String?)
}

public enum PartyDiscoverySelection {
    /// First live room, otherwise the first lobby room. Unknown states and
    /// malformed rows never become a Home room.
    public static func activeRoom(in parties: [PartySummary]) -> PartySummary? {
        let usable = parties.filter(\.supportsTogetherActions)
        return usable.first(where: \.isLive) ?? usable.first(where: \.isLobby)
    }

    /// Exact item match for the item detail Join action. Never matches a
    /// prefix or an unknown state.
    public static func party(forItem itemId: String, in parties: [PartySummary]) -> PartySummary? {
        guard !itemId.isEmpty else { return nil }
        return parties.first { $0.itemId == itemId && $0.supportsTogetherActions }
    }
}

public extension PartySummary {
    var isLobby: Bool { state == "lobby" }

    /// Only the two server states have defined room actions.
    var supportsTogetherActions: Bool {
        !id.isEmpty && (isLive || isLobby)
    }
}

public enum HomeTogether {
    /// Mirrors the WebUI HomePage: the spotlight needs a spotlight layout and
    /// full navigation. A room wins over an invitation, and an invitation is
    /// only shown after the party list succeeds, without a room, for a
    /// playable video movie or episode. TV shows, music and missing items
    /// never offer a start.
    public static func spotlight(
        selection: HomeSpotlight,
        parties: [PartySummary]?,
        partiesAvailable: Bool,
        showsSpotlight: Bool,
        fullNavigation: Bool
    ) -> HomeTogetherSpotlight {
        guard showsSpotlight, fullNavigation, partiesAvailable else { return .hidden }
        if let room = PartyDiscoverySelection.activeRoom(in: parties ?? []) {
            return .room(room)
        }
        guard let item = startItem(from: selection) else { return .hidden }
        return .invite(
            itemId: item.id,
            title: item.displayTitle,
            posterUrl: item.posterUrl?.trimmedNonEmpty
        )
    }

    /// The playable video item behind the primary spotlight that can start a
    /// watch-together room. Shows, music and missing sources return nil.
    public static func startItem(from selection: HomeSpotlight) -> MediaItem? {
        let item: MediaItem
        switch selection {
        case let .resume(resumed), let .next(resumed):
            item = resumed
        case let .featured(entry):
            guard case let .movie(movie) = entry else { return nil }
            item = movie
        default:
            return nil
        }
        guard item.missingSince == nil, item.albumId == nil else { return nil }
        return item
    }
}

/// Surface gating shared by Home and item detail so polling and refreshes
/// never run off-screen, in simplified navigation, on ineligible items, behind
/// a presented party sheet, or after auth expiry.
public enum PartyDiscoveryPolicy {
    public static func homeEligible(
        fullNavigation: Bool,
        showsSpotlight: Bool,
        authExpired: Bool,
        layoutReady: Bool = true
    ) -> Bool {
        layoutReady && fullNavigation && showsSpotlight && !authExpired
    }

    public static func homePolling(
        isVisible: Bool,
        selectedTab: Int,
        sceneActive: Bool,
        fullNavigation: Bool,
        showsSpotlight: Bool,
        authExpired: Bool,
        sheetPresented: Bool,
        layoutReady: Bool = true
    ) -> Bool {
        isVisible && selectedTab == 0 && sceneActive && !sheetPresented
            && homeEligible(
                fullNavigation: fullNavigation,
                showsSpotlight: showsSpotlight,
                authExpired: authExpired,
                layoutReady: layoutReady
            )
    }

    public static func itemDetailEligible(
        fullNavigation: Bool,
        authExpired: Bool,
        canTogether: Bool,
        layoutReady: Bool = true
    ) -> Bool {
        layoutReady && fullNavigation && !authExpired && canTogether
    }

    /// Full-navigation viewers own account-bound discovery for the shell
    /// indicator, Home and item detail. Restricted kid/simple profiles and
    /// auth-expired sessions never issue discovery requests. Discovery waits
    /// for theme boot to settle so the resolved navigation/layout gates apply.
    public static func shellEligible(
        fullNavigation: Bool,
        authExpired: Bool,
        layoutReady: Bool = true
    ) -> Bool {
        layoutReady && fullNavigation && !authExpired
    }

    /// Home's monitor owns the immediate refresh when Home is the selected
    /// full-navigation surface with a spotlight. The shell owns the foreground
    /// refresh for other eligible cases (other tabs and spotlight-less full
    /// navigation), so a foreground activation has a single refresh owner.
    public static func shellOwnsForegroundRefresh(
        fullNavigation: Bool,
        showsSpotlight: Bool,
        selectedTab: Int
    ) -> Bool {
        fullNavigation && !(showsSpotlight && selectedTab == 0)
    }
}

@MainActor
private final class ActiveRefresh {
    let id: UUID
    let task: Task<Void, Never>
    var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(id: UUID, task: Task<Void, Never>) {
        self.id = id
        self.task = task
    }
}

/// One account-bound discovery store shared by Home and item detail. It joins
/// concurrent refreshes, cancels shared work only when the last waiter leaves,
/// fences late writes and monitors after an account rebind, and never lets an
/// older client rebind the store or clear a newer auth expiry.
@MainActor
@Observable
public final class PartyDiscoveryStore {
    public static let idlePollInterval: Duration = .seconds(30)
    public static let activePollInterval: Duration = .seconds(5)

    public private(set) var summaries: [PartySummary] = []
    public private(set) var hasLoaded = false
    public private(set) var isRefreshing = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false

    /// True only after a successful refresh for the bound account. Home uses
    /// this for both the room and the invitation, matching WebUI `isSuccess`.
    public var isAvailable: Bool {
        hasLoaded && errorMessage == nil && !authExpired
    }

    public var activeRoom: PartySummary? {
        guard isAvailable else { return nil }
        return PartyDiscoverySelection.activeRoom(in: summaries)
    }

    /// Active rooms shown by the shared shell indicator. Unknown or ended
    /// states stay hidden, and a failed or unloaded refresh hides everything.
    public var activeRooms: [PartySummary] {
        guard isAvailable else { return [] }
        return summaries.filter(\.supportsTogetherActions)
    }

    public var activeLiveCount: Int {
        activeRooms.filter(\.isLive).count
    }

    public func party(forItem itemId: String) -> PartySummary? {
        guard isAvailable else { return nil }
        return PartyDiscoverySelection.party(forItem: itemId, in: summaries)
    }

    @ObservationIgnored private var boundNamespace: UUID?
    @ObservationIgnored private var retiredNamespaces: Set<UUID> = []
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var authRevision: UInt64 = 0
    @ObservationIgnored private var activeRefresh: ActiveRefresh?
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void

    public convenience init(client: MarinerClient) {
        self.init(sleep: { try await Task.sleep(for: $0) })
        bind(to: client)
    }

    init(sleep: @escaping @MainActor (Duration) async throws -> Void) {
        self.sleep = sleep
    }

    /// Binds the store to the signed-in account. Rebinding retires the current
    /// account so a stale client can never switch the store back, and late
    /// responses from the retired client are ignored.
    public func bind(to client: MarinerClient) {
        let namespace = client.cacheNamespace
        if boundNamespace == namespace { return }
        if retiredNamespaces.contains(namespace) { return }
        if let previous = boundNamespace {
            retiredNamespaces.insert(previous)
        }
        invalidateRefresh()
        authRevision &+= 1
        boundNamespace = namespace
        summaries = []
        hasLoaded = false
        errorMessage = nil
        authExpired = false
    }

    /// Fetches the visible party list for the bound account, coalescing
    /// concurrent callers into one shared request. Cancelling one caller
    /// detaches it without cancelling the shared request while other callers
    /// remain; cancelling the final caller cancels the request.
    public func refresh(client: MarinerClient) async {
        guard !Task.isCancelled, isBound(to: client) else { return }
        if let active = activeRefresh {
            await awaitRefresh(active)
            return
        }
        let namespace = client.cacheNamespace
        let requestGeneration = generation
        let requestAuthRevision = authRevision
        let id = UUID()
        isRefreshing = true
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performRefresh(
                client: client,
                namespace: namespace,
                generation: requestGeneration,
                authRevision: requestAuthRevision
            )
            self.finishRefresh(id: id)
        }
        let active = ActiveRefresh(id: id, task: task)
        activeRefresh = active
        await awaitRefresh(active)
    }

    /// Refreshes only a bound, already-loaded, live-auth discovery snapshot.
    /// Realtime hints never start polling or bind a new account.
    public func refreshIfLoaded(client: MarinerClient) async {
        guard hasLoaded, !authExpired, !Task.isCancelled, isBound(to: client) else { return }
        await refresh(client: client)
    }

    /// One shell-owned foreground refresh: refreshes an already-loaded
    /// snapshot (including error retries) or performs the initial load when
    /// discovery has not loaded for this account. Auth expiry and account
    /// fencing remain inside the shared refresh path.
    public func refreshForShellForeground(client: MarinerClient) async {
        guard !authExpired, !Task.isCancelled else { return }
        await refreshIfLoaded(client: client)
        if !hasLoaded, !authExpired, !Task.isCancelled {
            await refresh(client: client)
        }
    }

    /// Updates the snapshot from a real server response (for example the
    /// deduped room returned by create). Stale refreshes are cancelled and
    /// ignored, duplicate rows for the same item are replaced by the truthful
    /// room state, and seat counts count connected seats like the server. A
    /// newer auth expiry is never cleared.
    public func apply(_ detail: PartyDetail, client: MarinerClient) {
        guard isBound(to: client) else { return }
        invalidateRefresh()
        let summary = PartySummary(
            id: detail.id,
            itemId: detail.itemId,
            itemTitle: detail.itemTitle,
            posterUrl: detail.posterUrl,
            state: detail.state,
            seatCount: detail.seats.filter(\.connected).count,
            createdByName: detail.createdBy.displayName,
            createdByAvatarKey: detail.createdBy.avatarKey
        )
        summaries.removeAll { $0.id == summary.id || $0.itemId == summary.itemId }
        summaries.insert(summary, at: 0)
        hasLoaded = true
        if !authExpired {
            errorMessage = nil
        }
    }

    /// Polls while an owning view runs this task. It stops on cancellation,
    /// rebinding away from the client, or auth expiry.
    public func monitor(client: MarinerClient) async {
        guard isBound(to: client) else { return }
        while !Task.isCancelled {
            guard isBound(to: client) else { return }
            await refresh(client: client)
            guard !Task.isCancelled, isBound(to: client), !authExpired else { return }
            let interval = summaries.isEmpty ? Self.idlePollInterval : Self.activePollInterval
            do {
                try await sleep(interval)
            } catch {
                break
            }
        }
    }

    private func isBound(to client: MarinerClient) -> Bool {
        let namespace = client.cacheNamespace
        if boundNamespace == nil && retiredNamespaces.isEmpty {
            bind(to: client)
        }
        return boundNamespace == namespace
    }

    private func invalidateRefresh() {
        generation &+= 1
        guard let active = activeRefresh else { return }
        activeRefresh = nil
        isRefreshing = false
        active.task.cancel()
        resume(active)
    }

    private func resume(_ active: ActiveRefresh) {
        let waiting = active.waiters
        active.waiters.removeAll()
        for continuation in waiting.values {
            continuation.resume()
        }
    }

    private func finishRefresh(id: UUID) {
        guard let active = activeRefresh, active.id == id else { return }
        activeRefresh = nil
        isRefreshing = false
        resume(active)
    }

    private func awaitRefresh(_ active: ActiveRefresh) async {
        let waiterID = UUID()
        let refreshID = active.id
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard activeRefresh === active else {
                    continuation.resume()
                    return
                }
                active.waiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(waiterID, refreshID: refreshID)
            }
        }
    }

    private func cancelWaiter(_ waiterID: UUID, refreshID: UUID) {
        guard let active = activeRefresh, active.id == refreshID else { return }
        if let continuation = active.waiters.removeValue(forKey: waiterID) {
            continuation.resume()
        }
        guard active.waiters.isEmpty else { return }
        activeRefresh = nil
        isRefreshing = false
        generation &+= 1
        active.task.cancel()
    }

    private func performRefresh(
        client: MarinerClient,
        namespace: UUID,
        generation: UInt64,
        authRevision: UInt64
    ) async {
        let outcome = await StoreOperation.cancellable { try await client.parties() }
        guard boundNamespace == namespace, self.generation == generation else { return }
        guard let outcome else { return }
        switch outcome {
        case let .success(parties):
            summaries = parties
            hasLoaded = true
            errorMessage = nil
            if self.authRevision == authRevision {
                authExpired = false
            }
        case .unauthorized:
            self.authRevision &+= 1
            authExpired = true
            errorMessage = MarinerError.unauthorized.localizedDescription
        case let .failure(message):
            errorMessage = message
        }
    }
}
