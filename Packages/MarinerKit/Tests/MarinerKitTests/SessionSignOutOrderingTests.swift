import Foundation
import Testing
@testable import MarinerKit

private final class SessionSignOutGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        let pending = lock.withLock {
            opened = true
            let current = waiters
            waiters.removeAll()
            return current
        }
        for continuation in pending {
            continuation.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                if opened { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }
}

private final class SessionSignOutLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var values: [String] {
        lock.withLock { storage }
    }

    func append(_ value: String) {
        lock.withLock { storage.append(value) }
    }
}

@MainActor
@Suite("Session sign-out ordering")
struct SessionSignOutOrderingTests {
    private func persisted(
        token: String = "old-token",
        deviceToken: String = "old-device"
    ) -> PersistedSession {
        PersistedSession(
            serverURL: URL(string: "http://mariner.test:7797")!,
            token: token,
            deviceToken: deviceToken,
            user: User(
                id: "u1",
                username: "viewer",
                displayName: "Viewer",
                isAdmin: false,
                profile: UserProfile(id: "p1", displayName: "Viewer", kind: "standard")
            )
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), "Timed out waiting for condition")
    }

    @Test("sign-out clears local state immediately and orders authenticated release before logout")
    func ordering() async throws {
        let log = RequestLog()
        let order = SessionSignOutLog()
        let gate = SessionSignOutGate()
        defer { gate.open() }
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/hls/hls-1":
                order.append("release")
                return .init(status: 204, body: Data())
            case "/api/v1/auth/logout":
                order.append("logout")
                return .init(status: 204, body: Data())
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence(initial: persisted())
        let store = SessionStore(persistence: persistence, session: stub.session)
        let active = try #require(store.currentSession)
        var teardownSessions: [UUID] = []
        store.onSessionTeardown = { outgoing in
            teardownSessions.append(outgoing.id)
            return Task {
                try? await outgoing.client.endHlsSession(
                    sessionId: "hls-1",
                    clientSessionId: "reader-1"
                )
                await gate.wait()
                order.append("cleanup-finished")
            }
        }

        store.signOut()

        #expect(store.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(store.notice == nil)
        #expect(teardownSessions == [active.id])
        try await waitUntil { order.values.contains("release") }
        try await Task.sleep(for: .milliseconds(40))
        #expect(order.values == ["release"])
        #expect(log.requests.isEmpty == false)
        #expect(log.requests.contains { $0.url?.path == "/api/v1/auth/logout" } == false)

        gate.open()
        try await waitUntil { order.values.contains("logout") }
        #expect(order.values == ["release", "cleanup-finished", "logout"])
        try await waitUntil {
            log.requests.contains { $0.url?.path == "/api/v1/auth/logout" }
        }
        let requests = log.requests
        #expect(requests.count == 2)
        #expect(requests.map { $0.url?.path } == [
            "/api/v1/hls/hls-1",
            "/api/v1/auth/logout",
        ])
        for request in requests {
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer old-token")
            #expect(request.value(forHTTPHeaderField: "X-Mariner-Device") == "old-device")
        }
    }

    @Test("failed cleanup and failed logout still complete local sign-out")
    func failure() async throws {
        let log = RequestLog()
        let order = SessionSignOutLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/hls/hls-1":
                order.append("release-failed")
                return .init(status: 500, json: #"{"code":"server_error","message":"failed"}"#)
            case "/api/v1/auth/logout":
                order.append("logout-failed")
                return .init(status: 503, json: #"{"code":"unavailable","message":"retry"}"#)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence(initial: persisted())
        let store = SessionStore(persistence: persistence, session: stub.session)
        _ = try #require(store.currentSession)
        store.onSessionTeardown = { outgoing in
            Task {
                try? await outgoing.client.endHlsSession(
                    sessionId: "hls-1",
                    clientSessionId: "reader-1"
                )
                order.append("cleanup-finished")
            }
        }

        store.signOut()
        #expect(store.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(store.notice == nil)
        try await waitUntil { log.requests.count == 2 }
        #expect(order.values == ["release-failed", "cleanup-finished", "logout-failed"])
        try await Task.sleep(for: .milliseconds(30))
        #expect(store.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(store.notice == nil)
    }

    @Test("stalled cleanup reaches logout after the bounded wait without blocking sign-out")
    func timeout() async throws {
        let log = RequestLog()
        let order = SessionSignOutLog()
        let gate = SessionSignOutGate()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/auth/logout" {
                order.append("logout")
                return .init(status: 204, body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer {
            gate.open()
            stub.invalidate()
        }
        let persistence = InMemorySessionPersistence(initial: persisted())
        let store = SessionStore(persistence: persistence, session: stub.session)
        store.signOutCleanupTimeout = .milliseconds(80)
        _ = try #require(store.currentSession)
        store.onSessionTeardown = { _ in
            Task {
                await gate.wait()
                order.append("late-cleanup")
            }
        }
        let clock = ContinuousClock()
        let started = clock.now

        store.signOut()

        #expect(store.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(store.notice == nil)
        try await Task.sleep(for: .milliseconds(20))
        #expect(log.requests.isEmpty)
        try await waitUntil(timeout: .seconds(1)) {
            log.requests.contains { $0.url?.path == "/api/v1/auth/logout" }
        }
        #expect(clock.now - started < .milliseconds(800))
        #expect(order.values == ["logout"])
        gate.open()
        try await waitUntil { order.values == ["logout", "late-cleanup"] }
        #expect(log.requests.count == 1)
    }

    @Test("delayed logout stays scoped to the outgoing client across rapid re-login")
    func replacement() async throws {
        let log = RequestLog()
        let order = SessionSignOutLog()
        let gate = SessionSignOutGate()
        defer { gate.open() }
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/auth/login":
                return .init(
                    headers: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "mariner_device=new-device; Path=/",
                    ],
                    json: #"{"token":"new-token","user":{"id":"u1","username":"viewer","is_admin":false,"profile":{"id":"p1","display_name":"Viewer","kind":"standard"}}}"#
                )
            case "/api/v1/auth/logout":
                order.append("old-logout")
                return .init(status: 204, body: Data())
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence(initial: persisted())
        let store = SessionStore(persistence: persistence, session: stub.session)
        let first = try #require(store.currentSession)
        var teardownCount = 0
        store.onSessionTeardown = { _ in
            teardownCount += 1
            return Task {
                await gate.wait()
                order.append("old-cleanup")
            }
        }

        store.signOut()
        #expect(store.currentSession == nil)
        _ = try await store.signIn(
            serverAddress: "mariner.test:7797",
            username: "viewer",
            password: "pass"
        )
        let replacement = try #require(store.currentSession)
        #expect(replacement.token == "new-token")
        #expect(persistence.load()?.token == "new-token")
        store.signOut(for: first.client)
        #expect(store.currentSession?.id == replacement.id)
        #expect(teardownCount == 1)

        gate.open()
        try await waitUntil { order.values.contains("old-logout") }
        #expect(order.values == ["old-cleanup", "old-logout"])
        let logout = try #require(log.requests.first { $0.url?.path == "/api/v1/auth/logout" })
        #expect(logout.value(forHTTPHeaderField: "Authorization") == "Bearer old-token")
        #expect(logout.value(forHTTPHeaderField: "X-Mariner-Device") == "old-device")
        #expect(store.currentSession?.id == replacement.id)
        #expect(persistence.load()?.token == "new-token")
    }
}
