import Foundation

extension MarinerClient {
    /// Downloads and room streams can outlive the REST resource deadline.
    /// Keep the short idle timeout for stalled connections.
    func longLivedSession() -> URLSession {
        let configuration = session.configuration
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        return URLSession.mariner(configuration: configuration, scope: scope)
    }
}

extension URLSession {
    /// Authenticated URLs can return different bytes for each viewer.
    /// Only the session-namespaced artwork loader may cache those images.
    public static func mariner() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return mariner(configuration: configuration, scope: nil)
    }

    fileprivate static func mariner(configuration: URLSessionConfiguration, scope: ServerScope?) -> URLSession {
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(
            configuration: configuration,
            delegate: MarinerRedirectPolicy(scope: scope),
            delegateQueue: nil
        )
    }
}
