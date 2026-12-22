import Foundation
import Testing
@testable import MarinerKit

private func deviceJSON(
    id: String,
    name: String?,
    activeSessions: Int = 1,
    sessions: Int = 1,
    lastSeen: Int = 1700000000
) -> String {
    let nameValue = name.map { "\"\($0)\"" } ?? "null"
    return #"{"id":"\#(id)","kind":"web","label":null,"name":\#(nameValue),"platform":"iOS","browser":null,"active_session_count":\#(activeSessions),"session_count":\#(sessions),"last_seen_at":\#(lastSeen)}"#
}

private func deviceList(_ entries: [String]) -> String {
    "[" + entries.joined(separator: ",") + "]"
}

@Suite("DevicesStore ownership", .timeLimit(.minutes(1)))
@MainActor
struct DevicesStoreOwnershipTests {
    @Test("device writes refresh the authoritative server listing")
    func devicesWritesRefreshAuthoritativeServerState() async throws {
        let initial = deviceList([
            deviceJSON(id: "d1", name: "Old", activeSessions: 1, sessions: 1, lastSeen: 100),
            deviceJSON(id: "d2", name: "Other", activeSessions: 2, sessions: 3, lastSeen: 200),
            deviceJSON(id: "d3", name: "Phone", activeSessions: 0, sessions: 1, lastSeen: 150),
        ])
        let renamed = deviceList([
            deviceJSON(id: "d1", name: "Renamed", activeSessions: 1, sessions: 1, lastSeen: 100),
            deviceJSON(id: "d2", name: "Other", activeSessions: 2, sessions: 3, lastSeen: 200),
            deviceJSON(id: "d3", name: "Phone", activeSessions: 0, sessions: 1, lastSeen: 150),
            deviceJSON(id: "d4", name: "Remote", activeSessions: 1, sessions: 1, lastSeen: 300),
        ])
        let merged = deviceList([
            deviceJSON(id: "d1", name: "Renamed", activeSessions: 5, sessions: 9, lastSeen: 999),
            deviceJSON(id: "d3", name: "Phone", activeSessions: 0, sessions: 1, lastSeen: 150),
            deviceJSON(id: "d4", name: "Remote", activeSessions: 1, sessions: 1, lastSeen: 300),
        ])
        let revoked = deviceList([
            deviceJSON(id: "d1", name: "Renamed", activeSessions: 5, sessions: 9, lastSeen: 999),
            deviceJSON(id: "d3", name: "Phone", activeSessions: 0, sessions: 0, lastSeen: 150),
            deviceJSON(id: "d4", name: "Remote", activeSessions: 1, sessions: 1, lastSeen: 300),
            deviceJSON(id: "d5", name: "New", activeSessions: 1, sessions: 1, lastSeen: 400),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        await store.load(client: mariner)
        #expect(store.devices.map(\.displayName) == ["Old", "Other", "Phone"])

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/devices/d1" && method == "PATCH" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path == "/api/v1/me/devices" && method == "GET" {
                return .init(json: renamed)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        #expect(await store.rename(id: "d1", name: "Renamed", client: mariner))
        #expect(store.devices.map(\.displayName) == ["Renamed", "Other", "Phone", "Remote"])
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/devices/d2/merge" && method == "POST" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path == "/api/v1/me/devices" && method == "GET" {
                return .init(json: merged)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        #expect(await store.merge(id: "d2", into: "d1", client: mariner))
        #expect(store.devices.map(\.id) == ["d1", "d3", "d4"])
        let target = store.devices[0]
        #expect(target.activeSessionCount == 5)
        #expect(target.sessionCount == 9)
        #expect(target.lastSeenAt == 999)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/devices/d3/revoke" && method == "POST" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path == "/api/v1/me/devices" && method == "GET" {
                return .init(json: revoked)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        #expect(await store.revoke(id: "d3", client: mariner))
        #expect(store.devices.map(\.id) == ["d1", "d3", "d4", "d5"])
        #expect(store.devices[1].activeSessionCount == 0)
        #expect(store.devices[1].sessionCount == 0)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("a failed post-mutation refresh preserves the populated device list")
    func devicesFailedRefreshPreservesPopulatedList() async throws {
        let initial = deviceList([deviceJSON(id: "d1", name: "TV")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        await store.load(client: mariner)

        stub.setHandler { request in
            if request.httpMethod == "PATCH" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 422, json: viewerInvalidBody("refresh failed"))
        }
        #expect(await store.rename(id: "d1", name: "Renamed", client: mariner) == false)
        #expect(store.devices.map(\.displayName) == ["TV"])
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired && !store.isLoading)
    }

    @Test("a mutation refresh supersedes a stale in-flight listing")
    func devicesMutationRefreshSupersedesStaleLoad() async throws {
        let initial = deviceList([deviceJSON(id: "d1", name: "Old")])
        let stale = deviceList([
            deviceJSON(id: "d1", name: "Old"),
            deviceJSON(id: "d2", name: "Remote"),
        ])
        let authoritative = deviceList([deviceJSON(id: "d1", name: "Renamed")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        await store.load(client: mariner)

        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: stale)) }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { request in
            if request.httpMethod == "PATCH" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.httpMethod == "GET" {
                return .init(json: authoritative)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        #expect(await store.rename(id: "d1", name: "Renamed", client: mariner))
        #expect(store.devices.map(\.displayName) == ["Renamed"])
        #expect(!store.isLoading)
        barrier.release()
        await refresh.value
        #expect(store.devices.map(\.displayName) == ["Renamed"])
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("a devices reload supersedes the initial listing")
    func devicesReloadSupersedesInitialLoad() async throws {
        let barrier = ResponseBarrier()
        let old = deviceJSON(id: "d1", name: "Old")
        let stub = StubSession { _ in barrier.hold(.init(json: deviceList([old]))) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        let initial = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let fresh = deviceList([
            deviceJSON(id: "d1", name: "Fresh"),
            deviceJSON(id: "d2", name: "Other"),
        ])
        stub.setHandler { _ in .init(json: fresh) }
        await store.load(client: mariner)
        #expect(store.devices.map(\.displayName) == ["Fresh", "Other"])
        #expect(!store.isLoading)
        barrier.release()
        await initial.value
        #expect(store.devices.map(\.displayName) == ["Fresh", "Other"])
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("a superseded devices load cannot publish stale errors or expiry",
          arguments: [401, 422])
    func devicesSupersededLoad(status: Int) async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in
            barrier.hold(.init(
                status: status,
                json: status == 401 ? viewerUnauthorizedJSON : viewerInvalidJSON
            ))
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        let stale = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { _ in .init(json: deviceList([deviceJSON(id: "d2", name: "Fresh")])) }
        await store.load(client: mariner)
        barrier.release()
        await stale.value
        #expect(store.devices.map(\.id) == ["d2"])
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("cancelled devices loads preserve data and publish no error")
    func devicesLoadCancellation() async throws {
        let initial = deviceJSON(id: "d1", name: "TV")
        let stub = StubSession { _ in .init(json: deviceList([initial])) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        await store.load(client: mariner)

        let barrier = ResponseBarrier()
        stub.setHandler { _ in
            barrier.hold(.init(json: deviceList([deviceJSON(id: "d2", name: "New")])))
        }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value
        #expect(store.devices.map(\.id) == ["d1"])
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)

        let initialBarrier = ResponseBarrier()
        let initialStub = StubSession { _ in
            initialBarrier.hold(.init(json: deviceList([initial])))
        }
        defer { initialStub.invalidate() }
        let freshStore = DevicesStore()
        let initialMariner = try viewerTestClient(initialStub)
        let first = Task { await freshStore.load(client: initialMariner) }
        await initialBarrier.waitForRequest()
        first.cancel()
        initialBarrier.release()
        await first.value
        #expect(freshStore.devices.isEmpty)
        #expect(freshStore.errorMessage == nil && !freshStore.authExpired && !freshStore.isLoading)
    }

    @Test("a cancelled device mutation publishes no error and leaves the list unchanged")
    func devicesMutationCancellation() async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            if request.httpMethod == "PATCH" {
                return barrier.hold(.init(status: 204, headers: [:], body: Data()))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        let task = Task { await store.rename(id: "d1", name: "New", client: mariner) }
        await barrier.waitForRequest()
        task.cancel()
        barrier.release()
        #expect(await task.value == false)
        #expect(store.devices.isEmpty)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("DevicesStore keeps populated data, fails mutations cleanly and recovers expiry")
    func devicesFailureAndAuthorization() async throws {
        let initial = deviceList([deviceJSON(id: "d1", name: "TV")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        await store.load(client: mariner)

        stub.setHandler { _ in
            .init(status: 422, json: viewerInvalidBody("load failed"))
        }
        await store.load(client: mariner)
        #expect(store.devices.map(\.displayName) == ["TV"])
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired && !store.isLoading)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        await store.load(client: mariner)
        #expect(store.devices.map(\.displayName) == ["TV"])
        #expect(store.errorMessage != nil && store.authExpired && !store.isLoading)

        stub.setHandler { _ in .init(json: initial) }
        await store.load(client: mariner)
        #expect(!store.authExpired && store.errorMessage == nil)

        stub.setHandler { _ in
            .init(status: 422, json: viewerInvalidBody("rename rejected"))
        }
        #expect(await store.rename(id: "d1", name: "New", client: mariner) == false)
        #expect(store.devices.map(\.displayName) == ["TV"])
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        #expect(await store.revoke(id: "d1", client: mariner) == false)
        #expect(store.devices.map(\.id) == ["d1"])
        #expect(store.authExpired && store.errorMessage == nil && !store.isLoading)
    }

    @Test("a late device mutation success cannot clear a newer 401 through a follow-up refresh")
    func devicesLateMutationCannotClearExpiry() async throws {
        let initial = deviceList([deviceJSON(id: "d1", name: "TV")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        await store.load(client: mariner)

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            if request.httpMethod == "PATCH" {
                return barrier.hold(.init(status: 204, headers: [:], body: Data()))
            }
            return .init(status: 401, json: viewerUnauthorizedJSON)
        }
        let mutation = Task { await store.rename(id: "d1", name: "Renamed", client: mariner) }
        await barrier.waitForRequest()
        await store.load(client: mariner)
        #expect(store.authExpired)
        let log = RequestLog()
        stub.setHandler { request in
            log.append(request)
            return .init(json: deviceList([deviceJSON(id: "d1", name: "Renamed")]))
        }
        barrier.release()
        #expect(await mutation.value == false)
        #expect(store.authExpired)
        #expect(store.devices.map(\.displayName) == ["TV"])
        #expect(log.requests.isEmpty)

        await store.load(client: mariner)
        #expect(!store.authExpired && store.errorMessage == nil)
        #expect(store.devices.map(\.displayName) == ["Renamed"])
    }

    @Test("a late device mutation cannot revive a session expiry cleared by a later refresh")
    func devicesLateMutationAfterRecovery() async throws {
        let initial = deviceList([deviceJSON(id: "d1", name: "TV")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        await store.load(client: mariner)

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            if request.httpMethod == "PATCH" {
                return barrier.hold(.init(status: 204, headers: [:], body: Data()))
            }
            return .init(status: 401, json: viewerUnauthorizedJSON)
        }
        let mutation = Task { await store.rename(id: "d1", name: "Renamed", client: mariner) }
        await barrier.waitForRequest()
        await store.load(client: mariner)
        #expect(store.authExpired)
        let recovered = deviceList([deviceJSON(id: "d1", name: "Renamed")])
        stub.setHandler { _ in .init(json: recovered) }
        await store.load(client: mariner)
        #expect(!store.authExpired)
        barrier.release()
        #expect(await mutation.value)
        #expect(!store.authExpired && store.errorMessage == nil && !store.isLoading)
        #expect(store.devices.map(\.displayName) == ["Renamed"])
    }
}
