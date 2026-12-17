import Foundation
import Observation

/// Paginated smart playlist results plus the playlist metadata needed by the
/// detail screen's edit/delete actions.
@MainActor
@Observable
public final class SmartPlaylistDetailStore {
    public let playlistId: String
    public private(set) var playlist: SmartPlaylist?
    public private(set) var items: [LibraryEntry] = []
    public private(set) var total = 0
    public private(set) var isLoading = false
    public private(set) var isLoadingMore = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false

    public init(playlistId: String) {
        self.playlistId = playlistId
    }

    public var hasMore: Bool { items.count < total }

    public func load(client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let pageTask = client.smartPlaylistItems(id: playlistId, offset: 0, limit: 40)
            async let playlistsTask = client.smartPlaylists()
            let page = try await pageTask
            items = page.items
            total = page.total
            let allPlaylists = try await playlistsTask
            playlist = allPlaylists.first { $0.id == playlistId }
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func loadMore(client: MarinerClient) async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await client.smartPlaylistItems(
                id: playlistId,
                offset: items.count,
                limit: 40
            )
            var seen = Set(items.map(\.id))
            for entry in page.items where !seen.contains(entry.id) {
                items.append(entry)
                seen.insert(entry.id)
            }
            total = page.total
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func delete(client: MarinerClient) async -> Bool {
        do {
            try await client.deleteSmartPlaylist(id: playlistId)
            authExpired = false
            return true
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
        return false
    }
}
