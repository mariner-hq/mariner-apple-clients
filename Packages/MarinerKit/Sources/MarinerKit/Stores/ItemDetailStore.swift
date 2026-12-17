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
            let item = try await client.item(id: itemId)
            state = .loaded(item)
            isFavorite = item.favorited
            favoriteError = nil
            authExpired = false
            do {
                technicalInfo = try await client.technicalInfo(itemId: itemId)
            } catch MarinerError.unauthorized {
                authExpired = true
            } catch {
                technicalInfo = nil
            }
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
}
