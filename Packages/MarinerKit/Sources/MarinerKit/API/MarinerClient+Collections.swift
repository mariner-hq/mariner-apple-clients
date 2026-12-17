import Foundation

extension MarinerClient {
    /// `GET /api/v1/me/stats` -- viewer watch statistics summary.
    public func userStats() async throws -> UserStats {
        let request = try makeRequest(path: "api/v1/me/stats")
        return try await send(request, as: UserStats.self).value
    }

    /// `GET /api/v1/activity-feed` -- paginated viewer activity entries.
    public func activityFeed(page: Int = 0, perPage: Int = 50) async throws -> ActivityFeedResponse {
        let request = try makeRequest(
            path: "api/v1/activity-feed",
            queryItems: [
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "per_page", value: String(perPage)),
            ]
        )
        return try await send(request, as: ActivityFeedResponse.self).value
    }

    /// `GET /api/v1/collections` -- viewer's collections with member counts.
    public func collections(containsItemId: String? = nil, containsShowId: String? = nil) async throws -> [CollectionSummary] {
        var query: [URLQueryItem] = []
        if let containsItemId = containsItemId?.trimmedNonEmpty {
            query.append(URLQueryItem(name: "contains_item_id", value: containsItemId))
        }
        if let containsShowId = containsShowId?.trimmedNonEmpty {
            query.append(URLQueryItem(name: "contains_show_id", value: containsShowId))
        }
        let request = try makeRequest(path: "api/v1/collections", queryItems: query)
        return try await send(request, as: [CollectionSummary].self).value
    }

    public func createCollection(name: String) async throws -> CollectionSummary {
        let body = try encodeBody(CollectionNameRequest(name: name))
        let request = try makeRequest(path: "api/v1/collections", method: "POST", body: body)
        return try await send(request, as: CollectionSummary.self).value
    }

    public func renameCollection(id: String, name: String) async throws -> CollectionSummary {
        let body = try encodeBody(CollectionNameRequest(name: name))
        let request = try makeRequest(path: "api/v1/collections/\(pathComponent(id))", method: "PUT", body: body)
        return try await send(request, as: CollectionSummary.self).value
    }

    public func deleteCollection(id: String) async throws {
        let request = try makeRequest(path: "api/v1/collections/\(pathComponent(id))", method: "DELETE")
        _ = try await perform(request)
    }

    public func addCollectionItem(collectionId: String, itemId: String) async throws {
        let body = try encodeBody(CollectionItemRequest(mediaItemId: itemId))
        let request = try makeRequest(
            path: "api/v1/collections/\(pathComponent(collectionId))/items",
            method: "POST",
            body: body
        )
        _ = try await perform(request)
    }

    /// `POST /api/v1/collections/{id}/items` with a TV show target.
    public func addCollectionShow(collectionId: String, showId: String) async throws {
        let body = try encodeBody(CollectionItemRequest(showId: showId))
        let request = try makeRequest(
            path: "api/v1/collections/\(pathComponent(collectionId))/items",
            method: "POST",
            body: body
        )
        _ = try await perform(request)
    }

    public func removeCollectionItem(collectionId: String, itemId: String) async throws {
        let request = try makeRequest(
            path: "api/v1/collections/\(pathComponent(collectionId))/items/\(pathComponent(itemId))",
            method: "DELETE"
        )
        _ = try await perform(request)
    }
}
