import Foundation

/// Thin async/await client for the Mariner REST API.
///
/// Native clients authenticate with `Authorization: Bearer <token>` (the
/// preferred credential in the server's OpenAPI description) and group their
/// sessions under one device with the `X-Mariner-Device` header. The server
/// token set is small and focused on the app's milestone; new endpoints are
/// added here as typed methods with models mirroring `openapi/spec.json`.
public struct MarinerClient: Sendable {
    /// The server's artwork cache rejects origin bodies over 10 MiB. Native
    /// transfers enforce the same ceiling while streaming instead of buffering
    /// an unbounded response first.
    public static let maxArtworkBytes = MarinerResponseLimitPolicy.artworkBytes
    /// Trickplay sheets are generated locally by the server and have no origin
    /// 10 MiB cap; a long title's sheet can be larger. Keep a separate bounded
    /// ceiling for that endpoint.
    public static let maxSpriteBytes = MarinerResponseLimitPolicy.spriteBytes

    public let baseURL: URL
    /// Opaque identity shared by value copies, rotated on authentication.
    public let cacheNamespace: UUID
    let scope: ServerScope?
    public let token: String?
    public let deviceToken: String?
    public let userAgent: String
    /// Explicit device language list for server-side metadata localization and
    /// locale boot resolution when no profile language override is stored.
    public let acceptLanguage: String
    public let retryPolicy: RetryPolicy
    let session: URLSession
    let boundedTransport: MarinerBoundedTransport
    let responseTemporaryDirectory: URL
    let legacyDecodeGate: MarinerLegacyDecodeGate

    public static var defaultUserAgent: String {
        userAgent(version: "0.1")
    }

    /// Builds the platform user-agent string with an explicit client version.
    /// App targets pass the bundle's marketing version so the header follows
    /// releases while the package default stays stable for previews and tests.
    public static func userAgent(version: String) -> String {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? "0.1" : trimmed
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        #if os(iOS)
        return "Mariner-iOS/\(resolved) (iPhone; iOS \(os))"
        #elseif os(tvOS)
        return "Mariner-tvOS/\(resolved) (Apple TV; tvOS \(os))"
        #elseif os(macOS)
        return "Mariner-macOS/\(resolved) (Macintosh; macOS \(os))"
        #else
        return "Mariner/\(resolved)"
        #endif
    }

    public init(
        baseURL: URL,
        token: String? = nil,
        deviceToken: String? = nil,
        session: URLSession = .mariner(),
        userAgent: String = MarinerClient.defaultUserAgent,
        acceptLanguage: String = Locale.preferredLanguages.joined(separator: ", "),
        retryPolicy: RetryPolicy = RetryPolicy()
    ) {
        self.init(
            baseURL: baseURL,
            token: token,
            deviceToken: deviceToken,
            session: session,
            userAgent: userAgent,
            acceptLanguage: acceptLanguage,
            retryPolicy: retryPolicy,
            responseTemporaryDirectory: MarinerResponseSpool.defaultDirectory,
            legacyDecodeGate: MarinerLegacyDecodeGate.shared
        )
    }

    init(
        baseURL: URL,
        token: String? = nil,
        deviceToken: String? = nil,
        session: URLSession = .mariner(),
        userAgent: String = MarinerClient.defaultUserAgent,
        acceptLanguage: String = Locale.preferredLanguages.joined(separator: ", "),
        retryPolicy: RetryPolicy = RetryPolicy(),
        responseTemporaryDirectory: URL,
        legacyDecodeGate: MarinerLegacyDecodeGate = MarinerLegacyDecodeGate.shared,
        cacheNamespace: UUID = UUID()
    ) {
        let scope = ServerScope(baseURL)
        self.baseURL = baseURL
        self.cacheNamespace = cacheNamespace
        self.scope = scope
        self.token = token
        self.deviceToken = deviceToken
        self.session = session
        self.userAgent = userAgent
        self.acceptLanguage = acceptLanguage
        self.retryPolicy = retryPolicy
        self.responseTemporaryDirectory = responseTemporaryDirectory
        self.legacyDecodeGate = legacyDecodeGate
        boundedTransport = MarinerBoundedTransport(
            configuration: session.configuration,
            scope: scope,
            temporaryDirectory: responseTemporaryDirectory
        )
    }

