import Foundation
import Testing
@testable import MarinerKit

private let warningAuthJSON = """
{"token":"token-1","user":{"id":"u1","username":"viewer","display_name":"Viewer","is_admin":false,"profile":{"id":"p1","display_name":"Viewer","kind":"standard"}}}
"""
private let warningMeJSON = """
{"id":"u1","username":"viewer","display_name":"Viewer","is_admin":false,"profile":{"id":"p1","display_name":"Viewer","kind":"standard"}}
"""

private func warningAuthResponseJSON(
    token: String,
    userID: String,
    username: String,
    displayName: String
) -> String {
    """
    {"token":"\(token)","user":{"id":"\(userID)","username":"\(username)","display_name":"\(displayName)","is_admin":false,"profile":{"id":"p-\(userID)","display_name":"\(displayName)","kind":"standard"}}}
    """
}

private func warningPersistedSession(
    token: String = "token-1",
    deviceToken: String? = "dev-1",
    displayName: String = "Old name"
) throws -> PersistedSession {
    let url = try #require(URL(string: "https://media.example.com"))
    return PersistedSession(
        serverURL: url,
        token: token,
        deviceToken: deviceToken,
        user: User(
            id: "u1",
            username: "viewer",
            displayName: displayName,
            isAdmin: false,
            profile: UserProfile(id: "p1", displayName: displayName, kind: "standard")
        )
    )
}

private func warningLoginUsername(from request: URLRequest) -> String? {
    let data = requestBodyData(request)
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return nil
    }
    return object["username"] as? String
}

@MainActor
private struct WarningTestEnvironment {
    private let root: URL
    private let defaults: UserDefaults
    let offline: SessionDownloads

