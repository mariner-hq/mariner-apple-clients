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
    public private(set) var technicalInfo: TechnicalInfo?
    public private(set) var technicalInfoError: String?

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    private var loadedId: String?
    private var technicalToken: UUID?
    private var favoriteToken: UUID?
    private var hasLocalFavoriteMutation = false

    public init() {}

    public func load(itemId: String, client: MarinerClient, force: Bool = false) async {
        if !force, loadedId == itemId, case .loaded = state { return }
        guard let requestId = loadState.startRequest() else { return }
        let isNewItem = loadedId != itemId
        if isNewItem {
            loadedId = itemId
            state = .loading
            technicalInfo = nil
            technicalInfoError = nil
            technicalToken = nil
            favoriteToken = nil
            hasLocalFavoriteMutation = false
            isFavorite = false
            isUpdatingFavorite = false
            favoriteError = nil
        } else if state.value == nil {
            state = .loading
        }

        let technicalRequest = UUID()
        technicalToken = technicalRequest
        async let technicalOutcome = StoreOperation.cancellable {
            try await client.technicalInfo(itemId: itemId)
        }
        let itemOutcome = await StoreOperation.cancellable { try await client.item(id: itemId) }
        guard loadState.finishRequest(requestId) else {
            _ = await technicalOutcome
            return
        }

        let primarySucceeded: Bool
        if let itemOutcome {
            if let item = itemOutcome.applyPrimary(to: &loadState) {
                state = .loaded(item)
                applyFavoriteAfterLoad(item, isNewItem: isNewItem)
                primarySucceeded = true
            } else {
                if state.value == nil {
                    state = loadState.errorMessage.map(LoadState.failed) ?? .idle
                }
                primarySucceeded = false
            }
        } else {
            if state.value == nil { state = .idle }
            primarySucceeded = false
        }

        let technicalResult = await technicalOutcome
        applyTechnicalOutcome(
            technicalResult,
            token: technicalRequest,
            primarySucceeded: primarySucceeded
        )
    }

    /// Retries only the supplemental technical-info read for the loaded item.
    public func reloadTechnicalInfo(client: MarinerClient) async {
        guard !loadState.isLoading, let itemId = loadedId, case .loaded = state else { return }
        let token = UUID()
        technicalToken = token
        technicalInfoError = nil
        let outcome = await StoreOperation.cancellable {
            try await client.technicalInfo(itemId: itemId)
        }
        guard technicalToken == token, loadedId == itemId else { return }
        applyTechnicalOutcome(outcome, token: token, primarySucceeded: true)
    }

    public func toggleFavorite(client: MarinerClient) async {
        guard !isUpdatingFavorite, case .loaded = state, let itemId = loadedId else { return }
        let previous = isFavorite
        let target = !previous
        let token = UUID()
        favoriteToken = token
        hasLocalFavoriteMutation = true
        isUpdatingFavorite = true
        favoriteError = nil
        isFavorite = target

        let outcome = await StoreOperation.run {
            try await client.setFavorite(itemId: itemId, isFavorite: target)
        }
        guard favoriteToken == token else { return }
        isUpdatingFavorite = false
        switch outcome {
        case .success:
            break
        case .unauthorized:
            isFavorite = previous
            loadState.authExpired = true
        case let .failure(message):
            isFavorite = previous
            favoriteError = message
        }
    }

    public func clearFavoriteError() {
        favoriteError = nil
    }

    private func applyFavoriteAfterLoad(_ item: MediaItem, isNewItem: Bool) {
        if isNewItem {
            isFavorite = item.favorited
            favoriteError = nil
        } else if !hasLocalFavoriteMutation && !isUpdatingFavorite {
            isFavorite = item.favorited
        }
    }

    private func applyTechnicalOutcome(
        _ outcome: StoreOutcome<TechnicalInfo>?,
        token: UUID,
        primarySucceeded: Bool
    ) {
        guard technicalToken == token else { return }
        guard primarySucceeded else {
            if let outcome, outcome.isUnauthorized {
                loadState.authExpired = true
            }
            return
        }
        switch outcome {
        case let .success(info)?:
            technicalInfo = info
            technicalInfoError = nil
        case .unauthorized?:
            loadState.authExpired = true
            technicalInfoError = nil
        case let .failure(message)?:
            technicalInfoError = message
        case nil:
            break
        }
    }
}
