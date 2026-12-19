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
        case .empty:
            return nil
        }
        guard item.missingSince == nil, item.albumId == nil else { return nil }
        return item
    }
}

/// Account-scoped discovery of visible watch parties for Home and item detail.
/// The store shares one in-flight refresh, ignores late responses from another
/// account or snapshot, and only polls while an owning view runs `monitor`.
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

    public func party(forItem itemId: String) -> PartySummary? {
        guard isAvailable else { return nil }
        return PartyDiscoverySelection.party(forItem: itemId, in: summaries)
    }

    /// Counts refresh callers, including those that join an in-flight request.
    @ObservationIgnored private(set) var refreshCallCount = 0
    @ObservationIgnored private var clientNamespace: UUID?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var activeRefresh: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void

    public convenience init() {
        self.init(sleep: { try await Task.sleep(for: $0) })
    }

    init(sleep: @escaping @MainActor (Duration) async throws -> Void) {
        self.sleep = sleep
    }

    /// Fetches the visible party list, coalescing concurrent callers into one
    /// request. A newer account or an applied snapshot supersedes an older
    /// request so its result can never publish.
    public func refresh(client: MarinerClient) async {
        bind(client)
        refreshCallCount += 1
        if let active = activeRefresh {
            await active.task.value
            return
        }
        let namespace = client.cacheNamespace
        let requestGeneration = generation
        let id = UUID()
        isRefreshing = true
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performRefresh(
                client: client,
                namespace: namespace,
                generation: requestGeneration
            )
        }
        activeRefresh = (id, task)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if activeRefresh?.id == id {
            activeRefresh = nil
            isRefreshing = false
        }
    }

    /// Updates the snapshot from a real server response (for example the
    /// deduped room returned by create). Stale refreshes are cancelled and
    /// ignored, duplicate rows for the same item are replaced by the truthful
    /// room state, and seat counts count connected seats like the server.
    public func apply(_ detail: PartyDetail, client: MarinerClient) {
        bind(client)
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
        errorMessage = nil
        authExpired = false
    }

    /// Polls until the owning view cancels the task. Home runs this only while
    /// visible, active, in full navigation and with a spotlight layout.
    public func monitor(client: MarinerClient) async {
        while !Task.isCancelled {
            await refresh(client: client)
            guard !Task.isCancelled else { break }
            let interval = summaries.isEmpty ? Self.idlePollInterval : Self.activePollInterval
            do {
                try await sleep(interval)
            } catch {
                break
            }
        }
    }

    private func bind(_ client: MarinerClient) {
        guard clientNamespace != client.cacheNamespace else { return }
        invalidateRefresh()
        generation &+= 1
        clientNamespace = client.cacheNamespace
        summaries = []
        hasLoaded = false
        errorMessage = nil
        authExpired = false
    }

    private func invalidateRefresh() {
        activeRefresh?.task.cancel()
        activeRefresh = nil
        isRefreshing = false
        generation &+= 1
    }

    private func performRefresh(client: MarinerClient, namespace: UUID, generation: UInt64) async {
        let outcome = await StoreOperation.cancellable { try await client.parties() }
        guard clientNamespace == namespace, self.generation == generation else { return }
        guard let outcome else { return }
        switch outcome {
        case let .success(parties):
            summaries = parties
            hasLoaded = true
            errorMessage = nil
            authExpired = false
        case .unauthorized:
            authExpired = true
            errorMessage = MarinerError.unauthorized.localizedDescription
        case let .failure(message):
            errorMessage = message
        }
    }
}
