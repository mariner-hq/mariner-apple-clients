import Foundation
import Observation

@MainActor
@Observable
public final class CollectionsStore {
    public private(set) var collections: [CollectionSummary] = []

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }
    public var isMutating: Bool { loadState.isMutating }

    public init() {}

    public func load(
        client: MarinerClient,
        containsItemId: String? = nil,
        containsShowId: String? = nil
    ) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        let outcome = await StoreOperation.run {
            try await client.collections(
                containsItemId: containsItemId,
                containsShowId: containsShowId
            )
        }
        if let value = outcome.applyPrimary(to: &loadState) {
            collections = value
        }
    }

    @discardableResult
    public func create(name: String, client: MarinerClient) async -> CollectionSummary? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let outcome = await StoreOperation.run {
            try await client.createCollection(name: trimmed)
        }
        guard let created = outcome.applyMutation(to: &loadState) else { return nil }
        collections.append(created)
        return created
    }

    public func rename(_ collection: CollectionSummary, name: String, client: MarinerClient) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let outcome = await StoreOperation.run {
            try await client.renameCollection(id: collection.id, name: trimmed)
        }
        guard let updated = outcome.applyMutation(to: &loadState) else { return }
        if let index = collections.firstIndex(where: { $0.id == updated.id }) {
            collections[index] = updated
        }
    }

    public func delete(_ collection: CollectionSummary, client: MarinerClient) async {
        _ = await delete(id: collection.id, client: client)
    }

    @discardableResult
    public func delete(id: String, client: MarinerClient) async -> Bool {
        loadState.errorMessage = nil
        let outcome = await StoreOperation.run {
            try await client.deleteCollection(id: id)
        }
        guard outcome.applyMutation(to: &loadState) != nil else { return false }
        collections.removeAll { $0.id == id }
        return true
    }

    /// Adds or removes a media item or show from a collection.
    @discardableResult
    public func toggle(
        target: CollectionTarget,
        collection: CollectionSummary,
        client: MarinerClient
    ) async -> Bool {
        guard !loadState.isMutating else { return false }
        loadState.beginMutation()
        defer { loadState.finishMutation() }
        let outcome = await StoreOperation.run {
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
        }
        return outcome.applyMutation(to: &loadState) != nil
    }

    /// Creates a collection and adds the target to it in one flow.
    @discardableResult
    public func createAndAdd(
        name: String,
        target: CollectionTarget,
        client: MarinerClient
    ) async -> CollectionSummary? {
        guard !loadState.isMutating else { return nil }
        loadState.beginMutation()
        defer { loadState.finishMutation() }
        guard let created = await create(name: name, client: client) else { return nil }
        let outcome = await StoreOperation.run {
            switch target {
            case let .item(id):
                try await client.addCollectionItem(collectionId: created.id, itemId: id)
            case let .show(id):
                try await client.addCollectionShow(collectionId: created.id, showId: id)
            }
        }
        guard outcome.applyMutation(to: &loadState) != nil else { return nil }
        return created
    }

    @discardableResult
    public func removeItem(
        collectionId: String,
        itemId: String,
        client: MarinerClient
    ) async -> Bool {
        guard !loadState.isMutating else { return false }
        loadState.beginMutation()
        defer { loadState.finishMutation() }
        let outcome = await StoreOperation.run {
            try await client.removeCollectionItem(collectionId: collectionId, itemId: itemId)
        }
        return outcome.applyMutation(to: &loadState) != nil
    }
}
