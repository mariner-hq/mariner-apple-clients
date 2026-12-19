import Foundation
import Security
import Synchronization
import Testing
@testable import MarinerKit

@MainActor
@Suite("Session identity and removal recovery")
struct SessionIsolationTests {
    nonisolated private static let auth = #"{"token":"reused","user":{"id":"u","username":"viewer","is_admin":false,"profile":{"id":"p","display_name":"Viewer","kind":"standard"}}}"#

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
        let firstDownloads = try #require(store.downloads)
        try await store.signIn(serverAddress: "server.test", username: "viewer", password: "pass")
        let second = try #require(store.currentSession)
        let secondDownloads = try #require(store.downloads)
        #expect(firstDownloads.isInvalidated)
        #expect(firstDownloads !== secondDownloads)
        store.signOut(for: first.client)
        #expect(!secondDownloads.isInvalidated)
        #expect(first.id != second.id)
        #expect(first.token == second.token)
        let profile = UserProfile(id: "p", displayName: "Edited", kind: "standard")
        store.handleUnauthorized(for: first.client)
        #expect(!store.updateProfile(profile, for: first.client))
        #expect(persistence.load()?.user.profile == second.user.profile)
        #expect(store.updateProfile(profile, for: second.client))
        #expect(store.currentSession?.id == second.id)
        #expect(store.downloads === secondDownloads)
        #expect(persistence.load()?.user.profile == profile)
        #expect(changes.count == 2)
        #expect(changes.last?.0 == first.id)
        #expect(changes.last?.1 == second.id)
        store.handleUnauthorized(for: second.client)
        #expect(secondDownloads.isInvalidated)
        #expect(store.downloads == nil)
        #expect(changes.count == 3)
        #expect(changes.last?.0 == second.id)
        #expect(changes.last?.1 == nil)
        #expect(store.currentSession == nil)
        #expect(persistence.load() == nil)
    }

    @Test("Replacement and expiry preserve media; logout fences rapid re-login")
    func offlineLifetimes() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        let stub = StubSession { _ in .init(json: Self.auth) }
        defer {
            stub.invalidate()
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let persistence = InMemorySessionPersistence()
        let offline = SessionDownloads(root: root, defaults: defaults)
        let store = SessionStore(persistence: persistence, session: stub.session, offline: offline)
        func login() async throws -> DownloadsStore {
            try await store.signIn(serverAddress: "server.test", username: "viewer", password: "pass")
            return try #require(store.downloads)
        }
        let first = try await login()
        let folder = first.directory.appendingPathComponent("movie")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("copy.mp4")
        try Data("movie".utf8).write(to: file)
        let second = try await login()
        await second.restoreLocalCopies()
        #expect(second.localURL(for: "movie") != nil)
        let active = try #require(store.currentSession)
        store.handleUnauthorized(for: active.client)
        #expect(second.localFiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        let third = try await login()
        await third.restoreLocalCopies()
        #expect(third.localURL(for: "movie") != nil)
        store.signOut()
        #expect(third.isInvalidated)
        #expect(third.localFiles.isEmpty)
        let fourth = try await login()
        await fourth.restoreLocalCopies()
        #expect(fourth.errorMessage == nil)
        #expect(fourth.localFiles.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Unverified cleanup is reported and retried manually or before relaunch restore",
          arguments: [false, true])
    func removalRecovery(relaunch: Bool) async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        let stub = StubSession { _ in .init(json: Self.auth) }
        defer {
            stub.invalidate()
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        func login() async throws -> SessionStore {
            let store = SessionStore(persistence: InMemorySessionPersistence(), session: stub.session,
                                     offline: SessionDownloads(root: root, defaults: defaults))
            try await store.signIn(serverAddress: "server.test", username: "viewer", password: "pass")
            return store
        }
        let store = try await login()
        let old = try #require(store.downloads)
        try Data("blocked".utf8).write(to: root)
        store.signOut()
        await store.removalTask?.value
        #expect(store.offlineRemovalFailed)
        #expect(old.isInvalidated)
        try FileManager.default.removeItem(at: root)
        let folder = old.directory.appendingPathComponent("movie")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("copy.mp4")
        try Data("movie".utf8).write(to: file)
        if relaunch {
            let fresh = try await login()
            let downloads = try #require(fresh.downloads)
            await downloads.restoreLocalCopies()
            #expect(downloads.errorMessage == nil)
            #expect(downloads.localFiles.isEmpty)
        } else {
            store.retryOfflineRemoval()
            await store.removalTask?.value
            #expect(!store.offlineRemovalFailed)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Sign-out removes offline resume data and a retired store cannot recreate it")
    func offlineResumeSignOut() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        let stub = StubSession { _ in .init(json: Self.auth) }
        defer {
            stub.invalidate()
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let store = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        try await store.signIn(serverAddress: "server.test", username: "viewer", password: "pass")
        let first = try #require(store.downloads)
        let folder = first.directory.appendingPathComponent("movie", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("movie".utf8).write(to: folder.appendingPathComponent("d1.mp4"))
        await first.restoreLocalCopies()
        #expect(first.localDownloadID(for: "movie") == "d1")
        #expect(await first.saveLocalResume(downloadID: "d1", itemID: "movie", position: 40, duration: 100))
        let resume = folder.appendingPathComponent(OfflineRepository.resumeFileName(for: "d1"))
        #expect(FileManager.default.fileExists(atPath: resume.path))
        let active = try #require(store.currentSession)
        store.handleUnauthorized(for: active.client)
        #expect(first.isInvalidated)
        #expect(!(await first.saveLocalResume(
            downloadID: "d1", itemID: "movie", position: 60, duration: 100
        )))
        #expect(FileManager.default.fileExists(atPath: resume.path))
        try await store.signIn(serverAddress: "server.test", username: "viewer", password: "pass")
        let second = try #require(store.downloads)
        await second.restoreLocalCopies()
        #expect(second.localResume(for: "d1", itemID: "movie")?.positionSeconds == 40)
        store.signOut()
        await store.removalTask?.value
        #expect(!store.offlineRemovalFailed)
        #expect(!FileManager.default.fileExists(atPath: resume.path))
        #expect(!FileManager.default.fileExists(atPath: second.directory.path))
        #expect(!(await second.saveLocalResume(
            downloadID: "d1", itemID: "movie", position: 60, duration: 100
        )))
        #expect(!FileManager.default.fileExists(atPath: second.directory.path))
    }

    @Test("Artwork and API requests bypass cached responses; room streams outlive REST deadlines")
    func cacheIsolation() async throws {
        let url = try #require(URL(string: "https://server.test/mount"))
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: "art")
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: url, token: "viewer", session: stub.session)
        _ = try await client.fetchImageData(path: "/art")
        let artwork = try #require(log.requests.first)
        let events = try client.partyEventsRequest(id: "room")
        #expect(events.timeoutInterval >= 120)
        for request in [artwork, try client.makeRequest(endpoint: .home), events] {
            #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
            #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        }
        let rest = URLSession.mariner()
        let stream = client.longLivedSession()
        defer { rest.invalidateAndCancel(); stream.invalidateAndCancel() }
        #expect(rest.configuration.urlCache == nil)
        #expect(stream.configuration.urlCache == nil)
        #expect(stream.configuration.timeoutIntervalForResource >= 3600)
        let policy = try #require(stream.delegate as? MarinerRedirectPolicy)
        let redirected = try client.makeRequest(endpoint: .home)
        #expect(policy.redirect(redirected, from: artwork.url, original: artwork)?
            .value(forHTTPHeaderField: "Authorization") == "Bearer viewer")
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
