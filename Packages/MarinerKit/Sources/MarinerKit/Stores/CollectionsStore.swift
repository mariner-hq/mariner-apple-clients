import Foundation
import Observation

@MainActor
@Observable
public final class CollectionsStore {
    public private(set) var collections: [CollectionSummary] = []
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false
    public private(set) var isMutating = false

    public init() {}

    public func load(
        client: MarinerClient,
        containsItemId: String? = nil,
        containsShowId: String? = nil
    ) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            collections = try await client.collections(
                containsItemId: containsItemId,
                containsShowId: containsShowId
            )
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func create(name: String, client: MarinerClient) async -> CollectionSummary? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let created = try await client.createCollection(name: trimmed)
            collections.append(created)
            return created
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
        return nil
    }

    public func rename(_ collection: CollectionSummary, name: String, client: MarinerClient) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try await client.renameCollection(id: collection.id, name: trimmed)
            if let index = collections.firstIndex(where: { $0.id == updated.id }) {
                collections[index] = updated
            }
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func delete(_ collection: CollectionSummary, client: MarinerClient) async {
        _ = await delete(id: collection.id, client: client)
    }

    @discardableResult
    public func delete(id: String, client: MarinerClient) async -> Bool {
        errorMessage = nil
        do {
            try await client.deleteCollection(id: id)
            collections.removeAll { $0.id == id }
            authExpired = false
            return true
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
        return false
    }

    /// Adds or removes a media item or show from a collection.
    @discardableResult
    public func toggle(
        target: CollectionTarget,
        collection: CollectionSummary,
        client: MarinerClient
    ) async -> Bool {
        guard !isMutating else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            if collection.containsTarget == true {
                try await client.removeCollectionItem(collectionId: collection.id, itemId: target.id)
            } else {
                switch target {
                case let .item(id):
                    try await client.addCollectionItem(collectionId: collection.id, itemId: id)
                case let .show(id):
                    try await client.addCollectionShow(collectionId: collection.id, showId: id)
                }
            }
            authExpired = false
            return true
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
        return false
    }

    /// Creates a collection and adds the target to it in one flow.
    @discardableResult
    public func createAndAdd(
        name: String,
        target: CollectionTarget,
        client: MarinerClient
    ) async -> CollectionSummary? {
        guard !isMutating else { return nil }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        guard let created = await create(name: name, client: client) else { return nil }
        do {
            switch target {
            case let .item(id):
                try await client.addCollectionItem(collectionId: created.id, itemId: id)
            case let .show(id):
                try await client.addCollectionShow(collectionId: created.id, showId: id)
            }
            authExpired = false
            return created
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
        return nil
    }

    @discardableResult
    public func removeItem(
        collectionId: String,
        itemId: String,
        client: MarinerClient
    ) async -> Bool {
        guard !isMutating else { return false }
        isMutating = true
        errorMessage = nil
        defer { isMutating = false }
        do {
            try await client.removeCollectionItem(collectionId: collectionId, itemId: itemId)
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
