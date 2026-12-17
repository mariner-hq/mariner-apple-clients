import Foundation

/// Thin async/await client for the Mariner REST API.
///
/// Native clients authenticate with `Authorization: Bearer <token>` (the
/// preferred credential in the server's OpenAPI description) and group their
/// sessions under one device with the `X-Mariner-Device` header. The server
/// token set is small and focused on the app's milestone; new endpoints are
/// added here as typed methods with models mirroring `openapi/spec.json`.
public struct MarinerClient: Sendable {
    public let baseURL: URL
    public let token: String?
    public let deviceToken: String?
    public let userAgent: String
    private let session: URLSession

    /// A 401 means different things depending on the endpoint: rejected
    /// credentials on login, an expired/invalid session everywhere else.
    private enum UnauthorizedContext {
        case credentials
        case session
    }

    public static var defaultUserAgent: String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        #if os(iOS)
        return "Mariner-iOS/0.1 (iPhone; iOS \(os))"
        #elseif os(tvOS)
        return "Mariner-tvOS/0.1 (Apple TV; tvOS \(os))"
        #elseif os(macOS)
        return "Mariner-macOS/0.1 (Macintosh; macOS \(os))"
        #else
        return "Mariner/0.1"
        #endif
    }

    public init(
        baseURL: URL,
        token: String? = nil,
        deviceToken: String? = nil,
        session: URLSession = .mariner(),
        userAgent: String = MarinerClient.defaultUserAgent
    ) {
        self.baseURL = baseURL
        self.token = token
        self.deviceToken = deviceToken
        self.session = session
        self.userAgent = userAgent
    }

    /// A copy of this client carrying freshly issued credentials.
    public func authenticated(token: String, deviceToken: String?) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: token,
            deviceToken: deviceToken,
            session: session,
            userAgent: userAgent
        )
    }

    // MARK: - Endpoints

    /// `POST /api/v1/auth/login` -- returns the session token, user, and the
    /// server-issued device token when the response set one.
    public func login(username: String, password: String) async throws -> LoginResult {
        struct Body: Encodable {
            let username: String
            let password: String
        }
        let body = try encodeBody(Body(username: username, password: password))
        let request = try makeRequest(path: "api/v1/auth/login", method: "POST", body: body)
        let (auth, response) = try await send(
            request,
            as: AuthResponse.self,
            unauthorizedContext: .credentials
        )
        return LoginResult(auth: auth, deviceToken: Self.deviceToken(from: response))
    }

    /// `GET /api/v1/auth/me` -- the signed-in account and its profile.
    public func me() async throws -> User {
        let request = try makeRequest(path: "api/v1/auth/me")
        return try await send(request, as: User.self).value
    }

    /// `GET /api/v1/home` -- the complete home feed in one request. Ordering is
    /// server-owned (ADR-082); the client preserves it.
    public func home() async throws -> HomeResponse {
        let request = try makeRequest(path: "api/v1/home")
        return try await send(request, as: HomeResponse.self).value
    }

    /// `POST /api/v1/auth/logout` -- destroys the current session.
    public func logout() async throws {
        let request = try makeRequest(path: "api/v1/auth/logout", method: "POST")
        _ = try await perform(request)
    }

    /// `POST /api/v1/browse` -- one page of structured library entries for a
    /// compound query. Server ordering and viewer gating are preserved.
    public func browse(_ query: BrowseRequest) async throws -> PaginatedLibraryEntries {
        let body = try encodeBody(query)
        let request = try makeRequest(path: "api/v1/browse", method: "POST", body: body)
        return try await send(request, as: PaginatedLibraryEntries.self).value
    }

    /// `GET /api/v1/items/{id}` -- an item with its effective metadata.
    public func item(id: String) async throws -> MediaItem {
        let request = try makeRequest(path: "api/v1/items/\(pathComponent(id))")
        return try await send(request, as: MediaItem.self).value
    }

    /// `GET /api/v1/shows/{id}` -- a show with seasons and aggregated credits.
    public func show(id: String) async throws -> ShowDetail {
        let request = try makeRequest(path: "api/v1/shows/\(pathComponent(id))")
        return try await send(request, as: ShowDetail.self).value
    }

    /// `GET /api/v1/seasons/{id}` -- a season with its parent show and credits.
    public func season(id: String) async throws -> SeasonDetail {
        let request = try makeRequest(path: "api/v1/seasons/\(pathComponent(id))")
        return try await send(request, as: SeasonDetail.self).value
    }

    /// `GET /api/v1/seasons/{id}/items` -- one page of a season's episodes,
    /// ordered by episode number.
    public func seasonItems(
        id: String,
        offset: Int = 0,
        limit: Int = 20
    ) async throws -> PaginatedMediaItems {
        let queryItems = [
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        let request = try makeRequest(
            path: "api/v1/seasons/\(pathComponent(id))/items",
            queryItems: queryItems
        )
        return try await send(request, as: PaginatedMediaItems.self).value
    }

    /// `PUT`/`DELETE /api/v1/favorites/{itemId}` -- idempotent watchlist toggle.
    public func setFavorite(itemId: String, isFavorite: Bool) async throws {
        let request = try makeRequest(
            path: "api/v1/favorites/\(pathComponent(itemId))",
            method: isFavorite ? "PUT" : "DELETE"
        )
        _ = try await perform(request)
    }

    /// `GET /api/v1/items/{id}/technical-info` -- probe verdict and summary.
    public func technicalInfo(itemId: String) async throws -> TechnicalInfo {
        let request = try makeRequest(path: "api/v1/items/\(pathComponent(itemId))/technical-info")
        return try await send(request, as: TechnicalInfo.self).value
    }

    /// `GET /api/v1/items/{id}/playback-state` -- nil when no resume row exists.
    public func playbackState(itemId: String) async throws -> PlaybackState? {
        let request = try makeRequest(path: "api/v1/items/\(pathComponent(itemId))/playback-state")
        do {
            return try await send(request, as: PlaybackState.self).value
        } catch let error as MarinerError {
            if case let .server(status, _, _) = error, status == 404 {
                return nil
            }
            throw error
        }
    }

    /// `PUT /api/v1/items/{id}/playback-state` -- saves the resume position.
    /// Positions below the server's 5% floor return 204 (nil result).
    public func updatePlaybackState(
        itemId: String,
        positionSeconds: Double,
        durationSeconds: Double
    ) async throws -> PlaybackState? {
        let body = try encodeBody(
            PlaybackUpdateRequest(positionSeconds: positionSeconds, durationSeconds: durationSeconds)
        )
        let request = try makeRequest(
            path: "api/v1/items/\(pathComponent(itemId))/playback-state",
            method: "PUT",
            body: body
        )
        let (data, _) = try await perform(request)
        guard !data.isEmpty else { return nil }
        return try Self.decode(PlaybackState.self, from: data)
    }

    /// `GET /api/v1/items/{id}/hls` -- starts an adaptive transcode session.
    public func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        let start = String(
            format: "%.3f",
            locale: Locale(identifier: "en_US_POSIX"),
            max(0, startSeconds)
        )
        let query = [
            URLQueryItem(name: "start_seconds", value: start),
            URLQueryItem(name: "client_session_id", value: clientSessionId),
        ]
        let request = try makeRequest(
            path: "api/v1/items/\(pathComponent(itemId))/hls",
            queryItems: query
        )
        return try await send(request, as: HlsSession.self).value
    }

    /// `DELETE /api/v1/hls/{session_id}` -- releases the transcode slot.
    public func endHlsSession(sessionId: String, clientSessionId: String) async throws {
        let request = try makeRequest(
            path: "api/v1/hls/\(pathComponent(sessionId))",
            method: "DELETE",
            queryItems: [URLQueryItem(name: "client_session_id", value: clientSessionId)]
        )
        _ = try await perform(request)
    }

    /// The direct-play stream URL for an item. Media players add the bearer
    /// header from `mediaRequestHeaders()` themselves.
    public func streamURL(itemId: String) -> URL? {
        resolvedURL(path: "api/v1/items/\(pathComponent(itemId))/stream")
    }

    /// Resolves a server-relative API path (HLS playlists, artwork) to an
    /// absolute URL against the configured server.
    public func resolvedURL(forPath path: String) -> URL? {
        resolvedURL(path: path)
    }

    /// Headers for AVFoundation media requests. Only the session bearer token
    /// is needed; it is never attached to other hosts by `MarinerClient`.
    public func mediaRequestHeaders() -> [String: String] {
        guard let token = token?.trimmedNonEmpty else { return [:] }
        return ["Authorization": "Bearer \(token)"]
    }

    /// Authenticated GET for small server payloads such as the HLS master
    /// playlist poll before handing the URL to AVPlayer.
    public func fetchData(path: String) async throws -> Data {
        let request = try makeImageRequest(path: path)
        return try await perform(request).data
    }

    /// `GET /api/v1/theme/boot.js` -- server-resolved theme package for the
    /// current viewer, parsed from the render-blocking boot script.
    public func themeBoot() async throws -> ResolvedTheme {
        let data = try await fetchData(path: "api/v1/theme/boot.js")
        guard let script = String(data: data, encoding: .utf8) else {
            throw MarinerError.decoding("theme boot script encoding")
        }
        return try ResolvedTheme.parseBootScript(script)
    }

    /// `GET /api/v1/themes` -- the authenticated theme catalog.
    public func themes() async throws -> [ThemeSummary] {
        let request = try makeRequest(path: "api/v1/themes")
        return try await send(request, as: [ThemeSummary].self).value
    }

    /// `PUT /api/v1/me/theme` -- saves or clears the profile theme override.
    public func setTheme(themeId: String?) async throws -> UserProfile {
        let body = try encodeBody(UpdateThemeRequest(themeId: themeId))
        let request = try makeRequest(path: "api/v1/me/theme", method: "PUT", body: body)
        return try await send(request, as: UserProfile.self).value
    }

    private struct UpdateProfileBody: Encodable {
        let displayName: String
        let avatarKey: String?
    }

    private struct ChangePasswordBody: Encodable {
        let currentPassword: String
        let newPassword: String
    }

    private struct ChangePasswordResponse: Decodable {
        let status: String
    }

    /// `PUT /api/v1/me/profile` -- updates the viewer's display name while
    /// preserving the current avatar key.
    public func updateProfile(displayName: String, avatarKey: String?) async throws -> UserProfile {
        let body = try encodeBody(UpdateProfileBody(displayName: displayName, avatarKey: avatarKey))
        let request = try makeRequest(path: "api/v1/me/profile", method: "PUT", body: body)
        return try await send(request, as: UserProfile.self).value
    }

    /// `PUT /api/v1/me/password` -- changes the account password.
    public func changePassword(currentPassword: String, newPassword: String) async throws {
        let body = try encodeBody(
            ChangePasswordBody(currentPassword: currentPassword, newPassword: newPassword)
        )
        let request = try makeRequest(path: "api/v1/me/password", method: "PUT", body: body)
        _ = try await send(request, as: ChangePasswordResponse.self).value
    }

    /// `GET /api/v1/me/devices` -- the viewer's grouped client installations.
    public func devices() async throws -> [UserDevice] {
        let request = try makeRequest(path: "api/v1/me/devices")
        return try await send(request, as: [UserDevice].self).value
    }

    /// `POST /api/v1/me/devices/{id}/revoke` -- revokes the device sessions.
    public func revokeDevice(id: String) async throws {
        let request = try makeRequest(
            path: "api/v1/me/devices/\(pathComponent(id))/revoke",
            method: "POST"
        )
        _ = try await perform(request)
    }

    /// `GET /api/v1/smart-playlists` -- viewer's saved smart playlists.
    public func smartPlaylists() async throws -> [SmartPlaylist] {
        let request = try makeRequest(path: "api/v1/smart-playlists")
        return try await send(request, as: [SmartPlaylist].self).value
    }

    /// `GET /api/v1/smart-playlists/{id}/items` -- paginated playlist results.
    public func smartPlaylistItems(
        id: String,
        offset: Int = 0,
        limit: Int = 40
    ) async throws -> PaginatedLibraryEntries {
        let request = try makeRequest(
            path: "api/v1/smart-playlists/\(pathComponent(id))/items",
            queryItems: [
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
        )
        return try await send(request, as: PaginatedLibraryEntries.self).value
    }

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

    public func removeCollectionItem(collectionId: String, itemId: String) async throws {
        let request = try makeRequest(
            path: "api/v1/collections/\(pathComponent(collectionId))/items/\(pathComponent(itemId))",
            method: "DELETE"
        )
        _ = try await perform(request)
    }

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

    /// `GET /api/v1/items/{id}/subtitles` -- discoverable subtitle tracks.
    public func subtitles(itemId: String) async throws -> [SubtitleTrack] {
        let request = try makeRequest(path: "api/v1/items/\(pathComponent(itemId))/subtitles")
        return try await send(request, as: [SubtitleTrack].self).value
    }

    /// `GET /api/v1/items/{id}/subtitles/{track_id}` -- WebVTT text for a
    /// servable text subtitle track.
    public func subtitleVTT(itemId: String, trackId: String) async throws -> String {
        let data = try await fetchData(
            path: "api/v1/items/\(pathComponent(itemId))/subtitles/\(pathComponent(trackId))"
        )
        guard let text = String(data: data, encoding: .utf8) else {
            throw MarinerError.decoding("subtitle vtt encoding")
        }
        return text
    }

    /// `GET /api/v1/items/{id}/markers` -- chapters, intro and credits markers.
    public func markers(itemId: String) async throws -> MarkersResponse {
        let request = try makeRequest(path: "api/v1/items/\(pathComponent(itemId))/markers")
        return try await send(request, as: MarkersResponse.self).value
    }

    /// `GET /api/v1/items/{id}/trickplay` -- nil when not generated (404) or
    /// when trickplay is not configured (503).
    public func trickplayManifest(itemId: String) async throws -> TrickplayManifest? {
        let request = try makeRequest(path: "api/v1/items/\(pathComponent(itemId))/trickplay")
        do {
            return try await send(request, as: TrickplayManifest.self).value
        } catch let error as MarinerError {
            if case let .server(status, _, _) = error, status == 404 || status == 503 {
                return nil
            }
            throw error
        }
    }

    /// `GET /api/v1/items/{id}/next-up` -- nil when there is no next episode
    /// (204) or the item is not an episode.
    public func nextUp(itemId: String) async throws -> MediaItem? {
        let request = try makeRequest(path: "api/v1/items/\(pathComponent(itemId))/next-up")
        let (data, _) = try await perform(request)
        guard !data.isEmpty else { return nil }
        return try Self.decode(MediaItem.self, from: data)
    }

    /// Fetches the trickplay sprite sheet bytes through the authenticated
    /// artwork path.
    public func trickplaySpriteData(path: String) async throws -> Data {
        try await fetchImageData(path: path)
    }

    /// `GET /api/v1/locale/boot.js` -- server default, device
    /// `Accept-Language`, and profile language override for locale resolution.
    public func localeBoot() async throws -> LocaleBootPayload {
        let data = try await fetchData(path: "api/v1/locale/boot.js")
        guard let script = String(data: data, encoding: .utf8) else {
            throw MarinerError.decoding("locale boot script encoding")
        }
        return try LocaleBootPayload.parseBootScript(script)
    }

    /// `GET /api/v1/me/preferences` -- every registered profile preference.
    public func preferences() async throws -> PreferencesResponse {
        let request = try makeRequest(path: "api/v1/me/preferences")
        return try await send(request, as: PreferencesResponse.self).value
    }

    /// `PUT /api/v1/me/preferences/{key}` -- validates and stores a preference.
    public func setPreference(key: String, value: JSONValue) async throws -> PreferenceAppliedResponse {
        let body = try encodeBody(UpdatePreferenceRequest(value: value))
        let request = try makeRequest(
            path: "api/v1/me/preferences/\(pathComponent(key))",
            method: "PUT",
            body: body
        )
        return try await send(request, as: PreferenceAppliedResponse.self).value
    }

    /// `DELETE /api/v1/me/preferences/{key}` -- resets to the default value.
    public func deletePreference(key: String) async throws {
        let request = try makeRequest(
            path: "api/v1/me/preferences/\(pathComponent(key))",
            method: "DELETE"
        )
        _ = try await perform(request)
    }

    /// Fetches an authenticated artwork or image byte payload. Relative paths
    /// (the DTOs rewrite artwork URLs to local `/api/v1/...` routes) resolve
    /// against the server base URL. Absolute URLs on another host are fetched
    /// without credentials so the session token never leaves the server.
    public func fetchImageData(path: String) async throws -> Data {
        try await fetchData(path: path)
    }

    // MARK: - Transport

    private func encodeBody<Body: Encodable>(_ body: Body) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        do {
            return try encoder.encode(body)
        } catch {
            throw MarinerError.encoding
        }
    }

    /// Percent-encodes one path segment without letting a slash alter the path.
    private func pathComponent(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func makeRequest(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        body: Data? = nil
    ) throws -> URLRequest {
        guard let url = resolvedURL(path: path, queryItems: queryItems) else {
            throw MarinerError.invalidServerAddress
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if shouldAuthenticate(url) {
            if let token = token?.trimmedNonEmpty {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            if let deviceToken = deviceToken?.trimmedNonEmpty {
                request.setValue(deviceToken, forHTTPHeaderField: "X-Mariner-Device")
            }
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func makeImageRequest(path: String) throws -> URLRequest {
        guard let url = resolvedURL(path: path) else {
            throw MarinerError.invalidServerAddress
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if shouldAuthenticate(url), let token = token?.trimmedNonEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func resolvedURL(path: String, queryItems: [URLQueryItem] = []) -> URL? {
        // Absolute URL from the server (for example a hotlinked headshot).
        if let absolute = URL(string: path),
           let scheme = absolute.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           absolute.host != nil {
            return absolute
        }

        let base = baseURL.absoluteString.hasSuffix("/")
            ? baseURL
            : URL(string: baseURL.absoluteString + "/") ?? baseURL
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard let url = URL(string: relative, relativeTo: base)?.absoluteURL else {
            return nil
        }
        guard !queryItems.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        components.queryItems = queryItems
        return components.url
    }

    private func shouldAuthenticate(_ url: URL) -> Bool {
        url.host == baseURL.host
    }

    private func send<T: Decodable>(
        _ request: URLRequest,
        as type: T.Type,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (value: T, response: HTTPURLResponse) {
        let (data, response) = try await perform(request, unauthorizedContext: unauthorizedContext)
        let value = try Self.decode(type, from: data)
        return (value, response)
    }

    private func perform(
        _ request: URLRequest,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw MarinerError.transport(Self.message(for: error))
        } catch {
            throw MarinerError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw MarinerError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.mapError(
                data: data,
                response: http,
                unauthorizedContext: unauthorizedContext
            )
        }
        return (data, http)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw MarinerError.decoding(String(describing: error))
        }
    }

    private static func mapError(
        data: Data,
        response: HTTPURLResponse,
        unauthorizedContext: UnauthorizedContext
    ) -> MarinerError {
        let status = response.statusCode
        if status == 401 {
            switch unauthorizedContext {
            case .session:
                return .unauthorized
            case .credentials:
                let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
                return .server(
                    status: status,
                    code: body?.code,
                    message: body?.message.trimmedNonEmpty
                        ?? AppLanguage.strings.errors.invalidCredentialsFallback
                )
            }
        }
        if status == 429 {
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            return .rateLimited(retryAfterSeconds: retryAfter)
        }
        let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
        let message = body?.message.trimmedNonEmpty
            ?? AppLanguage.strings.requestFailed(status: status)
        return .server(status: status, code: body?.code, message: message)
    }

    private static func message(for error: URLError) -> String {
        let errors = AppLanguage.strings.errors
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost:
            return errors.transportOffline
        case .timedOut:
            return errors.transportTimeout
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return errors.transportConnect
        case .secureConnectionFailed:
            return errors.tlsHint
        case .cancelled:
            return errors.cancelled
        default:
            return error.localizedDescription
        }
    }

    /// Extracts the `mariner_device` value from the login response cookies.
    private static func deviceToken(from response: HTTPURLResponse) -> String? {
        var headers: [String] = []
        for (key, value) in response.allHeaderFields {
            guard let key = key as? String,
                  key.caseInsensitiveCompare("Set-Cookie") == .orderedSame
            else { continue }
            headers.append(String(describing: value))
        }
        if let combined = response.value(forHTTPHeaderField: "Set-Cookie") {
            headers.append(combined)
        }

        let prefix = "mariner_device="
        for header in headers {
            for cookie in header.split(separator: ",") {
                for segment in cookie.split(separator: ";") {
                    let trimmed = segment.trimmingCharacters(in: .whitespaces)
                    guard trimmed.hasPrefix(prefix) else { continue }
                    let value = String(trimmed.dropFirst(prefix.count))
                    if !value.isEmpty { return value }
                }
            }
        }
        return nil
    }
}

extension URLSession {
    /// Session configuration for Mariner: ephemeral cookies (the app sends
    /// bearer tokens instead of relying on cookie storage), a shared URLCache
    /// for artwork, and a 30-second request timeout.
    public static func mariner() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = URLCache(
            memoryCapacity: 64 * 1024 * 1024,
            diskCapacity: 256 * 1024 * 1024,
            directory: nil
        )
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }
}
