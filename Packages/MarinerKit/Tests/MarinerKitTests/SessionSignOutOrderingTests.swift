import Foundation
import Testing
@testable import MarinerKit

private final class SessionSignOutGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var blockedWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func open() {
        let pending: [CheckedContinuation<Void, Never>] = lock.withLock {
            opened = true
            let current = Array(waiters.values)
            waiters.removeAll()
            let blocked = Array(blockedWaiters.values)
            blockedWaiters.removeAll()
            return current + blocked
        }
        for continuation in pending {
            continuation.resume()
        }
    }

    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let outcome: (resumeNow: Bool, blocked: [CheckedContinuation<Void, Never>]) = lock.withLock {
                    if opened || Task.isCancelled { return (true, []) }
                    waiters[id] = continuation
                    let pending = Array(blockedWaiters.values)
                    blockedWaiters.removeAll()
                    return (false, pending)
                }
                if outcome.resumeNow {
                    continuation.resume()
                }
                for waiter in outcome.blocked {
                    waiter.resume()
                }
            }
        } onCancel: {
            let continuation = lock.withLock { waiters.removeValue(forKey: id) }
            continuation?.resume()
        }
    }

    func waitForBlockedWaiter() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    if opened || !waiters.isEmpty || Task.isCancelled { return true }
                    blockedWaiters[id] = continuation
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            let continuation = lock.withLock { blockedWaiters.removeValue(forKey: id) }
            continuation?.resume()
        }
    }

    var isBlocked: Bool {
        lock.withLock { !opened && !waiters.isEmpty }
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

private final class SessionSignOutEvent: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var cancelled: Set<UUID> = []

    func signal() {
        let resuming: [CheckedContinuation<Void, Error>] = lock.withLock {
            signaled = true
            let current = Array(waiters.values)
            waiters.removeAll()
            return current
        }
        for continuation in resuming {
            continuation.resume()
        }
    }

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let outcome: Int = lock.withLock {
                    if signaled { return 0 }
                    if cancelled.remove(id) != nil || Task.isCancelled { return 1 }
                    waiters[id] = continuation
                    return 2
                }
                switch outcome {
                case 0:
                    continuation.resume()
                case 1:
                    continuation.resume(throwing: CancellationError())
                default:
                    break
                }
            }
        } onCancel: {
            let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
                if let existing = waiters.removeValue(forKey: id) {
                    return existing
                }
                if !signaled { cancelled.insert(id) }
                return nil
            }
            continuation?.resume(throwing: CancellationError())
        }
    }
}

