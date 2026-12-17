import Foundation
import Observation

/// Owns smart playlist listing, create/update/delete mutations and errors.
@MainActor
@Observable
public final class SmartPlaylistsStore {
    public private(set) var playlists: [SmartPlaylist] = []
    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public private(set) var mutationError: String?
    public var isMutating: Bool { loadState.isMutating }
    public var authExpired: Bool { loadState.authExpired }

    public init() {}

    public func load(client: MarinerClient) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        let outcome = await StoreOperation.run { try await client.smartPlaylists() }
        if let value = outcome.applyPrimary(to: &loadState) {
            playlists = value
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
        let outcome = await StoreOperation.run {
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
        switch outcome {
        case let .success(saved):
            if let index = playlists.firstIndex(where: { $0.id == saved.id }) {
                playlists[index] = saved
            } else {
                playlists.append(saved)
            }
            loadState.authExpired = false
            return saved
        case .unauthorized:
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
        let outcome = await StoreOperation.run {
            try await client.deleteSmartPlaylist(id: id)
        }
        switch outcome {
        case .success:
            playlists.removeAll { $0.id == id }
            loadState.authExpired = false
            return true
        case .unauthorized:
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
}
