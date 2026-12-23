import Foundation
import Security
import Testing
@testable import MarinerKit

final class FailingSessionPersistence: SessionPersistence, @unchecked Sendable {
    private struct State {
        var stored: PersistedSession?
        var failSave: Bool
        var failClear: Bool
        var saveCount = 0
        var clearCount = 0
    }

    private let lock = NSLock()
    private var state: State

    init(initial: PersistedSession? = nil, failSave: Bool = false, failClear: Bool = false) {
        state = State(stored: initial, failSave: failSave, failClear: failClear)
    }

    func load() -> PersistedSession? {
        lock.withLock { state.stored }
    }

    func save(_ session: PersistedSession) throws {
        let shouldFail = lock.withLock {
            state.saveCount += 1
            return state.failSave
        }
        if shouldFail {
            throw KeychainError(status: errSecInteractionNotAllowed)
        }
        lock.withLock { state.stored = session }
    }

    func clear() {
        lock.withLock {
            state.clearCount += 1
            if !state.failClear { state.stored = nil }
        }
    }

    var saveCount: Int { lock.withLock { state.saveCount } }
    var clearCount: Int { lock.withLock { state.clearCount } }

    func setFailSave(_ fail: Bool) {
        lock.withLock { state.failSave = fail }
    }

    func setFailClear(_ fail: Bool) {
        lock.withLock { state.failClear = fail }
    }
}

private final class ScriptedSessionRecord: SessionRecord, @unchecked Sendable {
    private struct State {
        var data: Data?
        var writeError: Error?
        var deleteStatus: OSStatus = errSecSuccess
        var readLocked = false
        var deleteCount = 0
        var writeCount = 0
    }

    private let lock = NSLock()
    private var state: State

    init(data: Data? = nil) {
        state = State(data: data)
    }

    func read() -> Data? {
        lock.withLock { state.readLocked ? nil : state.data }
    }

    func write(_ value: Data) throws {
        let error = lock.withLock {
            state.writeCount += 1
            return state.writeError
        }
        if let error { throw error }
        lock.withLock { state.data = value }
    }

    func delete() -> OSStatus {
        lock.withLock {
            state.deleteCount += 1
            if state.deleteStatus == errSecSuccess { state.data = nil }
            return state.deleteStatus
        }
    }

    var data: Data? { lock.withLock { state.data } }
    var deleteCount: Int { lock.withLock { state.deleteCount } }
    var writeCount: Int { lock.withLock { state.writeCount } }

    func setWriteError(_ error: Error?) { lock.withLock { state.writeError = error } }
    func setDeleteStatus(_ status: OSStatus) { lock.withLock { state.deleteStatus = status } }
    func setReadLocked(_ locked: Bool) { lock.withLock { state.readLocked = locked } }
}

private let sessionAuthJSON = """
{"token":"token-1","user":{"id":"u1","username":"viewer","display_name":"Viewer","is_admin":false,"profile":{"id":"p1","display_name":"Viewer","kind":"standard"}}}
"""
private let sessionMeJSON = """
{"id":"u1","username":"viewer","display_name":"Viewer","is_admin":false,"profile":{"id":"p1","display_name":"Viewer","kind":"standard"}}
"""

@MainActor
@Suite("Session persistence failures")
struct SessionPersistenceFailureTests {
    private static func session(
        token: String = "token-1",
        displayName: String = "Old name"
    ) throws -> PersistedSession {
        PersistedSession(
            serverURL: try #require(URL(string: "https://media.example.com")),
            token: token,
            deviceToken: nil,
            user: User(
                id: "u1",
                username: "viewer",
                displayName: displayName,
                isAdmin: false,
                profile: UserProfile(id: "p1", displayName: displayName, kind: "standard")
            )
        )
    }