/// Controlled monotonic deadline replacement for deterministic sign-out wait tests.
private final class SessionSignOutDeadlineClock: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let count: Int
        let continuation: CheckedContinuation<Void, Never>
    }

    private enum StartOutcome {
        case waiting
        case cancelled
    }

    private let lock = NSLock()
    private var recordedTimeouts: [Duration] = []
    private var pending: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var cancelledIDs: Set<UUID> = []
    private var started = 0
    private var cancelled = 0
    private var finished = 0
    private var startWaiters: [Waiter] = []
    private var cancellationWaiters: [Waiter] = []
    private var finishWaiters: [Waiter] = []

    var timeouts: [Duration] {
        lock.withLock { recordedTimeouts }
    }

    var pendingCount: Int {
        lock.withLock { pending.count }
    }

    var cancelledCount: Int {
        lock.withLock { cancelled }
    }

    var finishedCount: Int {
        lock.withLock { finished }
    }

    func sleep(for timeout: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let outcome: StartOutcome = lock.withLock {
                    recordedTimeouts.append(timeout)
                    started += 1
                    if cancelledIDs.remove(id) != nil || Task.isCancelled {
                        cancelled += 1
                        return .cancelled
                    }
                    pending[id] = continuation
                    return .waiting
                }
                resumeStartWaiters()
                resumeCancellationWaiters()
                if outcome == .cancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            self.cancel(id)
        }
    }

    private func cancel(_ id: UUID) {
        let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
            if let pending = pending.removeValue(forKey: id) {
                cancelled += 1
                return pending
            }
            cancelledIDs.insert(id)
            return nil
        }
        if let continuation {
            continuation.resume(throwing: CancellationError())
            resumeCancellationWaiters()
        }
    }

    func fireDeadline() {
        let continuations: [CheckedContinuation<Void, Error>] = lock.withLock {
            let values = Array(pending.values)
            pending.removeAll()
            finished += values.count
            return values
        }
        for continuation in continuations {
            continuation.resume()
        }
        resumeFinishWaiters()
    }

    func waitForStart(count: Int = 1) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    if started >= count || Task.isCancelled { return true }
                    startWaiters.append(Waiter(id: id, count: count, continuation: continuation))
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            self.removeWaiter(id: id)
        }
    }

    func waitForCancellation(count: Int = 1) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    if cancelled >= count || Task.isCancelled { return true }
                    cancellationWaiters.append(Waiter(id: id, count: count, continuation: continuation))
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            self.removeWaiter(id: id)
        }
    }

    func waitForFinish(count: Int = 1) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    if finished >= count || Task.isCancelled { return true }
                    finishWaiters.append(Waiter(id: id, count: count, continuation: continuation))
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            self.removeWaiter(id: id)
        }
    }

    private func removeWaiter(id: UUID) {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            if let index = startWaiters.firstIndex(where: { $0.id == id }) {
                return startWaiters.remove(at: index).continuation
            }
            if let index = cancellationWaiters.firstIndex(where: { $0.id == id }) {
                return cancellationWaiters.remove(at: index).continuation
            }
            if let index = finishWaiters.firstIndex(where: { $0.id == id }) {
                return finishWaiters.remove(at: index).continuation
            }
            return nil
        }
        continuation?.resume()
    }

    private func resumeStartWaiters() {
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            var resumable: [CheckedContinuation<Void, Never>] = []
            var remaining: [Waiter] = []
            for waiter in startWaiters {
                if started >= waiter.count {
                    resumable.append(waiter.continuation)
                } else {
                    remaining.append(waiter)
                }
            }
            startWaiters = remaining
            return resumable
        }
        for continuation in ready {
            continuation.resume()
        }
    }

    private func resumeCancellationWaiters() {
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            var resumable: [CheckedContinuation<Void, Never>] = []
            var remaining: [Waiter] = []
            for waiter in cancellationWaiters {
                if cancelled >= waiter.count {
                    resumable.append(waiter.continuation)
                } else {
                    remaining.append(waiter)
                }
            }
            cancellationWaiters = remaining
            return resumable
        }
        for continuation in ready {
            continuation.resume()
        }
    }

    private func resumeFinishWaiters() {
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            var resumable: [CheckedContinuation<Void, Never>] = []
            var remaining: [Waiter] = []
            for waiter in finishWaiters {
                if finished >= waiter.count {
                    resumable.append(waiter.continuation)
                } else {
                    remaining.append(waiter)
                }
            }
            finishWaiters = remaining
            return resumable
        }
        for continuation in ready {
            continuation.resume()
        }
    }
}