    init() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        self.root = root
        self.defaults = defaults
        offline = SessionDownloads(root: root, defaults: defaults)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: root.lastPathComponent)
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
@Suite("Session persistence warnings")
struct SessionPersistenceWarningTests {
    @Test("unsaved sign-in warning ignores validation refresh, survives failed retry and profile failure, then clears on retry")
    func unsavedSessionRetryAndRefresh() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path.hasSuffix("/auth/login") == true {
                return .init(
                    headers: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "mariner_device=dev-warn; Path=/",
                    ],
                    json: warningAuthJSON
                )
            }
            if request.url?.path.hasSuffix("/auth/me") == true {
                return .init(json: warningMeJSON)
            }
            return .init(status: 204)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )

        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "viewer",
            password: "password"
        )
        let active = try #require(store.currentSession)
        let downloads = try #require(store.downloads)
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .unsavedSession)
        #expect(warning.sessionID == active.id)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)
        #expect(persistence.load() == nil)
        #expect(persistence.saveCount == 1)
        #expect(persistence.clearCount == 1)
        #expect(log.requests.count == 1)

        // A fresh unsaved login is not a restored session: validation does
        // not issue another request or retry the failed write.
        await store.validateRestoredSession()
        #expect(store.persistenceWarning == warning)
        #expect(store.persistenceWarning?.kind == .unsavedSession)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)
        #expect(log.requests.count == 1)
        #expect(persistence.saveCount == 1)

        // Failed retry keeps the same warning and the live session.
        #expect(!store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == warning)
        #expect(persistence.load() == nil)
        #expect(persistence.saveCount == 2)
        #expect(store.currentSession?.id == active.id)
        #expect(store.currentSession?.token == active.token)
        #expect(store.currentSession?.deviceToken == "dev-warn")
        #expect(store.downloads === downloads)
        #expect(!downloads.isInvalidated)

        // A profile save failure while the session itself is unsaved must keep
        // the unsaved-session consequence instead of downgrading it.
        let refreshed = UserProfile(
            id: "p1",
            displayName: "Viewer Refreshed",
            kind: "standard",
            themeId: "paper"
        )
        #expect(store.updateProfile(refreshed, for: active.client))
        #expect(store.persistenceWarning == warning)
        #expect(store.currentSession?.user.profile == refreshed)
        #expect(persistence.load() == nil)

        // Retry saves current session data, not a snapshot from the failure.
        persistence.setFailSave(false)
        #expect(store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == nil)
        #expect(store.notice == nil)
        let saved = try #require(persistence.load())
        #expect(saved.token == "token-1")
        #expect(saved.deviceToken == "dev-warn")
        #expect(saved.serverURL.absoluteString == "https://media.example.com")
        #expect(saved.user == store.currentSession?.user)
        #expect(saved.user.profile == refreshed)

        #expect(!store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == nil)
        let relaunched = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        #expect(relaunched.currentSession?.user.profile == refreshed)
        #expect(relaunched.currentSession?.deviceToken == "dev-warn")
        #expect(relaunched.persistenceWarning == nil)
    }

    @Test("validation stale profile warning survives failed retry and clears after saving current user")
    func validationStaleProfileRetry() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let saved = try warningPersistedSession()
        let stub = StubSession { _ in .init(json: warningMeJSON) }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved, failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        let active = try #require(store.currentSession)
        let downloads = try #require(store.downloads)

        await store.validateRestoredSession()

        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .staleProfile)
        #expect(warning.sessionID == active.id)
        #expect(store.notice == nil)
        #expect(store.currentSession?.id == active.id)
        #expect(store.currentSession?.user.effectiveDisplayName == "Viewer")
        #expect(store.downloads === downloads)
        #expect(persistence.load()?.user.effectiveDisplayName == "Old name")
        #expect(persistence.load()?.token == "token-1")

        #expect(!store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == warning)
        #expect(persistence.load()?.user.effectiveDisplayName == "Old name")

        persistence.setFailSave(false)
        #expect(store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == nil)
        let savedNow = try #require(persistence.load())
        #expect(savedNow.user == store.currentSession?.user)
        #expect(savedNow.user.effectiveDisplayName == "Viewer")
        #expect(savedNow.token == "token-1")
        #expect(!downloads.isInvalidated)

        let relaunched = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        #expect(relaunched.currentSession?.user.effectiveDisplayName == "Viewer")
        #expect(relaunched.persistenceWarning == nil)
        #expect(!relaunched.retryPersistenceWarning(warning))
        #expect(relaunched.persistenceWarning == nil)
    }

    @Test("profile update warning retries with the current profile and guards retired dismiss and retry")
    func profileUpdateDismissAndRetry() throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let saved = try warningPersistedSession()
        let stub = StubSession()
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved, failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        let active = try #require(store.currentSession)
        let downloads = try #require(store.downloads)
        let updated = UserProfile(
            id: "p1",
            displayName: "New name",
            kind: "standard",
            themeId: "paper"
        )

        #expect(store.updateProfile(updated, for: active.client))
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .staleProfile)
        #expect(warning.sessionID == active.id)
        #expect(store.currentSession?.user.profile == updated)
        #expect(persistence.load()?.user.profile == saved.user.profile)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)
        #expect(store.downloads === downloads)

        let second = UserProfile(
            id: "p1",
            displayName: "Newest",
            kind: "standard",
            themeId: "sand"
        )
        #expect(store.updateProfile(second, for: active.client))
        #expect(store.persistenceWarning == warning)
        #expect(store.currentSession?.user.profile == second)

        store.dismissPersistenceWarning(warning)
        #expect(store.persistenceWarning == nil)
        #expect(store.currentSession?.user.profile == second)
        #expect(persistence.load()?.user.profile == saved.user.profile)
        #expect(!store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load()?.user.profile == saved.user.profile)

        let third = UserProfile(id: "p1", displayName: "Latest", kind: "standard")
        #expect(store.updateProfile(third, for: active.client))
        let next = try #require(store.persistenceWarning)
        #expect(next.kind == .staleProfile)
        #expect(next.id != warning.id)
        #expect(next.sessionID == active.id)
        store.dismissPersistenceWarning(warning)
        #expect(!store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == next)
        #expect(persistence.load()?.user.profile == saved.user.profile)

        persistence.setFailSave(false)
        #expect(store.retryPersistenceWarning(next))
        #expect(store.persistenceWarning == nil)
        #expect(store.notice == nil)
        #expect(persistence.load()?.user.profile == third)
        #expect(persistence.load()?.token == active.token)
        #expect(persistence.load()?.deviceToken == active.deviceToken)
    }

    @Test("a validation refresh after a failed profile save clears the stale warning")
    func validationRefreshClearsStaleWarning() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let saved = try warningPersistedSession(displayName: "Old name")
        let stub = StubSession { _ in .init(json: warningMeJSON) }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved, failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        let active = try #require(store.currentSession)
        let updated = UserProfile(id: "p1", displayName: "Viewer", kind: "standard")
        #expect(store.updateProfile(updated, for: active.client))
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .staleProfile)
        #expect(store.currentSession?.user.profile == updated)
        #expect(persistence.load()?.user.profile == saved.user.profile)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)

        persistence.setFailSave(false)
        await store.validateRestoredSession()

        #expect(store.persistenceWarning == nil)
        #expect(store.notice == nil)
        #expect(store.currentSession?.id == active.id)
        #expect(store.currentSession?.user.effectiveDisplayName == "Viewer")
        #expect(store.currentSession?.user.profile == updated)
        let persisted = try #require(persistence.load())
        #expect(persisted.user.profile == updated)
        #expect(persisted.token == active.token)
    }

    @Test("a successful profile save after an unsaved login clears the warning and persists the session")
    func priorUnsavedLoginClearedBySuccessfulSave() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/login") == true {
                return .init(
                    headers: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "mariner_device=dev-unsaved; Path=/",
                    ],
                    json: warningAuthJSON
                )
            }
            return .init(status: 204)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "viewer",
            password: "password"
        )
        let active = try #require(store.currentSession)
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .unsavedSession)
        #expect(persistence.load() == nil)

        let refreshed = UserProfile(
            id: "p1",
            displayName: "After Unsaved",
            kind: "standard"
        )
        persistence.setFailSave(false)
        #expect(store.updateProfile(refreshed, for: active.client))
        #expect(store.persistenceWarning == nil)
        #expect(store.notice == nil)
        let saved = try #require(persistence.load())
        #expect(saved.token == "token-1")
        #expect(saved.deviceToken == "dev-unsaved")
        #expect(saved.user.profile == refreshed)
        #expect(store.currentSession?.id == active.id)
        #expect(!store.retryPersistenceWarning(warning))

        // Once a save has succeeded, a later failure is only a stale profile.
        persistence.setFailSave(true)
        let newer = UserProfile(
            id: "p1",
            displayName: "After Saved Failure",
            kind: "standard"
        )
        #expect(store.updateProfile(newer, for: active.client))
        let stale = try #require(store.persistenceWarning)
        #expect(stale.kind == .staleProfile)
        #expect(stale.sessionID == active.id)
        #expect(stale.id != warning.id)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)
        #expect(persistence.load()?.user.profile == refreshed)
    }

    @Test("dismissing an unsaved warning hides it while a later failed save shows fresh unsaved severity")
    func dismissedUnsavedSessionKeepsSeverity() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/login") == true {
                return .init(
                    headers: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "mariner_device=dev-dismissed; Path=/",
                    ],
                    json: warningAuthJSON
                )
            }
            return .init(status: 204)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "viewer",
            password: "password"
        )
        let active = try #require(store.currentSession)
        let downloads = try #require(store.downloads)
        let dismissed = try #require(store.persistenceWarning)
        #expect(dismissed.kind == .unsavedSession)
        #expect(dismissed.sessionID == active.id)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)

        store.dismissPersistenceWarning(dismissed)
        #expect(store.persistenceWarning == nil)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)
        #expect(!store.retryPersistenceWarning(dismissed))
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load() == nil)

        let updated = UserProfile(
            id: "p1",
            displayName: "After Dismissal",
            kind: "standard",
            themeId: "paper"
        )
        #expect(store.updateProfile(updated, for: active.client))
        let fresh = try #require(store.persistenceWarning)
        #expect(fresh.kind == .unsavedSession)
        #expect(fresh.sessionID == active.id)
        #expect(fresh.id != dismissed.id)
        #expect(store.currentSession?.user.profile == updated)
        #expect(store.downloads === downloads)
        #expect(!downloads.isInvalidated)
        #expect(persistence.load() == nil)

        // Retired warning actions are ignored once the fresh warning is shown.
        store.dismissPersistenceWarning(dismissed)
        #expect(store.persistenceWarning == fresh)
        #expect(!store.retryPersistenceWarning(dismissed))
        #expect(store.persistenceWarning == fresh)
        #expect(persistence.load() == nil)

        #expect(!store.retryPersistenceWarning(fresh))
        #expect(store.persistenceWarning == fresh)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)

        persistence.setFailSave(false)
        #expect(store.retryPersistenceWarning(fresh))
        #expect(store.persistenceWarning == nil)
        #expect(store.notice == nil)
        let saved = try #require(persistence.load())
        #expect(saved.token == "token-1")
        #expect(saved.deviceToken == "dev-dismissed")
        #expect(saved.user.profile == updated)

        // A successful save resets severity, so a later failure is stale.
        persistence.setFailSave(true)
        let newer = UserProfile(
            id: "p1",
            displayName: "After Reset",
            kind: "standard"
        )
        #expect(store.updateProfile(newer, for: active.client))
        let stale = try #require(store.persistenceWarning)
        #expect(stale.kind == .staleProfile)
        #expect(stale.sessionID == active.id)
        #expect(stale.id != fresh.id)
        #expect(persistence.load()?.user.profile == updated)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)
    }

    @Test("replacement isolates warnings, ignores stale actions and persists only the new account")
    func replacementIsolatesAccounts() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let alice = warningAuthResponseJSON(
            token: "token-alice",
            userID: "u-alice",
            username: "alice",
            displayName: "Alice"
        )
        let bob = warningAuthResponseJSON(
            token: "token-bob",
            userID: "u-bob",
            username: "bob",
            displayName: "Bob"
        )
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/login") == true {
                let username = warningLoginUsername(from: request)
                let json = username == "bob" ? bob : alice
                let cookie = username == "bob" ? "dev-bob" : "dev-alice"
                return .init(
                    headers: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "mariner_device=\(cookie); Path=/",
                    ],
                    json: json
                )
            }
            return .init(status: 204)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )

        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "alice",
            password: "password"
        )
        let aliceSession = try #require(store.currentSession)
        let aliceDownloads = try #require(store.downloads)
        let aliceWarning = try #require(store.persistenceWarning)
        #expect(aliceWarning.kind == .unsavedSession)
        #expect(aliceWarning.sessionID == aliceSession.id)

        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "bob",
            password: "password"
        )
        let bobSession = try #require(store.currentSession)
        let bobDownloads = try #require(store.downloads)
        let bobWarning = try #require(store.persistenceWarning)
        #expect(bobSession.id != aliceSession.id)
        #expect(bobWarning.kind == .unsavedSession)
        #expect(bobWarning.sessionID == bobSession.id)
        #expect(bobWarning.id != aliceWarning.id)
        #expect(aliceDownloads.isInvalidated)
        #expect(bobDownloads !== aliceDownloads)

        store.dismissPersistenceWarning(aliceWarning)
        #expect(!store.retryPersistenceWarning(aliceWarning))
        #expect(store.persistenceWarning == bobWarning)
        #expect(store.currentSession?.id == bobSession.id)
        #expect(persistence.load() == nil)

        store.handleUnauthorized(for: aliceSession.client)
        #expect(store.currentSession?.id == bobSession.id)
        #expect(store.persistenceWarning == bobWarning)
        #expect(!bobDownloads.isInvalidated)

        let staleProfile = UserProfile(id: "p-bob", displayName: "Stale", kind: "standard")
        #expect(!store.updateProfile(staleProfile, for: aliceSession.client))
        #expect(store.currentSession?.user.username == "bob")
        #expect(store.persistenceWarning == bobWarning)

        persistence.setFailSave(false)
        #expect(store.retryPersistenceWarning(bobWarning))
        #expect(store.persistenceWarning == nil)
        #expect(store.notice == nil)
        let saved = try #require(persistence.load())
        #expect(saved.token == "token-bob")
        #expect(saved.deviceToken == "dev-bob")
        #expect(saved.user.username == "bob")
        #expect(saved.user.id == "u-bob")
        #expect(store.currentSession?.id == bobSession.id)

        let relaunched = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        #expect(relaunched.currentSession?.user.username == "bob")
        #expect(relaunched.persistenceWarning == nil)
    }

    @Test("a failed replacement clears the previous account before warning retry saves only the new account")
    func failedReplacementClearsPreviousAccount() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let alice = warningAuthResponseJSON(
            token: "token-alice",
            userID: "u-alice",
            username: "alice",
            displayName: "Alice"
        )
        let bob = warningAuthResponseJSON(
            token: "token-bob",
            userID: "u-bob",
            username: "bob",
            displayName: "Bob"
        )
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/login") == true {
                let username = warningLoginUsername(from: request)
                return .init(json: username == "bob" ? bob : alice)
            }
            return .init(status: 204)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence()
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "alice",
            password: "password"
        )
        let aliceSession = try #require(store.currentSession)
        let aliceDownloads = try #require(store.downloads)
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load()?.token == "token-alice")

        persistence.setFailSave(true)
        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "bob",
            password: "password"
        )
        let bobSession = try #require(store.currentSession)
        let warning = try #require(store.persistenceWarning)
        #expect(bobSession.id != aliceSession.id)
        #expect(warning.kind == .unsavedSession)
        #expect(warning.sessionID == bobSession.id)
        #expect(aliceDownloads.isInvalidated)
        #expect(persistence.load() == nil)
        #expect(persistence.clearCount == 1)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)

        let relaunchedBeforeRetry = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        #expect(relaunchedBeforeRetry.currentSession == nil)

        persistence.setFailSave(false)
        #expect(store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == nil)
        #expect(store.notice == nil)
        let saved = try #require(persistence.load())
        #expect(saved.token == "token-bob")
        #expect(saved.user.username == "bob")
    }

    @Test("successful replacement clears a prior warning and stale actions cannot alter the new account")
    func successfulReplacementClearsWarning() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let alice = warningAuthResponseJSON(
            token: "token-alice",
            userID: "u-alice",
            username: "alice",
            displayName: "Alice"
        )
        let bob = warningAuthResponseJSON(
            token: "token-bob",
            userID: "u-bob",
            username: "bob",
            displayName: "Bob"
        )
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/login") == true {
                return .init(json: warningLoginUsername(from: request) == "bob" ? bob : alice)
            }
            return .init(status: 204)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "alice",
            password: "password"
        )
        let aliceWarning = try #require(store.persistenceWarning)
        store.dismissPersistenceWarning(aliceWarning)
        #expect(store.persistenceWarning == nil)

        persistence.setFailSave(false)
        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "bob",
            password: "password"
        )
        #expect(store.persistenceWarning == nil)
        let active = try #require(store.currentSession)
        let saved = try #require(persistence.load())
        #expect(saved.user.username == "bob")
        #expect(saved.token == "token-bob")

        store.dismissPersistenceWarning(aliceWarning)
        #expect(!store.retryPersistenceWarning(aliceWarning))
        #expect(store.persistenceWarning == nil)
        #expect(store.currentSession?.id == active.id)
        #expect(persistence.load() == saved)

        persistence.setFailSave(true)
        let updated = UserProfile(
            id: "p-u-bob",
            displayName: "Bob Updated",
            kind: "standard"
        )
        #expect(store.updateProfile(updated, for: active.client))
        let stale = try #require(store.persistenceWarning)
        #expect(stale.kind == .staleProfile)
        #expect(stale.sessionID == active.id)
        #expect(persistence.load() == saved)
    }

    @Test("sign-out clears the warning and a stale retry cannot resurrect the signed-out session")
    func signOutFencesWarningActions() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let saved = try warningPersistedSession()
        let stub = StubSession { _ in .init(json: warningMeJSON) }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved, failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )

        await store.validateRestoredSession()
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .staleProfile)

        store.signOut()
        #expect(store.currentSession == nil)
        #expect(store.notice == nil)
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load() == nil)

        persistence.setFailSave(false)
        store.dismissPersistenceWarning(warning)
        #expect(!store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load() == nil)
        let relaunched = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        #expect(relaunched.currentSession == nil)
        #expect(relaunched.persistenceWarning == nil)
    }

    @Test("expiry clears the warning and a stale retry cannot restore the expired session")
    func expiryFencesWarningActions() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let saved = try warningPersistedSession()
        let stub = StubSession { _ in .init(json: warningMeJSON) }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved, failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        await store.validateRestoredSession()
        let active = try #require(store.currentSession)
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .staleProfile)
        #expect(persistence.load() != nil)

        store.handleUnauthorized(for: active.client)
        #expect(store.currentSession == nil)
        #expect(store.notice == AppLanguage.strings.errors.unauthorized)
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load() == nil)

        persistence.setFailSave(false)
        store.dismissPersistenceWarning(warning)
        #expect(!store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == nil)
        #expect(store.notice == AppLanguage.strings.errors.unauthorized)
        #expect(persistence.load() == nil)
        let relaunched = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        #expect(relaunched.currentSession == nil)
        #expect(relaunched.persistenceWarning == nil)
    }

    @Test("sign-out clears a dismissed unsaved status and retired actions cannot restore it")
    func signOutClearsDismissedUnsavedStatus() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/login") == true {
                return .init(json: warningAuthJSON)
            }
            return .init(status: 204)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        _ = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "viewer",
            password: "password"
        )
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .unsavedSession)
        store.dismissPersistenceWarning(warning)
        #expect(store.persistenceWarning == nil)
        #expect(store.notice == AppLanguage.strings.errors.sessionNotSaved)

        store.signOut()
        #expect(store.currentSession == nil)
        #expect(store.notice == nil)
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load() == nil)

        persistence.setFailSave(false)
        store.dismissPersistenceWarning(warning)
        #expect(!store.retryPersistenceWarning(warning))
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load() == nil)
        let relaunched = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        #expect(relaunched.currentSession == nil)
        #expect(relaunched.notice == nil)
        #expect(relaunched.persistenceWarning == nil)
    }

    @Test("a validation save failure after sign-out does not publish a warning for the retired viewer")
    func staleValidationAfterSignOut() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let started = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let saved = try warningPersistedSession()
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/me") != true {
                return .init(status: 204)
            }
            started.continuation.finish()
            guard resume.wait(timeout: .now() + 5) == .success else {
                throw URLError(.timedOut)
            }
            return .init(json: warningMeJSON)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved, failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        let operation = Task { await store.validateRestoredSession() }
        for await _ in started.stream {}
        store.signOut()
        resume.signal()
        await operation.value

        #expect(store.currentSession == nil)
        #expect(store.notice == nil)
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load() == nil)
    }

    @Test("normal in-memory sessions keep persistence warnings absent")
    func normalSessionHasNoWarning() async throws {
        let environment = try WarningTestEnvironment()
        defer { environment.cleanUp() }
        let saved = try warningPersistedSession(displayName: "Old name")
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/me") == true {
                return .init(json: warningMeJSON)
            }
            return .init(status: 204)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: environment.offline
        )
        #expect(store.persistenceWarning == nil)

        await store.validateRestoredSession()
        #expect(store.persistenceWarning == nil)
        #expect(store.currentSession?.user.effectiveDisplayName == "Viewer")
        #expect(persistence.load()?.user.effectiveDisplayName == "Viewer")

        let active = try #require(store.currentSession)
        let updated = UserProfile(
            id: "p1",
            displayName: "Viewer Updated",
            kind: "standard"
        )
        #expect(store.updateProfile(updated, for: active.client))
        #expect(store.persistenceWarning == nil)
        #expect(persistence.load()?.user.profile == updated)
        #expect(store.notice == nil)
    }
}