    @Test("sign-in save failure keeps the session usable while clear is attempted and relaunch is signed out")
    func signInSaveFailure() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let stub = StubSession { _ in .init(json: sessionAuthJSON) }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(failSave: true)
        let offline = SessionDownloads(root: root, defaults: defaults)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: offline
        )

        let user = try await store.signIn(
            serverAddress: "https://media.example.com",
            username: "viewer",
            password: "password"
        )

        #expect(user.username == "viewer")
        let active = try #require(store.currentSession)
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .unsavedSession)
        #expect(warning.sessionID == active.id)
        #expect(store.currentSession?.user.username == "viewer")
        #expect(store.currentSession?.token == "token-1")
        #expect(store.downloads != nil)
        #expect(store.notice != nil)
        #expect(persistence.saveCount == 1)
        #expect(persistence.clearCount == 1)
        #expect(persistence.load() == nil)
        store.clearNotice()
        #expect(store.notice == nil)
        #expect(store.persistenceWarning == warning)

        let relaunched = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        #expect(relaunched.currentSession == nil)
        #expect(relaunched.notice == nil)
        #expect(relaunched.persistenceWarning == nil)
    }

    @Test("blank credentials are rejected before network or persistence writes")
    func blankCredentials() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let stub = StubSession()
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(failSave: false)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )

        await #expect(throws: MarinerError.server(
            status: 400,
            code: "invalid_input",
            message: AppLanguage.strings.login.enterCredentials
        )) {
            _ = try await store.signIn(
                serverAddress: "https://media.example.com",
                username: "  ",
                password: "password"
            )
        }
        #expect(store.currentSession == nil)
        #expect(persistence.saveCount == 0)
        #expect(persistence.clearCount == 0)
    }

    @Test("profile update save failure keeps the edit in memory while the persisted profile stays old")
    func profileUpdateSaveFailure() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let saved = try Self.session(displayName: "Old name")
        let stub = StubSession()
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved, failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        let updated = UserProfile(
            id: "p1",
            displayName: "New name",
            kind: "standard",
            themeId: "paper"
        )
        let active = try #require(store.currentSession)

        #expect(store.updateProfile(updated, for: active.client))
        #expect(store.currentSession?.user.profile == updated)
        #expect(persistence.load()?.user.profile == saved.user.profile)
        #expect(persistence.saveCount == 1)
        #expect(store.notice != nil)
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .staleProfile)
        #expect(warning.sessionID == active.id)

        #expect(!store.updateProfile(
            UserProfile(id: "other", displayName: "Nope", kind: "standard"),
            for: active.client
        ))
        #expect(persistence.saveCount == 1)
        #expect(store.currentSession?.user.profile == updated)
        #expect(store.persistenceWarning == warning)
    }

    @Test("validation save failure refreshes memory while relaunch falls back to the persisted profile")
    func validationSaveFailure() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let saved = try Self.session(displayName: "Old name")
        let stub = StubSession { _ in .init(json: sessionMeJSON) }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved, failSave: true)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        let originalIdentity = try #require(store.currentSession).id

        await store.validateRestoredSession()

        #expect(store.currentSession?.id == originalIdentity)
        #expect(store.currentSession?.user.effectiveDisplayName == "Viewer")
        #expect(persistence.load()?.user.displayName == "Old name")
        #expect(persistence.saveCount == 1)
        let warning = try #require(store.persistenceWarning)
        #expect(warning.kind == .staleProfile)
        #expect(warning.sessionID == originalIdentity)
        #expect(store.notice == nil)

        let relaunched = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        #expect(relaunched.currentSession?.user.effectiveDisplayName == "Old name")
        #expect(relaunched.persistenceWarning == nil)
    }

    @Test("validation signs out when the server returns a different account")
    func validationMismatchedUserExpires() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let saved = try Self.session()
        let stub = StubSession { _ in
            .init(json: #"{"id":"u2","username":"other","display_name":"Other","is_admin":false,"profile":{"id":"p2","display_name":"Other","kind":"standard"}}"#)
        }
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )

        await store.validateRestoredSession()

        #expect(store.currentSession == nil)
        #expect(store.notice == AppLanguage.strings.errors.unauthorized)
        #expect(persistence.load() == nil)
    }

    @Test("sign out for the current client clears the restored session and persistence")
    func signOutForCurrentClient() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let saved = try Self.session()
        let stub = StubSession()
        defer { stub.invalidate() }
        let persistence = FailingSessionPersistence(initial: saved)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        let session = try #require(store.currentSession)

        store.signOut(for: session.client)

        #expect(store.currentSession == nil)
        #expect(store.notice == nil)
        #expect(persistence.load() == nil)
    }

    @Test("corrupt persisted state is cleared and a later save restores normally")
    func corruptRecordClears() throws {
        let record = ScriptedSessionRecord(data: Data("not-json".utf8))
        let service = "coverage." + UUID().uuidString
        let persistence = KeychainSessionPersistence(
            service: service,
            account: "test",
            record: record
        )
        defer {
            record.setDeleteStatus(errSecSuccess)
            persistence.clear()
        }

        #expect(persistence.load() == nil)
        #expect(record.data == nil)
        #expect(record.deleteCount == 1)

        let saved = try Self.session(token: "token-2")
        try persistence.save(saved)
        #expect(record.writeCount == 1)
        #expect(try #require(persistence.load()) == saved)
        #expect(record.deleteCount == 1)
    }

    @Test("locked transient read presents signed out without clearing the saved record")
    func lockedReadIsTransient() throws {
        let saved = try Self.session()
        let record = ScriptedSessionRecord(data: try JSONEncoder().encode(saved))
        let service = "coverage." + UUID().uuidString
        let persistence = KeychainSessionPersistence(
            service: service,
            account: "test",
            record: record
        )
        defer {
            record.setDeleteStatus(errSecSuccess)
            persistence.clear()
        }
        record.setReadLocked(true)

        #expect(persistence.load() == nil)
        #expect(record.data != nil)
        #expect(record.deleteCount == 0)

        record.setReadLocked(false)
        #expect(try #require(persistence.load()) == saved)
        #expect(record.deleteCount == 0)
    }

    @Test("failed deletion keeps a fail-closed removal intent until a later clear succeeds")
    func failedClearBlocksRestoreUntilRetried() throws {
        let saved = try Self.session()
        let record = ScriptedSessionRecord(data: try JSONEncoder().encode(saved))
        record.setDeleteStatus(errSecInteractionNotAllowed)
        let service = "coverage." + UUID().uuidString
        let persistence = KeychainSessionPersistence(
            service: service,
            account: "test",
            record: record
        )
        defer {
            record.setDeleteStatus(errSecSuccess)
            persistence.clear()
        }

        persistence.clear()
        #expect(record.deleteCount == 1)
        #expect(record.data != nil)
        #expect(persistence.load() == nil)
        #expect(record.deleteCount == 2)
        #expect(record.data != nil)

        record.setDeleteStatus(errSecSuccess)
        #expect(persistence.load() == nil)
        #expect(record.deleteCount == 3)
        #expect(record.data == nil)

        try persistence.save(try Self.session(token: "token-3"))
        #expect(persistence.load()?.token == "token-3")
    }

    @Test("write failure propagates without clearing pending removal, and a later successful write clears it")
    func writeFailureAndPendingRemoval() throws {
        let old = try Self.session(token: "old")
        let oldData = try JSONEncoder().encode(old)
        let record = ScriptedSessionRecord(data: oldData)
        let service = "coverage." + UUID().uuidString
        let persistence = KeychainSessionPersistence(
            service: service,
            account: "test",
            record: record
        )
        defer {
            record.setDeleteStatus(errSecSuccess)
            persistence.clear()
        }
        record.setWriteError(KeychainError(status: errSecInteractionNotAllowed))

        do {
            try persistence.save(try Self.session(token: "failed"))
            Issue.record("expected write failure to propagate")
        } catch let error as KeychainError {
            #expect(error.status == errSecInteractionNotAllowed)
        } catch {
            Issue.record("unexpected write error: \(error)")
        }
        #expect(record.data == oldData)
        #expect(record.writeCount == 1)

        record.setDeleteStatus(errSecInteractionNotAllowed)
        persistence.clear()
        #expect(record.deleteCount == 1)
        let pendingFailureKeyPresent = persistence.load() == nil
        #expect(pendingFailureKeyPresent)
        #expect(record.deleteCount == 2)

        record.setWriteError(nil)
        let replacement = try Self.session(token: "replacement")
        try persistence.save(replacement)
        #expect(record.data != nil)
        #expect(try #require(persistence.load()) == replacement)
        #expect(record.deleteCount == 2)
    }
}