@MainActor
@Suite("Session sign-out ordering", .timeLimit(.minutes(1)))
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

    @Test("sign-out clears local state immediately and orders authenticated release before logout")
    func ordering() async throws {
        let log = RequestLog()
        let order = SessionSignOutLog()
        let gate = SessionSignOutGate()
        let clock = SessionSignOutDeadlineClock()
        let releaseHandled = SessionSignOutEvent()
        let logoutHandled = SessionSignOutEvent()
        defer { gate.open() }
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/hls/hls-1":
                order.append("release")
                releaseHandled.signal()
                return .init(status: 204, body: Data())
            case "/api/v1/auth/logout":
                order.append("logout")
                logoutHandled.signal()
                return .init(status: 204, body: Data())
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence(initial: persisted())
        let store = SessionStore(persistence: persistence, session: stub.session)
        store.signOutCleanupSleep = { try await clock.sleep(for: $0) }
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
        await clock.waitForStart()
        #expect(clock.timeouts == [.seconds(2)])
        try await releaseHandled.wait()
        await gate.waitForBlockedWaiter()
        #expect(order.values == ["release"])
        #expect(log.requests.contains { $0.url?.path == "/api/v1/auth/logout" } == false)
        #expect(clock.pendingCount == 1)

        gate.open()
        try await logoutHandled.wait()
        await clock.waitForCancellation()
        #expect(clock.cancelledCount == 1)
        #expect(clock.finishedCount == 0)
        #expect(order.values == ["release", "cleanup-finished", "logout"])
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
        let clock = SessionSignOutDeadlineClock()
        let logoutHandled = SessionSignOutEvent()
        let stub = StubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/hls/hls-1":
                order.append("release-failed")
                return .init(status: 500, json: #"{"code":"server_error","message":"failed"}"#)
            case "/api/v1/auth/logout":
                order.append("logout-failed")
                logoutHandled.signal()
                return .init(status: 503, json: #"{"code":"unavailable","message":"retry"}"#)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence(initial: persisted())
        let store = SessionStore(persistence: persistence, session: stub.session)
        store.signOutCleanupSleep = { try await clock.sleep(for: $0) }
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
        try await logoutHandled.wait()
        #expect(log.requests.count == 2)
        #expect(order.values == ["release-failed", "cleanup-finished", "logout-failed"])
        await clock.waitForCancellation()
        #expect(clock.cancelledCount == 1)
        #expect(clock.finishedCount == 0)
        await Task.yield()
        #expect(store.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(store.notice == nil)
    }

    @Test("stalled cleanup reaches logout at the configured deadline once while teardown stays blocked")
    func timeout() async throws {
        let log = RequestLog()
        let order = SessionSignOutLog()
        let gate = SessionSignOutGate()
        let clock = SessionSignOutDeadlineClock()
        let logoutHandled = SessionSignOutEvent()
        let lateCleanupHandled = SessionSignOutEvent()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/auth/logout" {
                order.append("logout")
                logoutHandled.signal()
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
        #expect(store.signOutCleanupTimeout == .seconds(2))
        store.signOutCleanupTimeout = .milliseconds(80)
        store.signOutCleanupSleep = { try await clock.sleep(for: $0) }
        _ = try #require(store.currentSession)
        store.onSessionTeardown = { _ in
            Task {
                await gate.wait()
                order.append("late-cleanup")
                lateCleanupHandled.signal()
            }
        }

        store.signOut()

        #expect(store.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(store.notice == nil)
        await clock.waitForStart()
        #expect(clock.timeouts == [.milliseconds(80)])
        await gate.waitForBlockedWaiter()
        #expect(gate.isBlocked)
        #expect(log.requests.isEmpty)
        #expect(order.values.isEmpty)
        #expect(clock.pendingCount == 1)
        #expect(clock.cancelledCount == 0)

        clock.fireDeadline()
        await clock.waitForFinish()
        try await logoutHandled.wait()
        #expect(clock.finishedCount == 1)
        #expect(clock.cancelledCount == 0)
        #expect(gate.isBlocked)
        #expect(log.requests.count == 1)
        #expect(order.values == ["logout"])

        gate.open()
        try await lateCleanupHandled.wait()
        #expect(order.values == ["logout", "late-cleanup"])
        for _ in 0..<3 {
            await Task.yield()
        }
        #expect(log.requests.count == 1)
        #expect(clock.finishedCount == 1)
        #expect(clock.cancelledCount == 0)
    }

    @Test("delayed logout stays scoped to the outgoing client across rapid re-login")
    func replacement() async throws {
        let log = RequestLog()
        let order = SessionSignOutLog()
        let gate = SessionSignOutGate()
        let clock = SessionSignOutDeadlineClock()
        let oldLogoutHandled = SessionSignOutEvent()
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
                oldLogoutHandled.signal()
                return .init(status: 204, body: Data())
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence(initial: persisted())
        let store = SessionStore(persistence: persistence, session: stub.session)
        store.signOutCleanupSleep = { try await clock.sleep(for: $0) }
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
        await clock.waitForStart()
        #expect(clock.timeouts == [.seconds(2)])
        #expect(clock.pendingCount == 1)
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
        #expect(log.requests.contains { $0.url?.path == "/api/v1/auth/logout" } == false)
        await gate.waitForBlockedWaiter()

        gate.open()
        try await oldLogoutHandled.wait()
        await clock.waitForCancellation()
        #expect(clock.cancelledCount == 1)
        #expect(clock.finishedCount == 0)
        #expect(order.values == ["old-cleanup", "old-logout"])
        let logoutRequests = log.requests.filter { $0.url?.path == "/api/v1/auth/logout" }
        #expect(logoutRequests.count == 1)
        let logout = try #require(logoutRequests.first)
        #expect(logout.value(forHTTPHeaderField: "Authorization") == "Bearer old-token")
        #expect(logout.value(forHTTPHeaderField: "X-Mariner-Device") == "old-device")
        #expect(store.currentSession?.id == replacement.id)
        #expect(persistence.load()?.token == "new-token")
    }
}
