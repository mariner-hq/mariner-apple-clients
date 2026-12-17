import Foundation
import Testing
@testable import MarinerKit

/// Every test that installs a `MockURLProtocol` handler lives under this one
/// serialized suite: the protocol stub is process-global, so two concurrent
/// suites would otherwise overwrite each other's handler.
@Suite("Network", .serialized)
struct NetworkTests {
    @Suite("MarinerClient")
    struct ClientTests {
        private let baseURL = URL(string: "http://mariner.test:7797")!

        @Test("login posts credentials and extracts the device token cookie")
        func login() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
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
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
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

        @Test("authenticated requests send bearer and device headers")
        func homeSendsAuthHeaders() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(
                    status: 200,
                    json: """
                    {"libraries": [], "featured": [], "continue_watching": [], "up_next": [], "favorites": [], "recently_added": []}
                    """
                )
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(
                baseURL: baseURL,
                token: "session-token",
                deviceToken: "dev-123",
                session: makeStubURLSession()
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
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(json: #"{"id":"u1","username":"nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(
                baseURL: URL(string: "https://example.com/mariner")!,
                token: "t",
                session: makeStubURLSession()
            )
            let user = try await client.me()

            #expect(user.id == "u1")
            #expect(box.request?.url?.absoluteString == "https://example.com/mariner/api/v1/auth/me")
        }

        @Test("maps 401 to unauthorized")
        func unauthorized() async {
            MockURLProtocol.setHandler { _ in .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#) }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
            await #expect(throws: MarinerError.unauthorized) {
                _ = try await client.home()
            }
        }

