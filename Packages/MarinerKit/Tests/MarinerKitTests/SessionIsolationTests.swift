import Foundation
import Security
import Synchronization
import Testing
@testable import MarinerKit

@MainActor
@Suite("Session identity and removal recovery")
struct SessionIsolationTests {
    private static let auth = #"{"token":"reused","user":{"id":"u","username":"viewer","is_admin":false,"profile":{"id":"p","display_name":"Viewer","kind":"standard"}}}"#

    @Test("Same server, viewer and token still produce independent callback lifetimes")
    func staleCallbacks() async throws {
        let json = Self.auth
        let stub = StubSession { _ in .init(json: json) }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence()
        let store = SessionStore(persistence: persistence, session: stub.session)
        var changes: [(UUID?, UUID?)] = []
        store.onSessionChange = { changes.append(($0?.id, $1?.id)) }
        try await store.signIn(serverAddress: "server.test", username: "viewer", password: "pass")
        let first = try #require(store.currentSession)
        try await store.signIn(serverAddress: "server.test", username: "viewer", password: "pass")
        let second = try #require(store.currentSession)
        #expect(first.id != second.id)
        #expect(first.token == second.token)
        let profile = UserProfile(id: "p", displayName: "Edited", kind: "standard")
        store.handleUnauthorized(for: first.client)
        #expect(!store.updateProfile(profile, for: first.client))
        #expect(persistence.load()?.user.profile == second.user.profile)
        #expect(store.updateProfile(profile, for: second.client))
        #expect(store.currentSession?.id == second.id)
        #expect(persistence.load()?.user.profile == profile)
        #expect(changes.count == 2)
        #expect(changes.last?.0 == first.id)
        #expect(changes.last?.1 == second.id)
        store.handleUnauthorized(for: second.client)
        #expect(changes.count == 3)
        #expect(changes.last?.0 == second.id)
        #expect(changes.last?.1 == nil)
        #expect(store.currentSession == nil)
        #expect(persistence.load() == nil)
    }

    @Test("Explicit sign-out supersedes an unfinished login")
    func retiredLogin() async throws {
        let started = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let json = Self.auth
        let stub = StubSession { _ in
            started.continuation.finish()
            guard resume.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
            return .init(json: json)
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence()
        let store = SessionStore(persistence: persistence, session: stub.session)
        let operation = Task {
            try await store.signIn(serverAddress: "server.test", username: "viewer", password: "pass")
        }
        for await _ in started.stream {}
        store.signOut()
        resume.signal()
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(store.currentSession == nil)
        #expect(persistence.load() == nil)
    }

    @Test("A delayed restore cannot undo an edit made while validation was running")
    func validationAfterEdit() async throws {
        let started = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(AuthResponse.self, from: Data(Self.auth.utf8))
        let saved = PersistedSession(
            serverURL: try #require(URL(string: "https://server.test")),
            token: response.token, deviceToken: nil, user: response.user
        )
        let persistence = InMemorySessionPersistence(initial: saved)
        let stub = StubSession { _ in
            started.continuation.finish()
            guard resume.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
            return .init(json: #"{"id":"u","username":"viewer","is_admin":false,"profile":{"id":"p","display_name":"Old","kind":"standard"}}"#)
        }
        defer { stub.invalidate() }
        let store = SessionStore(persistence: persistence, session: stub.session)
        let active = try #require(store.currentSession)
        let operation = Task { await store.validateRestoredSession() }
        for await _ in started.stream {}
        let edit = UserProfile(id: "p", displayName: "Edited", kind: "standard")
        #expect(store.updateProfile(edit, for: active.client))
        resume.signal()
        await operation.value
        #expect(store.currentSession?.user.profile == edit)
        #expect(persistence.load()?.user.profile == edit)
    }

    @Test("Deletion failure prevents restore across launches until removal or a successful replacement",
          arguments: [false, true])
    func failedDeletion(replace: Bool) async throws {
        let record = TestRecord()
        let service = UUID().uuidString
        func persistence() -> KeychainSessionPersistence {
            KeychainSessionPersistence(service: service, account: "test", record: record)
        }
        let json = Self.auth
        let stub = StubSession { _ in .init(json: json) }
        defer { stub.invalidate() }
        let store = SessionStore(persistence: persistence(), session: stub.session)
        try await store.signIn(serverAddress: "server.test", username: "viewer", password: "pass")
        #expect(persistence().load() != nil)
        record.locked.withLock { $0 = true }
        store.handleUnauthorized()
        #expect(record.read() != nil)
        let relaunched = SessionStore(persistence: persistence(), session: stub.session)
        #expect(relaunched.currentSession == nil)
        try await relaunched.signIn(serverAddress: "other.test", username: "viewer", password: "pass")
        #expect(relaunched.notice != nil)
        #expect(persistence().load() == nil)
        record.locked.withLock { $0 = false }
        if replace {
            try await relaunched.signIn(serverAddress: "other.test", username: "viewer", password: "pass")
            #expect(persistence().load()?.serverURL.host == "other.test")
        } else {
            #expect(persistence().load() == nil)
            #expect(record.read() == nil)
        }
        persistence().clear()
    }
}

private final class TestRecord: SessionRecord {
    let locked = Mutex(false)
    private let data = Mutex<Data?>(nil)

    func read() -> Data? { data.withLock { $0 } }
    func write(_ value: Data) throws {
        if locked.withLock({ $0 }) { throw KeychainError(status: errSecInteractionNotAllowed) }
        data.withLock { $0 = value }
    }
    func delete() -> OSStatus {
        if locked.withLock({ $0 }) { return errSecInteractionNotAllowed }
        data.withLock { $0 = nil }
        return errSecSuccess
    }
}
