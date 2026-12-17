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
        async let itemOutcome = StoreOperation.run { try await client.item(id: itemId) }
        let technical = await Self.loadTechnicalInfo(itemId: itemId, client: client)
        let outcome = await itemOutcome
        switch outcome {
        case let .success(item):
            state = .loaded(item)
            isFavorite = item.favorited
            favoriteError = nil
            authExpired = false
            technicalInfo = technical.info
            if technical.unauthorized { authExpired = true }
        case .unauthorized:
            authExpired = true
            state = .failed(StoreOutcome<MediaItem>.unauthorizedMessage)
        case let .failure(message):
            state = .failed(message)
        }
    }

    public func toggleFavorite(client: MarinerClient) async {
        guard !isUpdatingFavorite, let itemId = loadedId else { return }
        let previous = isFavorite
        let target = !previous
        isUpdatingFavorite = true
        favoriteError = nil
        isFavorite = target

        let outcome = await StoreOperation.run {
            try await client.setFavorite(itemId: itemId, isFavorite: target)
        }
        switch outcome {
        case .success:
            break
        case .unauthorized:
            isFavorite = previous
            authExpired = true
        case let .failure(message):
            isFavorite = previous
            favoriteError = message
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
        let outcome = await StoreOperation.run { try await client.technicalInfo(itemId: itemId) }
        switch outcome {
        case let .success(info):
            return (info, false)
        case .unauthorized:
            return (nil, true)
        case .failure:
            MarinerLog.store.info("Technical info unavailable for item detail")
            return (nil, false)
        }
    }
}
