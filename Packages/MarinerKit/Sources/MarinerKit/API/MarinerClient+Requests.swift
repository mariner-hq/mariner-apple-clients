import Foundation

extension MarinerClient {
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

    private func uncachedRequest(_ url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let language = acceptLanguage.trimmedNonEmpty {
            request.setValue(language, forHTTPHeaderField: "Accept-Language")
        }
        if shouldAuthenticate(url), let token = token?.trimmedNonEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func encodeBody<Body: Encodable>(_ body: Body) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(body)
        } catch {
            throw MarinerError.encoding
        }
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
        var request = uncachedRequest(url, accept: "application/json")
        request.httpMethod = method
        if let deviceToken = deviceToken?.trimmedNonEmpty {
            request.setValue(deviceToken, forHTTPHeaderField: "X-Mariner-Device")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    func makeImageRequest(path: String) throws -> URLRequest {
        guard let url = resolvedURL(path: path) else {
            throw MarinerError.invalidServerAddress
        }
        return uncachedRequest(url, accept: "*/*")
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
}
