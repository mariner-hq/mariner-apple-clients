import Foundation
import Testing
@testable import MarinerKit

@Suite("MarinerClient")
struct ClientTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    @Test("login posts credentials and extracts the device token cookie")
    func login() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "application/json",
                    "Set-Cookie": "mariner_session=abc; Path=/, mariner_device=dev-123; Path=/"
                ],
                json: """
                {
                  "token": "abc",
                  "user": {
                    "id": "u1",
                    "username": "nour",
                    "is_admin": false,
                    "created_at": 1,
                    "updated_at": 2,
                    "profile": {"id": "p1", "display_name": "Nour", "kind": "standard", "created_at": 1, "updated_at": 2}
                  }
                }
                """
            )
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        let result = try await client.login(username: "nour", password: "secret")

        #expect(result.auth.token == "abc")
        #expect(result.auth.user.username == "nour")
        #expect(result.deviceToken == "dev-123")

        let request = try #require(box.request)
        #expect(request.url?.absoluteString == "http://mariner.test:7797/api/v1/auth/login")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)

        let body = try JSONDecoder().decode([String: String].self, from: requestBodyData(request))
        #expect(body == ["username": "nour", "password": "secret"])
    }

    @Test("user agent keeps the default while accepting an explicit app version")
    func userAgentVersioning() {
        #if os(iOS)
        #expect(MarinerClient.defaultUserAgent.hasPrefix("Mariner-iOS/0.1 (iPhone; iOS "))
        #expect(MarinerClient.userAgent(version: "0.1.0").hasPrefix("Mariner-iOS/0.1.0 (iPhone; iOS "))
        #expect(MarinerClient.userAgent(version: "  ").hasPrefix("Mariner-iOS/0.1 (iPhone; iOS "))
        #elseif os(tvOS)
        #expect(MarinerClient.defaultUserAgent.hasPrefix("Mariner-tvOS/0.1 (Apple TV; tvOS "))
        #expect(MarinerClient.userAgent(version: "0.1.0").hasPrefix("Mariner-tvOS/0.1.0 (Apple TV; tvOS "))
        #expect(MarinerClient.userAgent(version: "  ").hasPrefix("Mariner-tvOS/0.1 (Apple TV; tvOS "))
        #elseif os(macOS)
        #expect(MarinerClient.defaultUserAgent.hasPrefix("Mariner-macOS/0.1 (Macintosh; macOS "))
        #expect(MarinerClient.userAgent(version: "0.1.0").hasPrefix("Mariner-macOS/0.1.0 (Macintosh; macOS "))
        #expect(MarinerClient.userAgent(version: "  ").hasPrefix("Mariner-macOS/0.1 (Macintosh; macOS "))
        #else
        #expect(MarinerClient.defaultUserAgent == "Mariner/0.1")
        #expect(MarinerClient.userAgent(version: "0.1.0") == "Mariner/0.1.0")
        #expect(MarinerClient.userAgent(version: "  ") == "Mariner/0.1")
        #endif
    }

    @Test("requests send the configured user agent")
    func sendsConfiguredUserAgent() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([0xFF]))
        }
        defer { stub.invalidate() }

        let userAgent = MarinerClient.userAgent(version: "1.2.3")
        let client = MarinerClient(
            baseURL: baseURL,
            session: stub.session,
            userAgent: userAgent
        )
        _ = try await client.fetchImageData(path: "/api/v1/items/item-1/images/poster")

        #expect(box.request?.value(forHTTPHeaderField: "User-Agent") == userAgent)
    }

    @Test("authenticated requests send bearer and device headers")
    func homeSendsAuthHeaders() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(
                status: 200,
                json: """
                {"libraries": [], "featured": [], "continue_watching": [], "up_next": [], "favorites": [], "recently_added": []}
                """
            )
        }
        defer { stub.invalidate() }

        let client = MarinerClient(
            baseURL: baseURL,
            token: "session-token",
            deviceToken: "dev-123",
            session: stub.session
        )
        let feed = try await client.home()

        #expect(feed.libraries.isEmpty)
        let request = try #require(box.request)
        #expect(request.url?.path == "/api/v1/home")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer session-token")
        #expect(request.value(forHTTPHeaderField: "X-Mariner-Device") == "dev-123")
    }

    @Test("resolves a base URL path prefix")
    func resolvesPrefix() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(json: #"{"id":"u1","username":"nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(
            baseURL: URL(string: "https://example.com/mariner")!,
            token: "t",
            session: stub.session
        )
        let user = try await client.me()

        #expect(user.id == "u1")
        #expect(box.request?.url?.absoluteString == "https://example.com/mariner/api/v1/auth/me")
    }

    @Test("maps 401 to unauthorized")
    func unauthorized() async {
        let stub = StubSession { _ in .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#) }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        await #expect(throws: MarinerError.unauthorized) {
            _ = try await client.home()
        }
    }

    @Test("maps 429 to rate limited with retry-after")
    func rateLimited() async {
        let stub = StubSession { _ in
            .init(status: 429, headers: ["Retry-After": "42"], json: #"{"code":"rate_limited","message":"slow down"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        do {
            _ = try await client.login(username: "a", password: "b")
            Issue.record("expected rate limited error")
        } catch let error as MarinerError {
            #expect(error == .rateLimited(retryAfterSeconds: 42))
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test("rejected login shows the server's invalid credentials message")
    func loginInvalidCredentials() async throws {
        let stub = StubSession { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"invalid username or password"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        do {
            _ = try await client.login(username: "nour", password: "wrong")
            Issue.record("expected invalid credentials error")
        } catch let error as MarinerError {
            #expect(error == .server(status: 401, code: "unauthorized", message: "invalid username or password"))
            #expect(error.errorDescription == "invalid username or password")
            #expect(!error.isUnauthorized)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test("TLS failures use neutral guidance and never retry over an insecure scheme")
    func tlsFailureGuidanceAndNoDowngrade() async throws {
        let tlsCodes: [URLError.Code] = [
            .secureConnectionFailed,
            .serverCertificateHasBadDate,
            .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot,
            .serverCertificateNotYetValid,
            .clientCertificateRejected,
            .clientCertificateRequired,
            .appTransportSecurityRequiresSecureConnection,
        ]
        let secureBase = try #require(URL(string: "https://mariner.test:7797/mount"))
        for code in tlsCodes {
            let log = RequestLog()
            let stub = StubSession { request in
                log.append(request)
                throw URLError(code)
            }
            defer { stub.invalidate() }
            let client = MarinerClient(
                baseURL: secureBase,
                token: "token",
                session: stub.session,
                retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
            )
            do {
                _ = try await client.home()
                Issue.record("expected transport error for \(code)")
            } catch let error as MarinerError {
                guard case let .transport(message) = error else {
                    Issue.record("expected transport error for \(code), got \(error)")
                    continue
                }
                #expect(message == AppLanguage.strings.errors.tlsHint)
                #expect(!message.lowercased().contains("http"))
                #expect(!message.lowercased().contains("plaintext"))
            } catch {
                Issue.record("unexpected error for \(code): \(error)")
            }
            #expect(log.requests.count == 1, "TLS failure must not retry for \(code)")
            #expect(
                log.requests.allSatisfy {
                    $0.url?.scheme == "https" && $0.url?.path == "/mount/api/v1/home"
                }
            )
        }
    }

    @Test("a claimed invalid_credentials code does not surface server text")
    func claimedInvalidCredentialsCode() async {
        let stub = StubSession { _ in
            .init(status: 422, json: #"{"code":"invalid_credentials","message":"invalid username or password"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        do {
            _ = try await client.login(username: "a", password: "b")
            Issue.record("expected server error")
        } catch let error as MarinerError {
            #expect(error == .server(
                status: 422,
                code: "invalid_credentials",
                message: AppLanguage.strings.errors.requestRejected
            ))
            #expect(error.errorDescription == AppLanguage.strings.errors.requestRejected)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test("Home failures never display server text for a claimed invalid_credentials code")
    func homeClaimedInvalidCredentialsCode() async {
        let errors = AppLanguage.strings.errors
        let cases: [(Int, String)] = [(404, errors.notFound), (500, errors.serverFailure)]
        for (status, expected) in cases {
            let stub = StubSession { _ in
                .init(
                    status: status,
                    json: #"{"code":"invalid_credentials","message":"invalid username or password"}"#
                )
            }
            defer { stub.invalidate() }
            let client = MarinerClient(
                baseURL: baseURL,
                token: "t",
                session: stub.session,
                retryPolicy: .none
            )
            do {
                _ = try await client.home()
                Issue.record("expected server error for status \(status)")
            } catch let error as MarinerError {
                #expect(error == .server(
                    status: status,
                    code: "invalid_credentials",
                    message: expected
                ))
                #expect(error.errorDescription == expected)
                #expect(error.errorDescription != "invalid username or password")
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }
    }

    @Test("credentials stay scoped to scheme, host, port and base path")
    func credentialScope() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([0xFF]))
        }
        defer { stub.invalidate() }

        let client = MarinerClient(
            baseURL: URL(string: "http://mariner.test:7797")!,
            token: "secret",
            deviceToken: "device",
            session: stub.session
        )
        _ = try await client.fetchImageData(path: "http://mariner.test:7999/image.jpg")
        _ = try await client.fetchImageData(path: "https://mariner.test:7797/image.jpg")
        _ = try await client.fetchImageData(path: "http://mariner.test:7797/api/v1/image.jpg")

        let requests = log.requests
        #expect(requests.count == 3)
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer secret")

        let prefixedClient = MarinerClient(
            baseURL: URL(string: "http://mariner.test:7797/mariner")!,
            token: "secret",
            session: stub.session
        )
        _ = try await prefixedClient.fetchImageData(path: "http://mariner.test:7797/other/image.jpg")
        _ = try await prefixedClient.fetchImageData(path: "http://mariner.test:7797/mariner/image.jpg")
        let prefixed = log.requests.suffix(2)
        #expect(prefixed.first?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(prefixed.last?.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
    }

    @Test("redirect policy strips credentials on cross-origin redirects")
    func redirectPolicy() throws {
        var request = URLRequest(url: URL(string: "https://cdn.example.com/image.jpg")!)
        request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        request.setValue("device", forHTTPHeaderField: "X-Mariner-Device")
        let origin = URL(string: "https://mariner.example.com/api/v1/image")!

        let policy = MarinerRedirectPolicy(scope: ServerScope(origin.deletingLastPathComponent()))
        let original = URLRequest(url: origin)
        let crossOrigin = try #require(policy.redirect(request, from: origin, original: original))
        #expect(crossOrigin.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(crossOrigin.value(forHTTPHeaderField: "X-Mariner-Device") == nil)

        var sameOriginRequest = URLRequest(url: URL(string: "https://mariner.example.com/api/v1/other")!)
        sameOriginRequest.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        let sameOrigin = try #require(policy.redirect(sameOriginRequest, from: origin, original: original))
        #expect(sameOrigin.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
    }

    @Test("GET requests retry transient failures while POST does not")
    func retryPolicy() async throws {
        let log = RequestLog()
        let homeJSON = #"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}"#
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/home" {
                return log.requests.count == 1
                    ? .init(status: 503, json: #"{"code":"busy","message":"try later"}"#)
                    : .init(json: homeJSON)
            }
            return .init(status: 503, json: #"{"code":"busy","message":"try later"}"#)
        }
        defer { stub.invalidate() }

        let client = MarinerClient(
            baseURL: baseURL,
            token: "t",
            session: stub.session,
            retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0)
        )
        _ = try await client.home()
        #expect(log.requests.count == 2)

        let loginClient = MarinerClient(baseURL: baseURL, session: stub.session, retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0))
        do {
            _ = try await loginClient.login(username: "u", password: "p")
            Issue.record("expected POST failure")
        } catch {
            #expect(log.requests.count == 3)
        }
    }

    @Test("cancelled retry backoff propagates CancellationError")
    func cancelledRetry() async {
        let client = MarinerClient(baseURL: baseURL, retryPolicy: RetryPolicy(baseDelayMilliseconds: 10_000))
        let backoff = Task { try await client.waitBeforeRetry(attempt: 1) }
        backoff.cancel()
        await #expect(throws: CancellationError.self) { try await backoff.value }
    }

    @Test("does not leak credentials to an absolute third-party image URL")
    func externalImageOmitsAuth() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([0xFF, 0xD8]))
        }
        defer { stub.invalidate() }

        let client = MarinerClient(baseURL: baseURL, token: "secret", session: stub.session)
        _ = try await client.fetchImageData(path: "https://cdn.example.com/headshot.jpg")

        let request = try #require(box.request)
        #expect(request.url?.host == "cdn.example.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }
}
