import Foundation
import Testing
@testable import MarinerKit

@Suite("SessionStore")
@MainActor
struct SessionStoreTests {
        private let meJSON = #"{"id":"u1","username":"nour","display_name":"Nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}"#
        private let authJSON = """
        {"token":"token-1","user":{"id":"u1","username":"nour","display_name":"Nour","is_admin":false,"created_at":1,"updated_at":2,"profile":{"id":"p1","display_name":"Nour","kind":"standard","created_at":1,"updated_at":2}}}
        """

        @Test("signs in, persists the session, and signs out")
        func signInAndSignOut() async throws {
            let stub = StubSession { request in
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
            defer { stub.invalidate() }

            let persistence = InMemorySessionPersistence()
            let store = SessionStore(persistence: persistence, session: stub.session)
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
            let stub = StubSession()
            defer { stub.invalidate() }
            let store = SessionStore(persistence: InMemorySessionPersistence(), session: stub.session)
            await #expect(throws: MarinerError.invalidServerAddress) {
                _ = try await store.signIn(serverAddress: "ftp://nope", username: "a", password: "b")
            }
        }

        @Test("restores a saved session from persistence")
        func restoresSavedSession() {
            let stub = StubSession()
            defer { stub.invalidate() }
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
                session: stub.session
            )
            #expect(store.currentSession?.token == "token-1")
        }

        @Test("validation refreshes the user on success")
        func validationRefreshesUser() async {
            let stub = StubSession { _ in .init(json: meJSON) }
            defer { stub.invalidate() }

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
            let store = SessionStore(persistence: persistence, session: stub.session)

            await store.validateRestoredSession()

            #expect(store.currentSession?.user.effectiveDisplayName == "Nour")
            #expect(persistence.load()?.user.displayName == "Nour")
        }

        @Test("validation clears an expired session")
        func validationExpiresSession() async {
            let stub = StubSession { _ in .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#) }
            defer { stub.invalidate() }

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
            let store = SessionStore(persistence: persistence, session: stub.session)

            await store.validateRestoredSession()

            #expect(store.state.isSignedOut)
            #expect(persistence.load() == nil)
            #expect(store.notice == AppStrings.english.errors.unauthorized)
        }

        @Test("profile updates refresh the cached user and persisted session")
        func updateProfile() {
            let stub = StubSession()
            defer { stub.invalidate() }
            let saved = PersistedSession(
                serverURL: URL(string: "https://media.example.com")!,
                token: "token-1",
                deviceToken: nil,
                user: User(
                    id: "u1",
                    username: "nour",
                    displayName: "Nour",
                    isAdmin: false,
                    profile: UserProfile(id: "p1", displayName: "Nour", kind: "standard")
                )
            )
            let persistence = InMemorySessionPersistence(initial: saved)
            let store = SessionStore(persistence: persistence, session: stub.session)
            let updated = UserProfile(id: "p1", displayName: "Nour Updated", kind: "standard", themeId: "paper")
            store.updateProfile(updated)
            #expect(store.currentSession?.user.profile == updated)
            #expect(persistence.load()?.user.profile == updated)
            #expect(store.currentSession?.token == "token-1")
        }

        @Test("offline validation keeps the cached session")
        func validationKeepsSessionOffline() async {
            let stub = StubSession { _ in throw URLError(.notConnectedToInternet) }
            defer { stub.invalidate() }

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
            let store = SessionStore(persistence: InMemorySessionPersistence(initial: saved), session: stub.session)

            await store.validateRestoredSession()

            #expect(store.currentSession?.token == "token-1")
        }
}

extension SessionStore.State {
    var isSignedOut: Bool {
        if case .signedOut = self { return true }
        return false
    }
}
