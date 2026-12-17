import Foundation

extension MarinerClient {
    /// `GET /api/v1/search` -- ranked titles plus capped people matches.
    public func search(
        query: String,
        type: String? = nil,
        offset: Int = 0,
        limit: Int = 20
    ) async throws -> SearchResponse {
        var items = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let type = type?.trimmedNonEmpty {
            items.append(URLQueryItem(name: "type", value: type))
        }
        let request = try makeRequest(path: "api/v1/search", queryItems: items)
        return try await send(request, as: SearchResponse.self).value
    }

    /// `GET /api/v1/genres` -- visible genres with tagged item counts.
    public func genres() async throws -> [Genre] {
        let request = try makeRequest(path: "api/v1/genres")
        return try await send(request, as: [Genre].self).value
    }

    /// `GET /api/v1/people` -- paginated people in the requested order/role.
    public func people(
        offset: Int = 0,
        limit: Int = 20,
        sort: PersonSortOption = .credits,
        role: PersonRoleFilter = .all
    ) async throws -> PaginatedPeopleResponse {
        var items = [
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "sort", value: sort.rawValue),
        ]
        if let roleValue = role.serverValue {
            items.append(URLQueryItem(name: "role", value: roleValue))
        }
        let request = try makeRequest(path: "api/v1/people", queryItems: items)
        return try await send(request, as: PaginatedPeopleResponse.self).value
    }

    /// `GET /api/v1/people/{id}` -- one person with visible credit count.
    public func person(id: String) async throws -> Person {
        let request = try makeRequest(path: "api/v1/people/\(pathComponent(id))")
        return try await send(request, as: Person.self).value
    }

    /// `POST /api/v1/browse/favorites` -- flat favorite items for a query.
    public func browseFavorites(_ query: BrowseRequest) async throws -> PaginatedMediaItems {
        let body = try encodeBody(query)
        let request = try makeRequest(path: "api/v1/browse/favorites", method: "POST", body: body)
        return try await send(request, as: PaginatedMediaItems.self).value
    }
}
