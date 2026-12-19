import Foundation
import Observation

@MainActor
@Observable
public final class CollectionsStore {
    public private(set) var collections: [CollectionSummary] = []
    public private(set) var hasLoaded = false
    /// Failure from the most recent mutation, kept separate from load errors so
    /// inline picker errors stay visible while the populated list remains.
    public private(set) var mutationError: String?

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
            hasLoaded = true
        }
    }

    @discardableResult
    public func create(name: String, client: MarinerClient) async -> CollectionSummary? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        mutationError = nil
        loadState.errorMessage = nil
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.createCollection(name: trimmed)
        }
        guard let outcome else { return nil }
        guard let created = outcome.applyMutation(to: &loadState, since: revision) else {
            captureMutationFailure(outcome)
            return nil
        }
        mutationError = nil
        record(.create(created))
        return created
    }

    public func rename(_ collection: CollectionSummary, name: String, client: MarinerClient) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutationError = nil
        loadState.errorMessage = nil
        renameSequence &+= 1
        let order = renameSequence
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.renameCollection(id: collection.id, name: trimmed)
        }
        guard let outcome else { return }
        guard outcome.isUnauthorized || order >= (lastAppliedRename[collection.id] ?? 0) else { return }
        guard let updated = outcome.applyMutation(to: &loadState, since: revision) else {
            captureMutationFailure(outcome)
            return
        }
        // The latest-started rename for an id owns its local result, so a late
        // older response cannot replace a newer name.
        lastAppliedRename[collection.id] = order
        mutationError = nil
        record(.rename(updated))
    }

    public func delete(_ collection: CollectionSummary, client: MarinerClient) async {
        _ = await delete(id: collection.id, client: client)
    }

    @discardableResult
    public func delete(id: String, client: MarinerClient) async -> Bool {
        mutationError = nil
        loadState.errorMessage = nil
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.deleteCollection(id: id)
        }
        guard let outcome else { return false }
        guard outcome.applyMutation(to: &loadState, since: revision) != nil else {
            captureMutationFailure(outcome)
            return false
        }
        mutationError = nil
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
        mutationError = nil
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
        guard let outcome else { return false }
        guard outcome.applyMutation(to: &loadState, since: revision) != nil else {
            captureMutationFailure(outcome)
            return false
        }
        mutationError = nil
        return true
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
        mutationError = nil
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
        guard let outcome else { return nil }
        guard outcome.applyMutation(to: &loadState, since: revision) != nil else {
            captureMutationFailure(outcome)
            return nil
        }
        mutationError = nil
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
        mutationError = nil
        defer { loadState.finishMutation() }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.removeCollectionItem(collectionId: collectionId, itemId: itemId)
        }
        guard let outcome else { return false }
        guard outcome.applyMutation(to: &loadState, since: revision) != nil else {
            captureMutationFailure(outcome)
            return false
        }
        mutationError = nil
        return true
    }

    private func captureMutationFailure<Value: Sendable>(_ outcome: StoreOutcome<Value>) {
        if outcome.isUnauthorized {
            mutationError = nil
        } else {
            mutationError = loadState.errorMessage
            loadState.errorMessage = nil
        }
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
