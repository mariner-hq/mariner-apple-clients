import Foundation
import Testing
@testable import MarinerKit

private let viewerUnauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#
private let viewerInvalidJSON = #"{"code":"invalid","message":"request failed"}"#
private let viewerMissingJSON = #"{"code":"not_found","message":"missing"}"#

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

private func statsJSON(plays: Int) -> String {
    #"{"total_watched_seconds":60,"total_completed_items":1,"total_plays":\#(plays),"monthly":[]}"#
}

private func profileJSON(displayName: String) -> String {
    #"{"id":"p1","display_name":"\#(displayName)","kind":"standard"}"#
}

private func intPreferenceJSON(
    key: String,
    value: Int,
    source: String = "default",
    section: String = "playback"
) -> String {
    #"{"key":"\#(key)","value":\#(value),"source":"\#(source)","kind":"int","section":"\#(section)","options":[],"hidden":false,"min":0,"max":30}"#
}

private func boolPreferenceJSON(
    key: String,
    value: Bool,
    source: String = "default",
    section: String = "playback",
    hidden: Bool = false
) -> String {
    #"{"key":"\#(key)","value":\#(value),"source":"\#(source)","kind":"bool","section":"\#(section)","options":[],"hidden":\#(hidden)}"#
}

private func stringPreferenceJSON(
    key: String,
    value: String,
    source: String = "default",
    section: String = "subtitles"
) -> String {
    #"{"key":"\#(key)","value":"\#(value)","source":"\#(source)","kind":"oneof","section":"\#(section)","options":["off","always"],"hidden":false}"#
}

private func preferencesJSON(_ entries: [String]) -> String {
    #"{"preferences":[\#(entries.joined(separator: ","))]}"#
}

private func appliedPreferenceJSON(
    key: String,
    value: String,
    source: String = "profile"
) -> String {
    #"{"key":"\#(key)","value":\#(value),"source":"\#(source)","applied":true}"#
}

