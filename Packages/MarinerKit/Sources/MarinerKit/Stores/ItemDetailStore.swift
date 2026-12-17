import Foundation
import Observation

/// Loads one media item and owns its favorite mutation state.
@MainActor
@Observable
public final class ItemDetailStore {
    public private(set) var state: LoadState<MediaItem> = .idle
    public private(set) var isFavorite = false
    public private(set) var isUpdatingFavorite = false
    public private(set) var favoriteError: String?
    public private(set) var authExpired = false
    public private(set) var technicalInfo: TechnicalInfo?

    private var loadedId: String?

    public init() {}

    public func load(itemId: String, client: MarinerClient, force: Bool = false) async {
        if !force, loadedId == itemId, case .loaded = state { return }
        if loadedId == itemId, case .loading = state { return }

        loadedId = itemId
        state = .loading
        technicalInfo = nil
        do {
            async let itemTask = client.item(id: itemId)
            async let technicalTask = Self.loadTechnicalInfo(itemId: itemId, client: client)
            let item = try await itemTask
            state = .loaded(item)
            isFavorite = item.favorited
            favoriteError = nil
            authExpired = false
            let technical = await technicalTask
            technicalInfo = technical.info
            if technical.unauthorized { authExpired = true }
        } catch MarinerError.unauthorized {
            authExpired = true
            state = .failed((MarinerError.unauthorized as Error).localizedDescription)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    public func toggleFavorite(client: MarinerClient) async {
        guard !isUpdatingFavorite, let itemId = loadedId else { return }
        let previous = isFavorite
        let target = !previous
        isUpdatingFavorite = true
        favoriteError = nil
        isFavorite = target

        do {
            try await client.setFavorite(itemId: itemId, isFavorite: target)
        } catch MarinerError.unauthorized {
            isFavorite = previous
            authExpired = true
        } catch {
            isFavorite = previous
            favoriteError = error.localizedDescription
        }
        isUpdatingFavorite = false
    }

    public func clearFavoriteError() {
        favoriteError = nil
    }

    private static func loadTechnicalInfo(
        itemId: String,
        client: MarinerClient
    ) async -> (info: TechnicalInfo?, unauthorized: Bool) {
        do {
            return (try await client.technicalInfo(itemId: itemId), false)
        } catch MarinerError.unauthorized {
            return (nil, true)
        } catch {
            return (nil, false)
        }
    }
}
