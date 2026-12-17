import Foundation
import Observation

@MainActor
@Observable
public final class CollectionsStore {
    public private(set) var collections: [CollectionSummary] = []
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false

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
        do {
            try await client.deleteCollection(id: collection.id)
            collections.removeAll { $0.id == collection.id }
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