    /// A copy with one call site's retry policy while preserving the account
    /// namespace and transport configuration. Callers that own their own
    /// bounded retry schedule use this to avoid nested GET retries.
    func withRetryPolicy(_ retryPolicy: RetryPolicy) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: token,
            deviceToken: deviceToken,
            session: session,
            userAgent: userAgent,
            acceptLanguage: acceptLanguage,
            retryPolicy: retryPolicy,
            responseTemporaryDirectory: responseTemporaryDirectory,
            legacyDecodeGate: legacyDecodeGate,
            cacheNamespace: cacheNamespace
        )
    }

    /// A copy of this client carrying freshly issued credentials.
    public func authenticated(token: String, deviceToken: String?) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: token,
            deviceToken: deviceToken,
            session: session,
            userAgent: userAgent,
            acceptLanguage: acceptLanguage,
            retryPolicy: retryPolicy,
            responseTemporaryDirectory: responseTemporaryDirectory,
            legacyDecodeGate: legacyDecodeGate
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
        let request = try makeRequest(endpoint: .login, body: body)
        let (auth, response) = try await send(
            request,
            as: AuthResponse.self,
            unauthorizedContext: .credentials
        )
        return LoginResult(auth: auth, deviceToken: Self.deviceToken(from: response))
    }

    /// `GET /api/v1/auth/me` -- the signed-in account and its profile.
    public func me() async throws -> User {
        let request = try makeRequest(endpoint: .me)
        return try await send(request, as: User.self).value
    }

    /// `GET /api/v1/home` -- the complete home feed in one request. Ordering is
    /// server-owned (ADR-082); the client preserves it. Common bodies stay in
    /// memory; larger successful legacy bodies spill to a protected temporary
    /// file and map for full-fidelity decoding, preserving embedded seasons.
    public func home() async throws -> HomeResponse {
        let request = try makeRequest(endpoint: .home)
        return try await send(
            request,
            as: HomeResponse.self,
            maxBytes: MarinerResponseLimitPolicy.legacyDetailBytes,
            spillThreshold: MarinerResponseLimitPolicy.ordinaryBytes
        ).value
    }

    /// `POST /api/v1/auth/logout` -- destroys the current session.
    public func logout() async throws {
        let request = try makeRequest(endpoint: .logout)
        _ = try await perform(request)
    }

    /// `POST /api/v1/browse` -- one page of structured library entries for a
    /// compound query. Server ordering and viewer gating are preserved. Common
    /// bodies stay in memory; larger successful legacy bodies spill to a
    /// protected temporary file and map for full-fidelity decoding, preserving
    /// embedded seasons.
    public func browse(_ query: BrowseRequest) async throws -> PaginatedLibraryEntries {
        let body = try encodeBody(query)
        let request = try makeRequest(endpoint: .browse, body: body)
        return try await send(
            request,
            as: PaginatedLibraryEntries.self,
            maxBytes: MarinerResponseLimitPolicy.legacyDetailBytes,
            spillThreshold: MarinerResponseLimitPolicy.ordinaryBytes
        ).value
    }

    /// `GET /api/v1/items/{id}` -- an item with its effective metadata.
    public func item(id: String) async throws -> MediaItem {
        let request = try makeRequest(endpoint: .item(id: id))
        return try await send(request, as: MediaItem.self).value
    }

    /// `GET /api/v1/shows` -- shows ordered by title, optionally scoped to one
    /// library and capped server-side.
    public func shows(libraryId: String? = nil, limit: Int? = nil) async throws -> [Show] {
        var queryItems: [URLQueryItem] = []
        if let libraryId = libraryId?.trimmedNonEmpty {
            queryItems.append(URLQueryItem(name: "library_id", value: libraryId))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let request = try makeRequest(endpoint: .shows, queryItems: queryItems)
        return try await send(request, as: [Show].self).value
    }

    /// `GET /api/v1/shows/{id}` -- a show with seasons and aggregated credits.
    public func show(id: String) async throws -> ShowDetail {
        let request = try makeRequest(endpoint: .show(id: id))
        return try await send(request, as: ShowDetail.self).value
    }

    /// `GET /api/v1/seasons/{id}` -- a season with its parent show and credits.
    public func season(id: String) async throws -> SeasonDetail {
        let request = try makeRequest(endpoint: .season(id: id))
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
            endpoint: .seasonItems(id: id),
            queryItems: queryItems
        )
        return try await send(request, as: PaginatedMediaItems.self).value
    }

    /// `PUT`/`DELETE /api/v1/favorites/{itemId}` -- idempotent watchlist toggle.
    public func setFavorite(itemId: String, isFavorite: Bool) async throws {
        let request = try makeRequest(
            endpoint: .setFavorite(itemId: itemId, isFavorite: isFavorite)
        )
        _ = try await perform(request)
    }

    /// `GET /api/v1/items/{id}/technical-info` -- probe verdict and summary.
    public func technicalInfo(itemId: String) async throws -> TechnicalInfo {
        let request = try makeRequest(endpoint: .technicalInfo(itemId: itemId))
        return try await send(request, as: TechnicalInfo.self).value
    }

    /// `GET /api/v1/items/{id}/playback-state` -- nil when no resume row exists.
    public func playbackState(itemId: String) async throws -> PlaybackState? {
        let request = try makeRequest(endpoint: .playbackState(itemId: itemId))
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
            endpoint: .updatePlaybackState(itemId: itemId),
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
        try await startHlsSession(
            itemId: itemId,
            startSeconds: startSeconds,
            clientSessionId: clientSessionId,
            subtitleTrackId: nil
        )
    }

    /// `GET /api/v1/items/{id}/hls` -- starts an adaptive transcode session,
    /// optionally requesting that one verified embedded bitmap subtitle track
    /// be burned into the transcoded video. The session response does not
    /// acknowledge burn-in, so callers must treat it as a request only.
    public func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String,
        subtitleTrackId: String?
    ) async throws -> HlsSession {
        try await startHlsSession(
            itemId: itemId,
            startSeconds: startSeconds,
            clientSessionId: clientSessionId,
            subtitleTrackId: subtitleTrackId,
            hdr: false
        )
    }

    /// `GET /api/v1/items/{id}/hls` with the optional server 0.4.0 HDR/10-bit
    /// opt-in. Omitted/false keeps the SDR tone-mapped default and sends no
    /// extra query parameter, so servers before 0.4.0 see the original request.
    public func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String,
        subtitleTrackId: String?,
        hdr: Bool
    ) async throws -> HlsSession {
        let start = String(
            format: "%.3f",
            locale: Locale(identifier: "en_US_POSIX"),
            max(0, startSeconds)
        )
        var query = [
            URLQueryItem(name: "start_seconds", value: start),
            URLQueryItem(name: "client_session_id", value: clientSessionId),
        ]
        if let trackId = subtitleTrackId?.trimmedNonEmpty {
            query.append(URLQueryItem(name: "subtitle_track_id", value: trackId))
        }
        if hdr {
            query.append(URLQueryItem(name: "hdr", value: "true"))
        }
        let request = try makeRequest(
            endpoint: .startHlsSession(itemId: itemId),
            queryItems: query
        )
        return try await send(request, as: HlsSession.self).value
    }

    /// `DELETE /api/v1/hls/{session_id}` -- releases the transcode slot.
    public func endHlsSession(sessionId: String, clientSessionId: String) async throws {
        let request = try makeRequest(
            endpoint: .endHlsSession(sessionId: sessionId),
            queryItems: [URLQueryItem(name: "client_session_id", value: clientSessionId)]
        )
        _ = try await perform(request)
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
        try await themeBootPayload().theme
    }

    /// `GET /api/v1/theme/boot.js` -- resolved package plus the theming
    /// engine flag carried by the boot script.
    public func themeBootPayload() async throws -> ThemeBootPayload {
        let data = try await fetchData(path: MarinerEndpoint.themeBoot.path)
        guard let script = String(data: data, encoding: .utf8) else {
            throw MarinerError.decoding("theme boot script encoding")
        }
        return try ThemeBootPayload.parse(script)
    }

    /// `GET /api/v1/themes` -- the authenticated theme catalog.
    public func themes() async throws -> [ThemeSummary] {
        let request = try makeRequest(endpoint: .themes)
        return try await send(request, as: [ThemeSummary].self).value
    }

    /// `PUT /api/v1/me/theme` -- saves or clears the profile theme override.
    public func setTheme(themeId: String?) async throws -> UserProfile {
        let body = try encodeBody(UpdateThemeRequest(themeId: themeId))
        let request = try makeRequest(endpoint: .setTheme, body: body)
        return try await send(request, as: UserProfile.self).value
    }

    /// `GET /api/v1/items/{id}/subtitles` -- discoverable subtitle tracks.
    public func subtitles(itemId: String) async throws -> [SubtitleTrack] {
        let request = try makeRequest(endpoint: .subtitles(itemId: itemId))
        return try await send(request, as: [SubtitleTrack].self).value
    }

    /// `GET /api/v1/items/{id}/subtitles/{track_id}` -- WebVTT text for a
    /// servable text subtitle track.
    public func subtitleVTT(itemId: String, trackId: String) async throws -> String {
        let data = try await fetchData(
            path: MarinerEndpoint.subtitle(itemId: itemId, trackId: trackId).path
        )
        guard let text = String(data: data, encoding: .utf8) else {
            throw MarinerError.decoding("subtitle vtt encoding")
        }
        return text
    }

    /// `GET /api/v1/items/{id}/markers` -- chapters, intro and credits markers.
    public func markers(itemId: String) async throws -> MarkersResponse {
        let request = try makeRequest(endpoint: .markers(itemId: itemId))
        return try await send(request, as: MarkersResponse.self).value
    }

    /// `GET /api/v1/items/{id}/trickplay` -- nil when not generated (404) or
    /// when trickplay is not configured (503).
    public func trickplayManifest(itemId: String) async throws -> TrickplayManifest? {
        let request = try makeRequest(endpoint: .trickplayManifest(itemId: itemId))
        do {
            return try await send(request, as: TrickplayManifest.self).value
        } catch let error as MarinerError {
            switch error {
            case let .server(status, _, _) where status == 404:
                return nil
            case .unavailable:
                return nil
            default:
                throw error
            }
        }
    }

    /// `GET /api/v1/items/{id}/next-up` -- nil when there is no next episode
    /// (204) or the item is not an episode.
    public func nextUp(itemId: String) async throws -> MediaItem? {
        let request = try makeRequest(endpoint: .nextUp(itemId: itemId))
        let (data, _) = try await perform(request)
        guard !data.isEmpty else { return nil }
        return try Self.decode(MediaItem.self, from: data)
    }

    /// Fetches the trickplay sprite sheet bytes through the authenticated
    /// artwork path.
    public func trickplaySpriteData(path: String) async throws -> Data {
        try await fetchImageData(path: path, maxBytes: Self.maxSpriteBytes)
    }

    /// `GET /api/v1/locale/boot.js` -- server default, device
    /// `Accept-Language`, and profile language override for locale resolution.
    public func localeBoot() async throws -> LocaleBootPayload {
        let data = try await fetchData(path: MarinerEndpoint.localeBoot.path)
        guard let script = String(data: data, encoding: .utf8) else {
            throw MarinerError.decoding("locale boot script encoding")
        }
        return try LocaleBootPayload.parseBootScript(script)
    }

    /// `GET /api/v1/me/preferences` -- every registered profile preference.
    public func preferences() async throws -> PreferencesResponse {
        let request = try makeRequest(endpoint: .preferences)
        return try await send(request, as: PreferencesResponse.self).value
    }

    /// `PUT /api/v1/me/preferences/{key}` -- validates and stores a preference.
    public func setPreference(key: String, value: JSONValue) async throws -> PreferenceAppliedResponse {
        let body = try encodeBody(UpdatePreferenceRequest(value: value))
        let request = try makeRequest(
            endpoint: .setPreference(key: key),
            body: body
        )
        return try await send(request, as: PreferenceAppliedResponse.self).value
    }

    /// `DELETE /api/v1/me/preferences/{key}` -- resets to the default value.
    public func deletePreference(key: String) async throws {
        let request = try makeRequest(endpoint: .deletePreference(key: key))
        _ = try await perform(request)
    }

    /// Fetches an authenticated artwork or image byte payload. Relative paths
    /// (the DTOs rewrite artwork URLs to local `/api/v1/...` routes) resolve
    /// against the server base URL. Absolute URLs on another host are fetched
    /// without credentials so the session token never leaves the server.
    public func fetchImageData(path: String) async throws -> Data {
        try await fetchImageData(path: path, maxBytes: Self.maxArtworkBytes)
    }

    /// Fetches image bytes with a streaming byte ceiling. A transfer that would
    /// exceed `maxBytes` is cancelled instead of being buffered without bound.
    func fetchImageData(path: String, maxBytes: Int) async throws -> Data {
        guard maxBytes > 0 else { throw MarinerError.invalidResponse }
        let request = try makeImageRequest(path: path)
        return try await perform(request, maxBytes: maxBytes).data
    }
}
