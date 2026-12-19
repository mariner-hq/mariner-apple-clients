import Foundation
import Testing
@testable import MarinerKit

@Suite("Client transport limits and isolation")
struct NetworkTransportTests {
    @Test("An overflowing explicit port cannot inherit the HTTPS default")
    func overflowingPort() throws {
        let base = try #require(URL(string: "https://server.test/mount"))
        let address = "https://server.test:9999999999999999999999/mount/file"
        let url = try #require(URL(string: address))
        let client = MarinerClient(baseURL: base, token: "secret")
        #expect(ServerAddress.normalize(address) == nil)
        #expect(client.resolvedURL(forPath: address) == nil)
        #expect(client.mediaRequest(for: url).headers.isEmpty)
        let policy = MarinerRedirectPolicy(scope: ServerScope(base))
        #expect(policy.redirect(URLRequest(url: url), from: base, original: URLRequest(url: base)) == nil)
    }

    @Test("A redirect returning from a CDN stays anonymous and uncached")
    func returningRedirect() throws {
        let base = try #require(URL(string: "https://server.test/mount"))
        let external = try #require(URL(string: "https://cdn.test/image"))
        let client = MarinerClient(baseURL: base, token: "secret", deviceToken: "device")
        let original = try client.makeRequest(endpoint: .home)
        var proposed = original
        proposed.cachePolicy = .useProtocolCachePolicy
        proposed.setValue(nil, forHTTPHeaderField: "Cache-Control")
        proposed.setValue("private", forHTTPHeaderField: "Cookie")
        proposed.setValue("private", forHTTPHeaderField: "Proxy-Authorization")
        proposed.setValue("private", forHTTPHeaderField: "Referer")
        let policy = MarinerRedirectPolicy(scope: ServerScope(base))
        let clean = try #require(policy.redirect(proposed, from: external, original: original))
        for field in ["Authorization", "X-Mariner-Device", "Cookie", "Proxy-Authorization", "Referer"] {
            #expect(clean.value(forHTTPHeaderField: field) == nil)
        }
        #expect(clean.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(clean.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        #expect(!clean.httpShouldHandleCookies)
    }

    @Test("REST and long-lived sessions have no ambient credentials or response cache")
    func sessionConfiguration() throws {
        let base = try #require(URL(string: "https://server.test"))
        let rest = URLSession.mariner()
        let transfer = MarinerClient(baseURL: base, session: .shared).longLivedSession()
        defer { rest.invalidateAndCancel(); transfer.invalidateAndCancel() }
        for configuration in [rest.configuration, transfer.configuration] {
            #expect(configuration.urlCredentialStorage == nil)
            #expect(configuration.httpCookieStorage == nil)
            #expect(!configuration.httpShouldSetCookies)
            #expect(configuration.urlCache == nil)
        }
    }

    @Test("Cancellation stays typed for REST, downloads and room streams without retry")
    func cancellation() async throws {
        let base = try #require(URL(string: "https://server.test"))
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            throw URLError(.cancelled)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: base, session: stub.session)
        await #expect(throws: CancellationError.self) { try await client.home() }
        await #expect(throws: CancellationError.self) { try await client.stageDownload(downloadId: "copy") }
        await #expect(throws: CancellationError.self) {
            _ = try await client.stageOriginalDownload(itemId: "m1", filename: "source.mkv")
        }
        await #expect(throws: CancellationError.self) {
            for try await _ in client.partyEventStream(id: "room") {
                Issue.record("Unexpected event after cancellation")
            }
        }
        #expect(log.requests.count == 4)
    }

    @Test("Extreme retry settings saturate and transient failures share one attempt budget")
    func retryLimits() async throws {
        let extreme = RetryPolicy(maxAttempts: .max, baseDelayMilliseconds: .max)
        #expect(extreme.delay(after: .max) == .seconds(30))
        #expect(RetryPolicy().delay(after: .min) == .milliseconds(250))
        #expect(RetryPolicy().delay(after: 3) == .seconds(1))
        let base = try #require(URL(string: "https://server.test"))
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if log.requests.count == 1 { throw URLError(.timedOut) }
            return .init(status: 503, json: #"{"code":"busy","message":"Busy"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: base, session: stub.session,
            retryPolicy: RetryPolicy(maxAttempts: .max, baseDelayMilliseconds: .min)
        )
        await #expect(throws: MarinerError.server(status: 503, code: "busy", message: "Busy")) {
            try await client.home()
        }
        #expect(log.requests.count == 8)
    }
}
