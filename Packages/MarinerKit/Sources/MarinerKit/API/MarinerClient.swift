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
    /// Opaque identity shared by value copies, rotated on authentication.
    public let cacheNamespace = UUID()
    private let scope: ServerScope?
    public let token: String?
    public let deviceToken: String?
    public let userAgent: String
    public let retryPolicy: RetryPolicy
    let session: URLSession

    /// A 401 means different things depending on the endpoint: rejected
    /// credentials on login, an expired/invalid session everywhere else.
    enum UnauthorizedContext {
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
        userAgent: String = MarinerClient.defaultUserAgent,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) {
        self.baseURL = baseURL
        self.scope = ServerScope(baseURL)
        self.token = token
        self.deviceToken = deviceToken
        self.session = session
        self.userAgent = userAgent
        self.retryPolicy = retryPolicy
    }

    /// A copy of this client carrying freshly issued credentials.
    public func authenticated(token: String, deviceToken: String?) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: token,
            deviceToken: deviceToken,
            session: session,
            userAgent: userAgent,
            retryPolicy: retryPolicy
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
    /// server-owned (ADR-082); the client preserves it.
    public func home() async throws -> HomeResponse {
        let request = try makeRequest(endpoint: .home)
        return try await send(request, as: HomeResponse.self).value
    }

    /// `POST /api/v1/auth/logout` -- destroys the current session.
    public func logout() async throws {
        let request = try makeRequest(endpoint: .logout)
        _ = try await perform(request)
    }

    /// `POST /api/v1/browse` -- one page of structured library entries for a
    /// compound query. Server ordering and viewer gating are preserved.
    public func browse(_ query: BrowseRequest) async throws -> PaginatedLibraryEntries {
        let body = try encodeBody(query)
        let request = try makeRequest(endpoint: .browse, body: body)
        return try await send(request, as: PaginatedLibraryEntries.self).value
    }

    /// `GET /api/v1/items/{id}` -- an item with its effective metadata.
    public func item(id: String) async throws -> MediaItem {
        let request = try makeRequest(endpoint: .item(id: id))
        return try await send(request, as: MediaItem.self).value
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

    /// The direct-play stream URL for an item.
    public func streamURL(itemId: String) -> URL? {
        resolvedURL(path: MarinerEndpoint.stream(itemId: itemId).path)
    }

    /// Resolves a server-relative API path (HLS playlists, artwork) to an
    /// absolute URL against the configured server.
    public func resolvedURL(forPath path: String) -> URL? {
        resolvedURL(path: path)
    }

    /// Compatibility for callers that already verified the destination.
    /// Use `mediaRequest(for:)` for server-provided URLs.
    public func mediaRequestHeaders() -> [String: String] {
        guard scope != nil, let token = token?.trimmedNonEmpty else { return [:] }
        return ["Authorization": "Bearer \(token)"]
    }

    public func mediaRequest(for url: URL) -> PlaybackMediaRequest {
        PlaybackMediaRequest(url: url, headers: shouldAuthenticate(url) ? mediaRequestHeaders() : [:])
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
        let data = try await fetchData(path: MarinerEndpoint.themeBoot.path)
        guard let script = String(data: data, encoding: .utf8) else {
            throw MarinerError.decoding("theme boot script encoding")
        }
        return try ResolvedTheme.parseBootScript(script)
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

    /// `GET /api/v1/downloads/{id}/file` -- stream a ready copy to disk.
    public func downloadFile(downloadId: String, to destination: URL) async throws {
        let file = try await stageDownload(downloadId: downloadId)
        defer { Self.removeTemporaryDownloadFile(at: file) }
        try Task.checkCancellation()
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: file)
        } else {
            try manager.moveItem(at: file, to: destination)
        }
    }

    /// Only the repository can publish a staged response to the account catalogue.
    func stageDownload(downloadId: String) async throws -> URL {
        let request = try makeRequest(endpoint: .downloadFile(downloadId: downloadId))
        let transfer = longLivedSession()
        defer { transfer.finishTasksAndInvalidate() }
        let tempURL: URL
        let response: URLResponse
        do {
            (tempURL, response) = try await transfer.download(for: request)
        } catch let error as URLError {
            throw MarinerError.transport(Self.message(for: error))
        } catch {
            throw MarinerError.invalidResponse
        }
        var accepted = false
        defer { if !accepted { Self.removeTemporaryDownloadFile(at: tempURL) } }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw MarinerError.invalidResponse }
        guard http.statusCode == 200 else {
            let handle = try? FileHandle(forReadingFrom: tempURL)
            defer { try? handle?.close() }
            let body = try? handle?.read(upToCount: 64 * 1024)
            throw Self.mapError(data: body ?? Data(), response: http, unauthorizedContext: .session)
        }
        let size = try tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, http.expectedContentLength < 0 || http.expectedContentLength == Int64(size),
              http.mimeType != "text/html", http.mimeType != "application/json"
        else { throw MarinerError.invalidResponse }
        accepted = true
        return tempURL
    }

    static func removeTemporaryDownloadFile(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            MarinerLog.network.error("Temporary download file cleanup failed")
        }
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
            if case let .server(status, _, _) = error, status == 404 || status == 503 {
                return nil
            }
            throw error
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
        try await fetchImageData(path: path)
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
        try await fetchData(path: path)
    }

    // MARK: - Transport

    /// Downloads and room streams can outlive the REST resource deadline.
    /// Keep the short idle timeout for stalled connections.
    func longLivedSession() -> URLSession {
        let configuration = session.configuration
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(
            configuration: configuration,
            delegate: MarinerRedirectPolicy(scope: scope),
            delegateQueue: nil
        )
    }

    private func uncachedRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return request
    }

    func encodeBody<Body: Encodable>(_ body: Body) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        do {
            return try encoder.encode(body)
        } catch {
            throw MarinerError.encoding
        }
    }

    /// Percent-encodes one path segment without letting a slash alter the path.
    func pathComponent(_ value: String) -> String {
        MarinerEndpoint.component(value)
    }

    func makeRequest(
        endpoint: MarinerEndpoint,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil
    ) throws -> URLRequest {
        try makeRequest(
            path: endpoint.path,
            method: endpoint.method,
            queryItems: queryItems,
            body: body
        )
    }

    func makeRequest(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        body: Data? = nil
    ) throws -> URLRequest {
        guard let url = resolvedURL(path: path, queryItems: queryItems),
              shouldAuthenticate(url) else {
            throw MarinerError.invalidServerAddress
        }
        var request = uncachedRequest(url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let token = token?.trimmedNonEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let deviceToken = deviceToken?.trimmedNonEmpty {
            request.setValue(deviceToken, forHTTPHeaderField: "X-Mariner-Device")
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
        var request = uncachedRequest(url)
        request.httpMethod = "GET"
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if shouldAuthenticate(url), let token = token?.trimmedNonEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func resolvedURL(path: String, queryItems: [URLQueryItem] = []) -> URL? {
        guard scope != nil, !path.hasPrefix("//"),
              let reference = URLComponents(string: path),
              ServerScope.safePath(reference.percentEncodedPath)
        else { return nil }
        if reference.scheme != nil {
            guard let absolute = reference.url, ServerScope.isWebURL(absolute) else { return nil }
            return absolute
        }

        let base = baseURL.absoluteString.hasSuffix("/")
            ? baseURL
            : URL(string: baseURL.absoluteString + "/") ?? baseURL
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard let url = URL(string: relative, relativeTo: base)?.absoluteURL,
              shouldAuthenticate(url) else {
            return nil
        }
        guard !queryItems.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        components.queryItems = queryItems
        return components.url
    }

    private func shouldAuthenticate(_ url: URL) -> Bool {
        scope?.contains(url) == true
    }

    static func effectivePort(of url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    func send<T: Decodable>(
        _ request: URLRequest,
        as type: T.Type,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (value: T, response: HTTPURLResponse) {
        let (data, response) = try await perform(request, unauthorizedContext: unauthorizedContext)
        let value = try Self.decode(type, from: data)
        return (value, response)
    }

    func perform(
        _ request: URLRequest,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(
                    for: request, delegate: MarinerRedirectPolicy(scope: scope)
                )
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                if Self.canRetry(request: request, policy: retryPolicy, attempt: attempt),
                   Self.isRetryableTransport(error) {
                    try await waitBeforeRetry(attempt: attempt)
                    attempt += 1
                    continue
                }
                throw MarinerError.transport(Self.message(for: error))
            } catch {
                throw MarinerError.transport(error.localizedDescription)
            }

            guard let http = response as? HTTPURLResponse else {
                throw MarinerError.invalidResponse
            }
            if (200..<300).contains(http.statusCode) {
                return (data, http)
            }
            if Self.canRetry(request: request, policy: retryPolicy, attempt: attempt),
               Self.isRetryableStatus(http.statusCode) {
                try await waitBeforeRetry(attempt: attempt)
                attempt += 1
                continue
            }
            throw Self.mapError(
                data: data,
                response: http,
                unauthorizedContext: unauthorizedContext
            )
        }
    }

    private static func canRetry(request: URLRequest, policy: RetryPolicy, attempt: Int) -> Bool {
        let method = (request.httpMethod ?? "GET").uppercased()
        return method == "GET" && attempt < policy.maxAttempts
    }

    private static func isRetryableTransport(_ error: URLError) -> Bool {
        error.code == .timedOut || error.code == .networkConnectionLost
    }

    private static func isRetryableStatus(_ status: Int) -> Bool {
        status == 408 || status == 500 || status == 502 || status == 503 || status == 504
    }

    func waitBeforeRetry(attempt: Int) async throws {
        let delay = retryPolicy.baseDelayMilliseconds * (1 << max(0, attempt - 1))
        guard delay > 0 else { return }
        try await Task.sleep(for: .milliseconds(delay))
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
                // Best-effort error body decode; non-JSON bodies use the fallback text.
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
        // Best-effort error body decode; non-JSON bodies use the status fallback.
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
        var cookieHeaders: [String] = []
        for (key, value) in response.allHeaderFields {
            guard let key = key as? String,
                  key.caseInsensitiveCompare("Set-Cookie") == .orderedSame
            else { continue }
            cookieHeaders.append(String(describing: value))
        }
        if let combined = response.value(forHTTPHeaderField: "Set-Cookie") {
            cookieHeaders.append(combined)
        }
        guard let url = response.url, !cookieHeaders.isEmpty else { return nil }
        for header in cookieHeaders {
            let cookies = HTTPCookie.cookies(
                withResponseHeaderFields: ["Set-Cookie": header],
                for: url
            )
            if let value = cookies.first(where: { $0.name == "mariner_device" })?.value,
               !value.isEmpty {
                return value
            }
        }
        return nil
    }
}

extension URLSession {
    /// Authenticated URLs can return different bytes for each viewer.
    /// Only the session-namespaced artwork loader may cache those images.
    public static func mariner() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSession(
            configuration: configuration,
            delegate: MarinerRedirectPolicy(),
            delegateQueue: nil
        )
    }
}
