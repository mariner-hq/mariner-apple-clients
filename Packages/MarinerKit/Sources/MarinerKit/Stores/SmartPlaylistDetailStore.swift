import Foundation
import Observation

/// Paginated smart playlist results plus the playlist metadata needed by the
/// detail screen's edit/delete actions. Failed refreshes and page loads keep
/// the current results and metadata visible.
@MainActor
@Observable
public final class SmartPlaylistDetailStore {
    public let playlistId: String
    public private(set) var playlist: SmartPlaylist?
    public private(set) var items: [LibraryEntry] = []
    public private(set) var total = 0
    public private(set) var hasLoaded = false

    private var loadState = StoreLoadState()
    private var pagination = StorePagination()
    private var listingGeneration: UInt64 = 0
    @ObservationIgnored private var itemMembership = StoreMembership()
    @ObservationIgnored private var loadWaiters = StoreLoadWaiters()
    @ObservationIgnored var onLoadWaiterRegistered: (() -> Void)?
    var waitingLoadCount: Int { loadWaiters.count }
    public var isLoading: Bool { loadState.isLoading }
    public var pageFooter: PageFooter { pagination.footer(state: loadState, hasMore: hasMore) }
    public var isLoadingMore: Bool { loadState.isLoadingMore }
    public var errorMessage: String? { loadState.errorMessage ?? loadState.loadMoreError }
    public var loadError: String? { loadState.errorMessage }
    public var loadMoreError: String? { loadState.loadMoreError }
    public var authExpired: Bool { loadState.authExpired }

    public init(playlistId: String) {
        self.playlistId = playlistId
    }

    public var hasMore: Bool { pagination.hasMore }

    /// Loads the playlist metadata and first page only when this detail has no
    /// completed load yet. Empty successful results are reused; overlapping
    /// entries share the active request and its failure, expiry or
    /// cancellation outcome. A delete mutation is never disturbed or joined by
    /// `loadIfNeeded`, and a successful delete invalidates the completed load.
    /// Explicit `load` remains a replacement reload.
    public func loadIfNeeded(client: MarinerClient) async {
        guard !hasLoaded, !authExpired, !Task.isCancelled, !loadState.isMutating else { return }
        let generation = listingGeneration
        while isLoading || loadState.isMutating {
            await waitForActiveLoad()
            guard !Task.isCancelled, !hasLoaded, !authExpired,
                  generation == listingGeneration else { return }
            if loadState.isMutating { return }
            if loadError != nil, !isLoading { return }
        }
        guard !hasLoaded, !isLoading, !loadState.isMutating, !authExpired,
              !Task.isCancelled, generation == listingGeneration else { return }
        await load(client: client)
    }

    public func load(client: MarinerClient) async {
        guard !loadState.isMutating, let id = loadState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            async let page = client.smartPlaylistItems(id: playlistId, offset: 0, limit: 40)
            async let playlists = client.smartPlaylists()
            return try await (page, playlists)
        }
        if loadState.finishRequest(id) {
            if let (page, allPlaylists) = outcome?.applyPrimary(to: &loadState) {
                itemMembership.replace(with: page.items) { $0.id }
                items = page.items
                total = page.total
                pagination.replace(count: items.count, total: total)
                playlist = allPlaylists.first { $0.id == playlistId }
                hasLoaded = true
            }
            notifyLoadFinished()
        }
    }

    public func loadMore(client: MarinerClient) async {
        guard !Task.isCancelled, hasMore else { return }
        if pagination.requiresExplicitRetry(state: loadState, hasMore: hasMore) {
            pagination.beginExplicitRetry()
        }
        guard let id = loadState.startRequest(more: true) else { return }
        let authRevision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.smartPlaylistItems(
                id: playlistId,
                offset: pagination.offset,
                limit: 40
            )
        }
        if loadState.finishRequest(id) {
            if let outcome {
                guard let page = outcome.applyLoadMore(to: &loadState) else { return }
                let previousCount = items.count
                itemMembership.appendUnique(page.items, to: &items) { $0.id }
                pagination.advance(count: page.items.count, total: page.total, grew: items.count > previousCount)
                total = page.total
            } else {
                pagination.cancelPage(
                    unexpected: loadState.cancellationIsUnexpected(since: authRevision)
                )
            }
        }
    }

    @discardableResult
    public func delete(client: MarinerClient) async -> Bool {
        guard !loadState.isMutating, let id = loadState.startRequest() else { return false }
        listingGeneration &+= 1
        loadState.beginMutation()
        let outcome = await StoreOperation.cancellable {
            try await client.deleteSmartPlaylist(id: playlistId)
        }
        loadState.finishMutation()
        guard loadState.finishRequest(id) else { return false }
        let deleted = outcome?.applyMutation(to: &loadState) != nil
        if deleted {
            hasLoaded = false
        }
        notifyLoadFinished()
        return deleted
    }

    private func waitForActiveLoad() async {
        guard isLoading || loadState.isMutating, !Task.isCancelled else { return }
        await loadWaiters.wait(
            whileActive: { [weak self] in
                guard let self else { return false }
                return self.isLoading || self.loadState.isMutating
            },
            onRegister: { [weak self] in self?.onLoadWaiterRegistered?() }
        )
    }

    private func notifyLoadFinished() {
        loadWaiters.notifyFinished()
    }
}