        @Test("maps 429 to rate limited with retry-after")
        func rateLimited() async {
            MockURLProtocol.setHandler { _ in
                .init(status: 429, headers: ["Retry-After": "42"], json: #"{"code":"rate_limited","message":"slow down"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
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
            MockURLProtocol.setHandler { _ in
                .init(status: 401, json: #"{"code":"unauthorized","message":"invalid username or password"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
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

        @Test("TLS mismatch against an HTTP server explains the http:// hint")
        func tlsMismatchMessage() async {
            MockURLProtocol.setHandler { _ in throw URLError(.secureConnectionFailed) }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: URL(string: "https://mariner.test:7797")!, session: makeStubURLSession())
            reject: do {
                _ = try await client.home()
                Issue.record("expected transport error")
            } catch let error as MarinerError {
                guard case let .transport(message) = error else {
                    Issue.record("expected transport error, got \(error)")
                    break reject
                }
                #expect(message.contains("http://"))
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }

        @Test("surfaces the server error message")
        func serverError() async {
            MockURLProtocol.setHandler { _ in
                .init(status: 422, json: #"{"code":"invalid_credentials","message":"invalid username or password"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, session: makeStubURLSession())
            do {
                _ = try await client.login(username: "a", password: "b")
                Issue.record("expected server error")
            } catch let error as MarinerError {
                #expect(error == .server(status: 422, code: "invalid_credentials", message: "invalid username or password"))
                #expect(error.errorDescription == "invalid username or password")
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }

        @Test("does not leak credentials to an absolute third-party image URL")
        func externalImageOmitsAuth() async throws {
            let box = RequestBox()
            MockURLProtocol.setHandler { request in
                box.set(request)
                return .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([0xFF, 0xD8]))
            }
            defer { MockURLProtocol.setHandler(nil) }

            let client = MarinerClient(baseURL: baseURL, token: "secret", session: makeStubURLSession())
            _ = try await client.fetchImageData(path: "https://cdn.example.com/headshot.jpg")

            let request = try #require(box.request)
            #expect(request.url?.host == "cdn.example.com")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
    }

    @Suite("SessionStore")
    @MainActor
    struct SessionStoreTests {
        private let meJSON = #"{"id":"u1","username":"nour","display_name":"Nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}"#
        private let authJSON = """
        {"token":"token-1","user":{"id":"u1","username":"nour","display_name":"Nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}}
        """

        @Test("signs in, persists the session, and signs out")
        func signInAndSignOut() async throws {
            MockURLProtocol.setHandler { request in
                if request.url?.path.hasSuffix("/auth/login") == true {
                    return .init(
                        headers: [
                            "Content-Type": "application/json",
                            "Set-Cookie": "mariner_device=dev-9; Path=/"
                        ],
                        json: authJSON
                    )
                }
                return .init(json: #"{"status":"ok"}"#)
            }
            defer { MockURLProtocol.setHandler(nil) }

            let persistence = InMemorySessionPersistence()
            let store = SessionStore(persistence: persistence, session: makeStubURLSession())
            #expect(store.state.isSignedOut)

            let user = try await store.signIn(serverAddress: "mariner.test:7797/", username: "nour", password: "pw")
            #expect(user.username == "nour")
            #expect(store.notice == nil)

            let session = try #require(store.currentSession)
            #expect(session.serverURL.absoluteString == "http://mariner.test:7797")
            #expect(session.token == "token-1")
            #expect(session.deviceToken == "dev-9")

            let saved = try #require(persistence.load())
            #expect(saved.token == "token-1")
            #expect(saved.deviceToken == "dev-9")
            #expect(saved.user.username == "nour")

            store.signOut()
            #expect(store.state.isSignedOut)
            #expect(persistence.load() == nil)
        }

        @Test("rejects an invalid server address before any request")
        func invalidServerAddress() async {
            let store = SessionStore(persistence: InMemorySessionPersistence(), session: makeStubURLSession())
            await #expect(throws: MarinerError.invalidServerAddress) {
                _ = try await store.signIn(serverAddress: "ftp://nope", username: "a", password: "b")
            }
        }

        @Test("restores a saved session from persistence")
        func restoresSavedSession() {
            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "token-1",
                deviceToken: "dev-9",
                user: User(
                    id: "u1",
                    username: "nour",
                    displayName: "Nour",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Nour", kind: "standard")
                )
            )
            let store = SessionStore(
                persistence: InMemorySessionPersistence(initial: saved),
                session: makeStubURLSession()
            )
            #expect(store.currentSession?.token == "token-1")
        }

        @Test("validation refreshes the user on success")
        func validationRefreshesUser() async {
            MockURLProtocol.setHandler { _ in .init(json: meJSON) }
            defer { MockURLProtocol.setHandler(nil) }

            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "token-1",
                deviceToken: nil,
                user: User(
                    id: "u1",
                    username: "nour",
                    displayName: "Old name",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Old name", kind: "standard")
                )
            )
            let persistence = InMemorySessionPersistence(initial: saved)
            let store = SessionStore(persistence: persistence, session: makeStubURLSession())

            await store.validateRestoredSession()

            #expect(store.currentSession?.user.effectiveDisplayName == "Nour")
            #expect(persistence.load()?.user.displayName == "Nour")
        }

        @Test("validation clears an expired session")
        func validationExpiresSession() async {
            MockURLProtocol.setHandler { _ in .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#) }
            defer { MockURLProtocol.setHandler(nil) }

            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "expired",
                deviceToken: nil,
                user: User(
                    id: "u1",
                    username: "nour",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Nour", kind: "standard")
                )
            )
            let persistence = InMemorySessionPersistence(initial: saved)
            let store = SessionStore(persistence: persistence, session: makeStubURLSession())

            await store.validateRestoredSession()

            #expect(store.state.isSignedOut)
            #expect(persistence.load() == nil)
            #expect(store.notice == "Your session expired. Sign in again.")
        }

        @Test("offline validation keeps the cached session")
        func validationKeepsSessionOffline() async {
            MockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
            defer { MockURLProtocol.setHandler(nil) }

            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "token-1",
                deviceToken: nil,
                user: User(
                    id: "u1",
                    username: "nour",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Nour", kind: "standard")
                )
            )
            let store = SessionStore(persistence: InMemorySessionPersistence(initial: saved), session: makeStubURLSession())

            await store.validateRestoredSession()

            #expect(store.currentSession?.token == "token-1")
        }
    }
}

private extension SessionStore.State {
    var isSignedOut: Bool {
        if case .signedOut = self { return true }
        return false
    }
}
