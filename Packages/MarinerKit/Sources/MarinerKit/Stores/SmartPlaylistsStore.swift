import Foundation
import Observation

/// Owns smart playlist listing, create/update/delete mutations and errors.
@MainActor
@Observable
public final class SmartPlaylistsStore {
    public private(set) var playlists: [SmartPlaylist] = []
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var mutationError: String?
    public private(set) var isMutating = false
    public private(set) var authExpired = false

    public init() {}

    public func load(client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            playlists = try await client.smartPlaylists()
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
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
        guard !trimmed.isEmpty, !isMutating else { return nil }
        isMutating = true
        mutationError = nil
        defer { isMutating = false }
        do {
            let saved: SmartPlaylist
            if let editing {
                saved = try await client.updateSmartPlaylist(
                    id: editing.id,
                    name: trimmed,
                    rules: rules,
                    sorts: sorts
                )
            } else {
                saved = try await client.createSmartPlaylist(
                    name: trimmed,
                    rules: rules,
                    sorts: sorts
                )
            }
            if let index = playlists.firstIndex(where: { $0.id == saved.id }) {
                playlists[index] = saved
            } else {
                playlists.append(saved)
            }
            authExpired = false
            return saved
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            mutationError = error.localizedDescription
        }
        return nil
    }

    @discardableResult
    public func delete(id: String, client: MarinerClient) async -> Bool {
        guard !isMutating else { return false }
        isMutating = true
        mutationError = nil
        defer { isMutating = false }
        do {
            try await client.deleteSmartPlaylist(id: id)
            playlists.removeAll { $0.id == id }
            authExpired = false
            return true
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            mutationError = error.localizedDescription
        }
        return false
    }

    @discardableResult
    public func delete(_ playlist: SmartPlaylist, client: MarinerClient) async -> Bool {
        await delete(id: playlist.id, client: client)
    }
}
