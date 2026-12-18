import Foundation
import Observation

/// Owns smart playlist listing, create/update/delete mutations and errors.
@MainActor
@Observable
public final class SmartPlaylistsStore {
    public private(set) var playlists: [SmartPlaylist] = []

    private enum Mutation {
        case save(SmartPlaylist)
        case delete(String)
    }

    private var loadState = StoreLoadState()
    @ObservationIgnored private var pendingLoadMutations: [Mutation] = []
    @ObservationIgnored private var authEpoch: UInt64 = 0
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public private(set) var mutationError: String?
    public var isMutating: Bool { loadState.isMutating }
    public var authExpired: Bool { loadState.authExpired }

    public init() {}

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        pendingLoadMutations.removeAll()
        let startAuthEpoch = authEpoch
        let outcome = await StoreOperation.cancellable { try await client.smartPlaylists() }
        guard loadState.finishRequest(id) else { return }
        let overlays = pendingLoadMutations
        pendingLoadMutations.removeAll()
        guard let outcome else { return }
        if outcome.isUnauthorized { authEpoch &+= 1 }
        if let value = outcome.applyPrimary(to: &loadState) {
            loadState.authExpired = authEpoch != startAuthEpoch
            var merged = value
            for mutation in overlays {
                apply(mutation, to: &merged)
            }
            playlists = merged
        }
    }

    public func save(
        editing: SmartPlaylist?,
        name: String,
        rules: JSONValue?,
        sorts: [String]?,
        client: MarinerClient
    ) async -> SmartPlaylist? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !loadState.isMutating else { return nil }
        loadState.isMutating = true
        mutationError = nil
        defer { loadState.isMutating = false }
        let startAuthEpoch = authEpoch
        let outcome = await StoreOperation.cancellable {
            if let editing {
                return try await client.updateSmartPlaylist(
                    id: editing.id,
                    name: trimmed,
                    rules: rules,
                    sorts: sorts
                )
            }
            return try await client.createSmartPlaylist(
                name: trimmed,
                rules: rules,
                sorts: sorts
            )
        }
        guard let outcome else { return nil }
        switch outcome {
        case let .success(saved):
            loadState.authExpired = authEpoch != startAuthEpoch
            record(.save(saved))
            return saved
        case .unauthorized:
            authEpoch &+= 1
            loadState.authExpired = true
        case let .failure(message):
            mutationError = message
        }
        return nil
    }

    @discardableResult
    public func delete(id: String, client: MarinerClient) async -> Bool {
        guard !loadState.isMutating else { return false }
        loadState.isMutating = true
        mutationError = nil
        defer { loadState.isMutating = false }
        let startAuthEpoch = authEpoch
        let outcome = await StoreOperation.cancellable {
            try await client.deleteSmartPlaylist(id: id)
        }
        guard let outcome else { return false }
        switch outcome {
        case .success:
            loadState.authExpired = authEpoch != startAuthEpoch
            record(.delete(id))
            return true
        case .unauthorized:
            authEpoch &+= 1
            loadState.authExpired = true
        case let .failure(message):
            mutationError = message
        }
        return false
    }

    @discardableResult
    public func delete(_ playlist: SmartPlaylist, client: MarinerClient) async -> Bool {
        await delete(id: playlist.id, client: client)
    }

    private func record(_ mutation: Mutation) {
        if loadState.isLoading {
            pendingLoadMutations.append(mutation)
        }
        apply(mutation, to: &playlists)
    }

    private func apply(_ mutation: Mutation, to list: inout [SmartPlaylist]) {
        switch mutation {
        case let .save(saved):
            if let index = list.firstIndex(where: { $0.id == saved.id }) {
                list[index] = saved
            } else {
                list.append(saved)
            }
        case let .delete(id):
            list.removeAll { $0.id == id }
        }
    }
}
