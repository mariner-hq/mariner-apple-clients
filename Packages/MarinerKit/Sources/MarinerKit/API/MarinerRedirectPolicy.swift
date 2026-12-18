import Foundation

final class MarinerRedirectPolicy: NSObject, URLSessionTaskDelegate {
    private let scope: ServerScope?

    init(scope: ServerScope? = nil) {
        self.scope = scope
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        redirect(request, from: response.url, original: task.originalRequest)
    }

    func redirect(_ request: URLRequest, from source: URL?, original: URLRequest?) -> URLRequest? {
        guard let source, let original, let origin = original.url,
              let destination = request.url,
              [origin, source, destination].allSatisfy({
                  ServerScope.isWebURL($0) && ServerScope.safePath($0.absoluteURL.path(percentEncoded: true))
              })
        else { return nil }

        var clean = request
        clean.cachePolicy = .reloadIgnoringLocalCacheData
        clean.httpShouldHandleCookies = false
        clean.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let scope, scope.contains(origin), scope.contains(source), scope.contains(destination) {
            Self.restoreCredentials(in: &clean, from: original)
            return clean
        }
        // A fallback session delegate without a client has no known mount.
        // Only a redirect to the original path can prove scope in that case.
        if scope == nil, ServerScope.sameOrigin(origin, source), ServerScope.sameOrigin(origin, destination),
           origin.path(percentEncoded: true) == source.path(percentEncoded: true),
           origin.path(percentEncoded: true) == destination.path(percentEncoded: true) {
            Self.restoreCredentials(in: &clean, from: original)
            return clean
        }

        // A 307/308 can replay the entire body. Even a rewritten GET must
        // not continue a login or mutation outside the original mount.
        guard Self.isRead(original), Self.isRead(request) else { return nil }
        for field in ["Authorization", "Proxy-Authorization", "X-Mariner-Device", "Cookie", "Referer"] {
            clean.setValue(nil, forHTTPHeaderField: field)
        }
        return clean
    }

    /// URLSession strips sensitive headers before offering a redirect for
    /// review. Reapply them only after the destination has passed the scope
    /// check above.
    private static func restoreCredentials(in request: inout URLRequest, from original: URLRequest?) {
        guard let original else { return }
        for field in ["Authorization", "X-Mariner-Device"] where request.value(forHTTPHeaderField: field) == nil {
            if let value = original.value(forHTTPHeaderField: field) {
                request.setValue(value, forHTTPHeaderField: field)
            }
        }
    }

    private static func isRead(_ request: URLRequest) -> Bool {
        (request.httpMethod == "GET" || request.httpMethod == "HEAD")
            && request.httpBody == nil && request.httpBodyStream == nil
    }
}
