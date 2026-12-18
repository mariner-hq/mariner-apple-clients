import Foundation
import Observation

@MainActor
@Observable
public final class CollectionsStore {
    public private(set) var collections: [CollectionSummary] = []

    private enum Mutation {
        case create(CollectionSummary)
        case rename(CollectionSummary)
        case delete(String)
    }

    private var loadState = StoreLoadState()
    @ObservationIgnored private var pendingLoadMutations: [Mutation] = []
    @ObservationIgnored private var renameSequence: UInt64 = 0
    @ObservationIgnored private var lastAppliedRename: [String: UInt64] = [:]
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
        guard let id = loadState.startRequest() else { return }
        pendingLoadMutations.removeAll()
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.collections(
                containsItemId: containsItemId,
                containsShowId: containsShowId
            )
        }
        guard loadState.finishRequest(id) else { return }
        let overlays = pendingLoadMutations
        pendingLoadMutations.removeAll()
        guard let outcome else { return }
        if let value = outcome.applyPrimary(to: &loadState, since: revision) {
            var merged = value
            for mutation in overlays {
                apply(mutation, to: &merged)
            }
            collections = merged
        }
    }

    @discardableResult
    public func create(name: String, client: MarinerClient) async -> CollectionSummary? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.createCollection(name: trimmed)
        }
        guard let created = outcome?.applyMutation(to: &loadState, since: revision) else { return nil }
        record(.create(created))
        return created
    }

    public func rename(_ collection: CollectionSummary, name: String, client: MarinerClient) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        renameSequence &+= 1
        let order = renameSequence
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.renameCollection(id: collection.id, name: trimmed)
        }
        guard let outcome else { return }
        guard outcome.isUnauthorized || order >= (lastAppliedRename[collection.id] ?? 0) else { return }
        guard let updated = outcome.applyMutation(to: &loadState, since: revision) else { return }
        // The latest-started rename for an id owns its local result, so a late
        // older response cannot replace a newer name.
        lastAppliedRename[collection.id] = order
        record(.rename(updated))
    }

    public func delete(_ collection: CollectionSummary, client: MarinerClient) async {
        _ = await delete(id: collection.id, client: client)
    }

    @discardableResult
    public func delete(id: String, client: MarinerClient) async -> Bool {
        loadState.errorMessage = nil
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.deleteCollection(id: id)
        }
        guard outcome?.applyMutation(to: &loadState, since: revision) != nil else { return false }
        lastAppliedRename[id] = nil
        record(.delete(id))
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
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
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
        return outcome?.applyMutation(to: &loadState, since: revision) != nil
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
        let revision = loadState.authRevision
        guard let created = await create(name: name, client: client), !authExpired else { return nil }
        let outcome = await StoreOperation.cancellable {
            switch target {
            case let .item(id):
                try await client.addCollectionItem(collectionId: created.id, itemId: id)
            case let .show(id):
                try await client.addCollectionShow(collectionId: created.id, showId: id)
            }
        }
        guard outcome?.applyMutation(to: &loadState, since: revision) != nil else { return nil }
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
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.removeCollectionItem(collectionId: collectionId, itemId: itemId)
        }
        return outcome?.applyMutation(to: &loadState, since: revision) != nil
    }

    private func record(_ mutation: Mutation) {
        if loadState.isLoading {
            pendingLoadMutations.append(mutation)
        }
        apply(mutation, to: &collections)
    }

    private func apply(_ mutation: Mutation, to list: inout [CollectionSummary]) {
        switch mutation {
        case let .create(created):
            if let index = list.firstIndex(where: { $0.id == created.id }) {
                list[index] = created
            } else {
                list.append(created)
            }
        case let .rename(updated):
            if let index = list.firstIndex(where: { $0.id == updated.id }) {
                list[index] = updated
            }
        case let .delete(id):
            list.removeAll { $0.id == id }
        }
    }
}