@Suite("Account, device and preference store ownership", .timeLimit(.minutes(1)))
@MainActor
struct ViewerStoreOwnershipTests {
    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(
            baseURL: URL(string: "http://mariner.test")!,
            token: "token",
            session: stub.session
        )
    }

    // MARK: - DevicesStore

    @Test("device writes refresh the authoritative server listing")
    func devicesWritesRefreshAuthoritativeServerState() async {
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
        let mariner = client(stub)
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
    func devicesFailedRefreshPreservesPopulatedList() async {
        let initial = deviceList([deviceJSON(id: "d1", name: "TV")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = DevicesStore()
        await store.load(client: mariner)

        stub.setHandler { request in
            if request.httpMethod == "PATCH" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 422, json: #"{"code":"invalid","message":"refresh failed"}"#)
        }
        #expect(await store.rename(id: "d1", name: "Renamed", client: mariner) == false)
        #expect(store.devices.map(\.displayName) == ["TV"])
        #expect(store.errorMessage == "refresh failed" && !store.authExpired && !store.isLoading)
    }

    @Test("a mutation refresh supersedes a stale in-flight listing")
    func devicesMutationRefreshSupersedesStaleLoad() async {
        let initial = deviceList([deviceJSON(id: "d1", name: "Old")])
        let stale = deviceList([
            deviceJSON(id: "d1", name: "Old"),
            deviceJSON(id: "d2", name: "Remote"),
        ])
        let authoritative = deviceList([deviceJSON(id: "d1", name: "Renamed")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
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
    func devicesReloadSupersedesInitialLoad() async {
        let barrier = ResponseBarrier()
        let old = deviceJSON(id: "d1", name: "Old")
        let stub = StubSession { _ in barrier.hold(.init(json: deviceList([old]))) }
        defer { stub.invalidate() }
        let mariner = client(stub)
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
    func devicesSupersededLoad(status: Int) async {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in
            barrier.hold(.init(
                status: status,
                json: status == 401 ? viewerUnauthorizedJSON : viewerInvalidJSON
            ))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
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
    func devicesLoadCancellation() async {
        let initial = deviceJSON(id: "d1", name: "TV")
        let stub = StubSession { _ in .init(json: deviceList([initial])) }
        defer { stub.invalidate() }
        let mariner = client(stub)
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
        let first = Task { await freshStore.load(client: client(initialStub)) }
        await initialBarrier.waitForRequest()
        first.cancel()
        initialBarrier.release()
        await first.value
        #expect(freshStore.devices.isEmpty)
        #expect(freshStore.errorMessage == nil && !freshStore.authExpired && !freshStore.isLoading)
    }

    @Test("a cancelled device mutation publishes no error and leaves the list unchanged")
    func devicesMutationCancellation() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            if request.httpMethod == "PATCH" {
                return barrier.hold(.init(status: 204, headers: [:], body: Data()))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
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
    func devicesFailureAndAuthorization() async {
        let initial = deviceList([deviceJSON(id: "d1", name: "TV")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = DevicesStore()
        await store.load(client: mariner)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"load failed"}"#)
        }
        await store.load(client: mariner)
        #expect(store.devices.map(\.displayName) == ["TV"])
        #expect(store.errorMessage == "load failed" && !store.authExpired && !store.isLoading)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        await store.load(client: mariner)
        #expect(store.devices.map(\.displayName) == ["TV"])
        #expect(store.errorMessage != nil && store.authExpired && !store.isLoading)

        stub.setHandler { _ in .init(json: initial) }
        await store.load(client: mariner)
        #expect(!store.authExpired && store.errorMessage == nil)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"rename rejected"}"#)
        }
        #expect(await store.rename(id: "d1", name: "New", client: mariner) == false)
        #expect(store.devices.map(\.displayName) == ["TV"])
        #expect(store.errorMessage == "rename rejected" && !store.authExpired)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        #expect(await store.revoke(id: "d1", client: mariner) == false)
        #expect(store.devices.map(\.id) == ["d1"])
        #expect(store.authExpired && store.errorMessage == nil && !store.isLoading)
    }

    @Test("a late device mutation success cannot clear a newer 401 through a follow-up refresh")
    func devicesLateMutationCannotClearExpiry() async {
        let initial = deviceList([deviceJSON(id: "d1", name: "TV")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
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
    func devicesLateMutationAfterRecovery() async {
        let initial = deviceList([deviceJSON(id: "d1", name: "TV")])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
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

    // MARK: - PreferencesStore

    @Test("a preferences refresh keeps a concurrent set beside an unrelated remote preference")
    func preferencesRefreshKeepsSet() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
        ])
        let stale = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
            stringPreferenceJSON(key: "subtitles.default_mode", value: "off"),
        ])
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/preferences" && method == "GET" {
                return barrier.hold(.init(json: stale))
            }
            if path == "/api/v1/me/preferences/playback.next_up_wait" && method == "PUT" {
                return .init(json: appliedPreferenceJSON(
                    key: "playback.next_up_wait",
                    value: "20"
                ))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        stub.setHandler { _ in .init(json: initial) }
        await store.load(client: mariner)
        let next = store.visiblePreferences[0]

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/preferences" && method == "GET" {
                return barrier.hold(.init(json: stale))
            }
            if path == "/api/v1/me/preferences/playback.next_up_wait" && method == "PUT" {
                return .init(json: appliedPreferenceJSON(
                    key: "playback.next_up_wait",
                    value: "20"
                ))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        await store.set(next, value: .number(20), client: mariner)
        #expect(store.preferences[0].intValue == 20)
        #expect(store.preferences[0].source == "profile")
        #expect(store.savingKeys.isEmpty)

        barrier.release()
        await refresh.value
        #expect(store.preferences.map(\.key) == [
            "playback.next_up_wait",
            "playback.autoplay_next",
            "subtitles.default_mode",
        ])
        #expect(store.preferences[0].intValue == 20)
        #expect(store.preferences[0].source == "profile")
        #expect(store.preferences[1].boolValue == false)
        #expect(store.preferences[2].stringValue == "off")
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("a preferences reset rollback keeps a concurrent set and unrelated remote preference")
    func preferencesResetRefreshKeepsConcurrentSet() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 20, source: "profile"),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
        ])
        let refreshed = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
            stringPreferenceJSON(key: "subtitles.default_mode", value: "off"),
        ])
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/preferences" && method == "GET" {
                return barrier.hold(.init(json: refreshed))
            }
            if path == "/api/v1/me/preferences/playback.next_up_wait" && method == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path == "/api/v1/me/preferences/playback.autoplay_next" && method == "PUT" {
                return .init(json: appliedPreferenceJSON(
                    key: "playback.autoplay_next",
                    value: "true"
                ))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        stub.setHandler { _ in .init(json: initial) }
        await store.load(client: mariner)
        let next = store.visiblePreferences[0]
        let autoplay = store.visiblePreferences[1]

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/preferences" && method == "GET" {
                return barrier.hold(.init(json: refreshed))
            }
            if path == "/api/v1/me/preferences/playback.next_up_wait" && method == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if path == "/api/v1/me/preferences/playback.autoplay_next" && method == "PUT" {
                return .init(json: appliedPreferenceJSON(
                    key: "playback.autoplay_next",
                    value: "true"
                ))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        let reset = Task { await store.reset(next, client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isLoading && store.savingKeys == ["playback.next_up_wait"])

        await store.set(autoplay, value: .bool(true), client: mariner)
        #expect(store.preferences[1].boolValue == true)
        #expect(store.preferences[1].source == "profile")
        #expect(store.savingKeys == ["playback.next_up_wait"])

        barrier.release()
        await reset.value
        #expect(store.preferences.map(\.key) == [
            "playback.next_up_wait",
            "playback.autoplay_next",
            "subtitles.default_mode",
        ])
        #expect(store.preferences[0].intValue == 10)
        #expect(store.preferences[0].source == "default")
        #expect(store.preferences[1].boolValue == true)
        #expect(store.preferences[1].source == "profile")
        #expect(store.preferences[2].stringValue == "off")
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
        #expect(store.savingKeys.isEmpty)
    }

    @Test("a preferences reset refresh is not started after a newer 401")
    func preferencesResetAfterNewerExpiry() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 20, source: "profile"),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let pref = store.preferences[0]

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            if request.httpMethod == "DELETE" {
                return barrier.hold(.init(status: 204, headers: [:], body: Data()))
            }
            return .init(status: 401, json: viewerUnauthorizedJSON)
        }
        let reset = Task { await store.reset(pref, client: mariner) }
        await barrier.waitForRequest()
        await store.load(client: mariner)
        #expect(store.authExpired)
        let log = RequestLog()
        stub.setHandler { request in
            log.append(request)
            return .init(json: preferencesJSON([
                intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            ]))
        }
        barrier.release()
        await reset.value
        #expect(store.authExpired)
        #expect(store.preferences[0].intValue == 20)
        #expect(log.requests.isEmpty)
        #expect(store.savingKeys.isEmpty && !store.isLoading)

        await store.load(client: mariner)
        #expect(!store.authExpired && store.errorMessage == nil)
        #expect(store.preferences[0].intValue == 10)
    }

    @Test("a preferences reload supersedes the initial listing")
    func preferencesReloadSupersedesInitialLoad() async {
        let barrier = ResponseBarrier()
        let old = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
        ])
        let stub = StubSession { _ in barrier.hold(.init(json: old)) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        let initial = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        let fresh = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 20, source: "profile"),
            stringPreferenceJSON(key: "subtitles.default_mode", value: "off"),
        ])
        stub.setHandler { _ in .init(json: fresh) }
        await store.load(client: mariner)
        #expect(store.preferences.map(\.key) == [
            "playback.next_up_wait",
            "subtitles.default_mode",
        ])
        #expect(store.preferences[0].intValue == 20)
        #expect(!store.isLoading)
        barrier.release()
        await initial.value
        #expect(store.preferences[0].intValue == 20)
        #expect(store.preferences.count == 2)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("a superseded preferences load cannot publish stale errors or expiry",
          arguments: [401, 422])
    func preferencesSupersededLoad(status: Int) async {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in
            barrier.hold(.init(
                status: status,
                json: status == 401 ? viewerUnauthorizedJSON : viewerInvalidJSON
            ))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        let stale = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { _ in
            .init(json: preferencesJSON([
                intPreferenceJSON(key: "playback.next_up_wait", value: 15, source: "profile"),
            ]))
        }
        await store.load(client: mariner)
        barrier.release()
        await stale.value
        #expect(store.preferences.map(\.key) == ["playback.next_up_wait"])
        #expect(store.preferences[0].intValue == 15)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("cancelled preferences loads preserve data and publish no error")
    func preferencesLoadCancellation() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)

        let barrier = ResponseBarrier()
        stub.setHandler { _ in
            barrier.hold(.init(json: preferencesJSON([
                intPreferenceJSON(key: "playback.next_up_wait", value: 20, source: "profile"),
            ])))
        }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)

        let initialBarrier = ResponseBarrier()
        let initialStub = StubSession { _ in
            initialBarrier.hold(.init(json: initial))
        }
        defer { initialStub.invalidate() }
        let freshStore = PreferencesStore()
        let first = Task { await freshStore.load(client: client(initialStub)) }
        await initialBarrier.waitForRequest()
        first.cancel()
        initialBarrier.release()
        await first.value
        #expect(freshStore.preferences.isEmpty)
        #expect(freshStore.errorMessage == nil && !freshStore.authExpired && !freshStore.isLoading)
    }

    @Test("cancelled preferences writes and reset refresh publish no errors")
    func preferencesMutationCancellation() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let pref = store.preferences[0]

        let setBarrier = ResponseBarrier()
        stub.setHandler { _ in
            setBarrier.hold(.init(json: appliedPreferenceJSON(
                key: "playback.next_up_wait",
                value: "20"
            )))
        }
        let setTask = Task { await store.set(pref, value: .number(20), client: mariner) }
        await setBarrier.waitForRequest()
        #expect(store.savingKeys == ["playback.next_up_wait"])
        setTask.cancel()
        setBarrier.release()
        await setTask.value
        #expect(store.preferences[0].intValue == 10)
        #expect(store.savingKeys.isEmpty)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)

        let deleteBarrier = ResponseBarrier()
        stub.setHandler { _ in
            deleteBarrier.hold(.init(status: 204, headers: [:], body: Data()))
        }
        let resetTask = Task { await store.reset(pref, client: mariner) }
        await deleteBarrier.waitForRequest()
        #expect(store.savingKeys == ["playback.next_up_wait"])
        resetTask.cancel()
        deleteBarrier.release()
        await resetTask.value
        #expect(store.preferences[0].intValue == 10)
        #expect(store.savingKeys.isEmpty)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)

        let profiled = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 20, source: "profile"),
        ])
        let resetStore = PreferencesStore()
        let resetStub = StubSession { request in
            if request.httpMethod == "GET" {
                return .init(json: profiled)
            }
            return .init(status: 204, headers: [:], body: Data())
        }
        defer { resetStub.invalidate() }
        let resetMariner = client(resetStub)
        await resetStore.load(client: resetMariner)
        let resetPref = resetStore.preferences[0]
        let refreshBarrier = ResponseBarrier()
        resetStub.setHandler { request in
            if request.httpMethod == "GET" {
                return refreshBarrier.hold(.init(json: preferencesJSON([
                    intPreferenceJSON(key: "playback.next_up_wait", value: 10),
                ])))
            }
            return .init(status: 204, headers: [:], body: Data())
        }
        let refreshReset = Task { await resetStore.reset(resetPref, client: resetMariner) }
        await refreshBarrier.waitForRequest()
        refreshReset.cancel()
        refreshBarrier.release()
        await refreshReset.value
        #expect(resetStore.preferences[0].intValue == 20)
        #expect(resetStore.savingKeys.isEmpty)
        #expect(resetStore.errorMessage == nil && !resetStore.authExpired && !resetStore.isLoading)
    }

    @Test("preferences allow concurrent keys while the same key stays blocked")
    func preferencesConcurrentKeys() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
        ])
        let log = RequestLog()
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/preferences/playback.next_up_wait" && request.httpMethod == "PUT" {
                return barrier.hold(.init(json: appliedPreferenceJSON(
                    key: "playback.next_up_wait",
                    value: "20"
                )))
            }
            if path == "/api/v1/me/preferences/playback.autoplay_next" && request.httpMethod == "PUT" {
                return .init(json: appliedPreferenceJSON(
                    key: "playback.autoplay_next",
                    value: "true"
                ))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        stub.setHandler { _ in .init(json: initial) }
        await store.load(client: mariner)
        let next = store.preferences[0]
        let autoplay = store.preferences[1]

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            log.append(request)
            if path == "/api/v1/me/preferences/playback.next_up_wait" && request.httpMethod == "PUT" {
                return barrier.hold(.init(json: appliedPreferenceJSON(
                    key: "playback.next_up_wait",
                    value: "20"
                )))
            }
            if path == "/api/v1/me/preferences/playback.autoplay_next" && request.httpMethod == "PUT" {
                return .init(json: appliedPreferenceJSON(
                    key: "playback.autoplay_next",
                    value: "true"
                ))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        let first = Task { await store.set(next, value: .number(20), client: mariner) }
        await barrier.waitForRequest()
        #expect(store.savingKeys == ["playback.next_up_wait"])
        await store.set(autoplay, value: .bool(true), client: mariner)
        #expect(store.preferences[1].boolValue == true)
        #expect(store.savingKeys == ["playback.next_up_wait"])
        await store.set(next, value: .number(25), client: mariner)
        #expect(store.preferences[0].intValue == 10)
        let nextWrites = log.requests.filter {
            $0.url?.path == "/api/v1/me/preferences/playback.next_up_wait"
                && $0.httpMethod == "PUT"
        }
        #expect(nextWrites.count == 1)

        barrier.release()
        await first.value
        #expect(store.preferences[0].intValue == 20)
        #expect(store.preferences[0].source == "profile")
        #expect(store.savingKeys.isEmpty)
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }

    @Test("PreferencesStore keeps failed writes rolled back and owns authorization")
    func preferencesFailureAndAuthorization() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let pref = store.preferences[0]

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"load failed"}"#)
        }
        await store.load(client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage == "load failed" && !store.authExpired)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        await store.load(client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage != nil && store.authExpired)

        stub.setHandler { _ in .init(json: initial) }
        await store.load(client: mariner)
        #expect(!store.authExpired && store.errorMessage == nil)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"set rejected"}"#)
        }
        await store.set(pref, value: .number(20), client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage == "set rejected" && !store.authExpired)
        #expect(store.savingKeys.isEmpty)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"reset rejected"}"#)
        }
        await store.reset(pref, client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage == "reset rejected" && !store.authExpired)
        #expect(store.savingKeys.isEmpty)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        await store.set(pref, value: .number(20), client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.authExpired && store.errorMessage == nil)

        stub.setHandler { _ in .init(json: initial) }
        await store.load(client: mariner)
        #expect(!store.authExpired && store.errorMessage == nil)

        stub.setHandler { request in
            if request.httpMethod == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 422, json: #"{"code":"invalid","message":"refresh failed"}"#)
        }
        await store.reset(pref, client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage == "refresh failed" && !store.authExpired)
        #expect(store.savingKeys.isEmpty)

        stub.setHandler { request in
            if request.httpMethod == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 401, json: viewerUnauthorizedJSON)
        }
        await store.reset(pref, client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.authExpired && store.errorMessage != nil)
        #expect(store.savingKeys.isEmpty && !store.isLoading)
    }

    @Test("a preferences load 401 survives an older set success")
    func preferencesLoad401SurvivesSetSuccess() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let pref = store.preferences[0]

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            if request.httpMethod == "PUT" {
                return barrier.hold(.init(json: appliedPreferenceJSON(
                    key: "playback.next_up_wait",
                    value: "20"
                )))
            }
            return .init(status: 401, json: viewerUnauthorizedJSON)
        }
        let write = Task { await store.set(pref, value: .number(20), client: mariner) }
        await barrier.waitForRequest()
        await store.load(client: mariner)
        #expect(store.authExpired)
        barrier.release()
        await write.value
        #expect(store.preferences[0].intValue == 20)
        #expect(store.authExpired)

        stub.setHandler { _ in
            .init(json: preferencesJSON([
                intPreferenceJSON(key: "playback.next_up_wait", value: 20, source: "profile"),
            ]))
        }
        await store.load(client: mariner)
        #expect(!store.authExpired && store.errorMessage == nil)
    }

    @Test("a preferences set 401 survives an older refresh success")
    func preferencesSet401SurvivesLoadSuccess() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
        ])
        let stale = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
            stringPreferenceJSON(key: "subtitles.default_mode", value: "off"),
        ])
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let pref = store.preferences[0]

        stub.setHandler { request in
            if request.httpMethod == "PUT" {
                return .init(status: 401, json: viewerUnauthorizedJSON)
            }
            return barrier.hold(.init(json: stale))
        }
        let refresh = Task { await store.load(client: mariner) }
        await barrier.waitForRequest()
        await store.set(pref, value: .number(20), client: mariner)
        #expect(store.authExpired)
        barrier.release()
        await refresh.value
        #expect(store.preferences.map(\.key) == [
            "playback.next_up_wait",
            "playback.autoplay_next",
            "subtitles.default_mode",
        ])
        #expect(store.authExpired)

        stub.setHandler { _ in .init(json: initial) }
        await store.load(client: mariner)
        #expect(!store.authExpired && store.errorMessage == nil)
    }

    @Test("a late preferences set cannot clear a recovered session expiry")
    func preferencesLateSetAfterRecovery() async {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let pref = store.preferences[0]

        let barrier = ResponseBarrier()
        stub.setHandler { request in
            if request.httpMethod == "PUT" {
                return barrier.hold(.init(json: appliedPreferenceJSON(
                    key: "playback.next_up_wait",
                    value: "20"
                )))
            }
            return .init(status: 401, json: viewerUnauthorizedJSON)
        }
        let write = Task { await store.set(pref, value: .number(20), client: mariner) }
        await barrier.waitForRequest()
        await store.load(client: mariner)
        #expect(store.authExpired)
        stub.setHandler { _ in
            .init(json: preferencesJSON([
                intPreferenceJSON(key: "playback.next_up_wait", value: 20, source: "profile"),
            ]))
        }
        await store.load(client: mariner)
        #expect(!store.authExpired)
        barrier.release()
        await write.value
        #expect(!store.authExpired && store.errorMessage == nil && !store.isLoading)
        #expect(store.preferences[0].intValue == 20)
    }

    // MARK: - AccountStore

    @Test("a superseded stats load cannot publish stale errors or expiry",
          arguments: [401, 422])
    func accountStatsSupersededLoad(status: Int) async {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in
            barrier.hold(.init(
                status: status,
                json: status == 401 ? viewerUnauthorizedJSON : viewerInvalidJSON
            ))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()
        let stale = Task { await store.loadStats(client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { _ in .init(json: statsJSON(plays: 2)) }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 2)
        barrier.release()
        await stale.value
        #expect(store.stats?.totalPlays == 2)
        #expect(!store.authExpired)
    }

    @Test("an older stats response cannot overwrite a newer stats load")
    func accountStatsStaleSuccess() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in barrier.hold(.init(json: statsJSON(plays: 1))) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()
        let old = Task { await store.loadStats(client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { _ in .init(json: statsJSON(plays: 3)) }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 3)
        barrier.release()
        await old.value
        #expect(store.stats?.totalPlays == 3)
        #expect(!store.authExpired)
    }

    @Test("cancelled stats loads preserve current stats and publish no expiry")
    func accountStatsCancellation() async {
        let stub = StubSession { _ in .init(json: statsJSON(plays: 1)) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 1)

        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: statsJSON(plays: 2))) }
        let refresh = Task { await store.loadStats(client: mariner) }
        await barrier.waitForRequest()
        refresh.cancel()
        barrier.release()
        await refresh.value
        #expect(store.stats?.totalPlays == 1)
        #expect(!store.authExpired)

        let initialBarrier = ResponseBarrier()
        let initialStub = StubSession { _ in
            initialBarrier.hold(.init(json: statsJSON(plays: 1)))
        }
        defer { initialStub.invalidate() }
        let freshStore = AccountStore()
        let first = Task { await freshStore.loadStats(client: client(initialStub)) }
        await initialBarrier.waitForRequest()
        first.cancel()
        initialBarrier.release()
        await first.value
        #expect(freshStore.stats == nil && !freshStore.authExpired)
    }

    @Test("stats failures preserve populated stats and recovery clears expiry")
    func accountStatsFailureAndRecovery() async {
        let stub = StubSession { _ in .init(json: statsJSON(plays: 1)) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()
        await store.loadStats(client: mariner)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"stats failed"}"#)
        }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 1 && !store.authExpired)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 1 && store.authExpired)

        stub.setHandler { _ in .init(json: statsJSON(plays: 4)) }
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 4 && !store.authExpired)
    }

    @Test("account flows remain independently concurrent")
    func accountIndependentOperations() async {
        let profileBarrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/profile" && method == "PUT" {
                return profileBarrier.hold(.init(json: profileJSON(displayName: "Nour Updated")))
            }
            if path == "/api/v1/me/password" && method == "PUT" {
                return .init(json: #"{"status":"password_changed"}"#)
            }
            if path == "/api/v1/auth/pin-override" && method == "POST" {
                return .init(status: 200, headers: [:], body: Data())
            }
            if path == "/api/v1/me/stats" {
                return .init(json: statsJSON(plays: 3))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()
        let profile = Task {
            await store.saveProfile(displayName: "Nour Updated", avatarKey: "38", client: mariner)
        }
        await profileBarrier.waitForRequest()
        #expect(store.isSavingProfile)

        #expect(await store.changePassword(
            currentPassword: "old",
            newPassword: "new-password",
            client: mariner
        ))
        #expect(store.passwordNotice == AppStrings.english.account.passwordChanged)
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner))
        #expect(store.pinNotice == AppStrings.english.account.pinUnlocked)
        await store.loadStats(client: mariner)
        #expect(store.stats?.totalPlays == 3)
        #expect(store.isSavingProfile)

        profileBarrier.release()
        let updated = await profile.value
        #expect(updated?.displayName == "Nour Updated")
        #expect(!store.isSavingProfile && store.profileError == nil && !store.authExpired)
        #expect(store.passwordNotice == AppStrings.english.account.passwordChanged)
        #expect(store.pinNotice == AppStrings.english.account.pinUnlocked)
    }

    @Test("cancelled account mutations publish no errors or notices")
    func accountMutationCancellation() async {
        let profileBarrier = ResponseBarrier()
        let stub = StubSession { _ in
            profileBarrier.hold(.init(json: profileJSON(displayName: "Updated")))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()

        let profile = Task {
            await store.saveProfile(displayName: "Updated", avatarKey: nil, client: mariner)
        }
        await profileBarrier.waitForRequest()
        #expect(store.isSavingProfile)
        profile.cancel()
        profileBarrier.release()
        #expect(await profile.value == nil)
        #expect(!store.isSavingProfile && store.profileError == nil && !store.authExpired)

        let passwordBarrier = ResponseBarrier()
        stub.setHandler { _ in
            passwordBarrier.hold(.init(json: #"{"status":"password_changed"}"#))
        }
        let change = Task {
            await store.changePassword(
                currentPassword: "old",
                newPassword: "new-password",
                client: mariner
            )
        }
        await passwordBarrier.waitForRequest()
        #expect(store.isChangingPassword)
        change.cancel()
        passwordBarrier.release()
        #expect(await change.value == false)
        #expect(!store.isChangingPassword && store.passwordError == nil)
        #expect(store.passwordNotice == nil && !store.authExpired)

        let pinBarrier = ResponseBarrier()
        stub.setHandler { _ in
            pinBarrier.hold(.init(status: 200, headers: [:], body: Data()))
        }
        let pin = Task {
            await store.unlockRestrictedContent(pin: "1234", client: mariner)
        }
        await pinBarrier.waitForRequest()
        #expect(store.isUnlockingPin)
        pin.cancel()
        pinBarrier.release()
        #expect(await pin.value == false)
        #expect(!store.isUnlockingPin && store.pinError == nil)
        #expect(store.pinNotice == nil && !store.authExpired)
    }

    @Test("PIN rejections map typed 401/422 errors without expiring the session")
    func accountPinRejections() async {
        let stub = StubSession { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"invalid pin"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner) == false)
        #expect(store.pinError == AppStrings.english.account.pinError)
        #expect(!store.authExpired)

        stub.setHandler { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"incorrect PIN"}"#)
        }
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner) == false)
        #expect(store.pinError == AppStrings.english.account.pinError)
        #expect(!store.authExpired)

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"PIN service unavailable"}"#)
        }
        #expect(await store.unlockRestrictedContent(pin: "1234", client: mariner) == false)
        #expect(store.pinError == "PIN service unavailable")
        #expect(!store.authExpired)
    }

    @Test("a late profile success cannot clear a newer session expiry")
    func accountProfileExpiryOwnership() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/profile" {
                return barrier.hold(.init(json: profileJSON(displayName: "Updated")))
            }
            if path == "/api/v1/me/stats" {
                return .init(status: 401, json: viewerUnauthorizedJSON)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()
        let save = Task {
            await store.saveProfile(displayName: "Updated", avatarKey: nil, client: mariner)
        }
        await barrier.waitForRequest()
        await store.loadStats(client: mariner)
        #expect(store.authExpired)
        barrier.release()
        let updated = await save.value
        #expect(updated?.displayName == "Updated")
        #expect(store.authExpired && store.profileError == nil)

        stub.setHandler { _ in .init(json: statsJSON(plays: 4)) }
        await store.loadStats(client: mariner)
        #expect(!store.authExpired && store.stats?.totalPlays == 4)
    }

    @Test("a late password success cannot clear a newer session expiry")
    func accountPasswordExpiryOwnership() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/password" {
                return barrier.hold(.init(json: #"{"status":"password_changed"}"#))
            }
            if path == "/api/v1/me/stats" {
                return .init(status: 401, json: viewerUnauthorizedJSON)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()
        let change = Task {
            await store.changePassword(
                currentPassword: "old",
                newPassword: "new-password",
                client: mariner
            )
        }
        await barrier.waitForRequest()
        await store.loadStats(client: mariner)
        #expect(store.authExpired)
        barrier.release()
        #expect(await change.value)
        #expect(store.passwordNotice == AppStrings.english.account.passwordChanged)
        #expect(store.authExpired)

        stub.setHandler { _ in .init(json: statsJSON(plays: 2)) }
        await store.loadStats(client: mariner)
        #expect(!store.authExpired)
    }

    @Test("a late PIN success cannot clear a newer session expiry")
    func accountPinExpiryOwnership() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/auth/pin-override" {
                return barrier.hold(.init(status: 200, headers: [:], body: Data()))
            }
            if path == "/api/v1/me/stats" {
                return .init(status: 401, json: viewerUnauthorizedJSON)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = AccountStore()
        let pin = Task {
            await store.unlockRestrictedContent(pin: "1234", client: mariner)
        }
        await barrier.waitForRequest()
        await store.loadStats(client: mariner)
        #expect(store.authExpired)
        barrier.release()
        #expect(await pin.value)
        #expect(store.pinNotice == AppStrings.english.account.pinUnlocked)
        #expect(store.authExpired)

        stub.setHandler { _ in .init(json: statsJSON(plays: 2)) }
        await store.loadStats(client: mariner)
        #expect(!store.authExpired)
    }
}
