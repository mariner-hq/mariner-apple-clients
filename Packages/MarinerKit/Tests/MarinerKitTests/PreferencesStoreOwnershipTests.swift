import Foundation
import Testing
@testable import MarinerKit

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

@Suite("PreferencesStore ownership", .timeLimit(.minutes(1)))
@MainActor
struct PreferencesStoreOwnershipTests {
    @Test("Home uses the existing registry read, confirmed edits and reset, scoped to this viewer")
    func homeResumePreference() async throws {
        let key = "playback.resume_behaviour"
        let initial = preferencesJSON([stringPreferenceJSON(key: key, value: "ask", section: "playback")])
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            switch request.httpMethod {
            case "PUT": return .init(json: appliedPreferenceJSON(key: key, value: #""restart""#))
            case "DELETE": return .init(status: 204, json: "")
            default: return .init(json: initial)
            }
        }
        defer { stub.invalidate() }
        let client = try viewerTestClient(stub)
        let other = try viewerTestClient(stub)
        let home = HomeStore()
        let observer = NotificationCenter.default.addObserver(
            forName: .homeResumePreferenceDidChange, object: nil, queue: nil
        ) { note in
            guard let preference = note.object as? HomeResumePreference else { return }
            MainActor.assumeIsolated {
                home.applyResumePreference(preference, client: client)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        #expect(!home.serverAllowsResume(for: client))
        await OnboardingStore().loadIfNeeded(client: client)
        #expect(home.serverAllowsResume(for: client))
        #expect(!home.serverAllowsResume(for: other))
        #expect(log.requests.count == 1)

        let settings = PreferencesStore()
        await settings.load(client: client)
        let pref = try #require(settings.preferences.first)
        await settings.submit(pref, value: .string("restart"), client: client)
        #expect(!home.serverAllowsResume(for: client))
        HomeResumePreference(client: other, preferences: [pref], initial: false).publish()
        HomeResumePreference(client: client, preferences: [pref], initial: true).publish()
        #expect(!home.serverAllowsResume(for: client))
        await settings.reset(pref, client: client)
        #expect(home.serverAllowsResume(for: client))
        #expect(log.requests.map(\.httpMethod) == ["GET", "GET", "PUT", "DELETE", "GET"])

        stub.setHandler { _ in .init(status: 422, json: "{}") }
        await settings.set(pref, value: .string("restart"), client: client)
        #expect(home.serverAllowsResume(for: client))
        stub.setHandler { request in
            request.httpMethod == "DELETE" ? .init(status: 204, json: "") : .init(status: 422, json: "{}")
        }
        await settings.reset(pref, client: client)
        #expect(!home.serverAllowsResume(for: client))
    }

    @Test("Unknown server behavior never promises Resume", arguments: ["resume", "ask", "restart", "future"])
    func homeServerPlayVerb(value: String) async throws {
        let snapshot = preferencesJSON([
            stringPreferenceJSON(key: "playback.resume_behaviour", value: value, section: "playback")
        ])
        let stub = StubSession { _ in .init(json: snapshot) }
        defer { stub.invalidate() }
        let client = try viewerTestClient(stub)
        let preferences = try await client.preferences()
        let home = HomeStore()
        home.applyResumePreference(
            HomeResumePreference(client: client, preferences: preferences.preferences, initial: true), client: client
        )
        #expect(home.serverAllowsResume(for: client) == (value == "ask" || value == "resume"))
    }

    @Test("Preferences language selection and reset update the shared locale and metadata")
    func languageChanges() async throws {
        let key = "interface.language"
        let initial = preferencesJSON([stringPreferenceJSON(key: key, value: "", section: "interface")])
        let resets = RequestLog()
        let stub = StubSession { request in
            switch request.httpMethod {
            case "PUT": return .init(json: appliedPreferenceJSON(key: key, value: #""ar""#))
            case "DELETE":
                resets.append(request)
                return .init(status: 204, json: "")
            default: return .init(json: initial)
            }
        }
        defer { stub.invalidate() }
        let client = try viewerTestClient(stub)
        let language = LanguageStore(deviceLanguage: "en", fetchLocale: { _ in
            LocaleBootPayload(profileLanguage: resets.requests.isEmpty ? "ar" : "")
        }, publish: { _ in })
        let store = PreferencesStore(language: language)
        await store.load(client: client)
        let row = try #require(store.visiblePreferences.first)
        await store.submit(row, value: .string("ar"), client: client)
        #expect(language.current.locale == .ar)
        #expect(language.metadataRevision == 1)
        await store.reset(row, client: client)
        #expect(language.current.locale == .en)
        #expect(language.metadataRevision == 2)
    }

    @Test("a preferences refresh keeps a concurrent set beside an unrelated remote preference")
    func preferencesRefreshKeepsSet() async throws {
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
        let mariner = try viewerTestClient(stub)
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
    func preferencesResetRefreshKeepsConcurrentSet() async throws {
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
        let mariner = try viewerTestClient(stub)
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
    func preferencesResetAfterNewerExpiry() async throws {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 20, source: "profile"),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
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
    func preferencesReloadSupersedesInitialLoad() async throws {
        let barrier = ResponseBarrier()
        let old = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
        ])
        let stub = StubSession { _ in barrier.hold(.init(json: old)) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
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
    func preferencesSupersededLoad(status: Int) async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in
            barrier.hold(.init(
                status: status,
                json: status == 401 ? viewerUnauthorizedJSON : viewerInvalidJSON
            ))
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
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
    func preferencesLoadCancellation() async throws {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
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
        let initialMariner = try viewerTestClient(initialStub)
        let first = Task { await freshStore.load(client: initialMariner) }
        await initialBarrier.waitForRequest()
        first.cancel()
        initialBarrier.release()
        await first.value
        #expect(freshStore.preferences.isEmpty)
        #expect(freshStore.errorMessage == nil && !freshStore.authExpired && !freshStore.isLoading)
    }

    @Test("cancelled preferences writes and reset refresh publish no errors")
    func preferencesMutationCancellation() async throws {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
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
        let resetMariner = try viewerTestClient(resetStub)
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
    func preferencesConcurrentKeys() async throws {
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
        let mariner = try viewerTestClient(stub)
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
    func preferencesFailureAndAuthorization() async throws {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let pref = store.preferences[0]

        stub.setHandler { _ in
            .init(status: 422, json: viewerInvalidBody("load failed"))
        }
        await store.load(client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        await store.load(client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage != nil && store.authExpired)

        stub.setHandler { _ in .init(json: initial) }
        await store.load(client: mariner)
        #expect(!store.authExpired && store.errorMessage == nil)

        stub.setHandler { _ in
            .init(status: 422, json: viewerInvalidBody("set rejected"))
        }
        await store.set(pref, value: .number(20), client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired)
        #expect(store.savingKeys.isEmpty)

        stub.setHandler { _ in
            .init(status: 422, json: viewerInvalidBody("reset rejected"))
        }
        await store.reset(pref, client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired)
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
            return .init(status: 422, json: viewerInvalidBody("refresh failed"))
        }
        await store.reset(pref, client: mariner)
        #expect(store.preferences[0].intValue == 10)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected && !store.authExpired)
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
    func preferencesLoad401SurvivesSetSuccess() async throws {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
            boolPreferenceJSON(key: "playback.autoplay_next", value: false),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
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
    func preferencesSet401SurvivesLoadSuccess() async throws {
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
        let mariner = try viewerTestClient(stub)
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
    func preferencesLateSetAfterRecovery() async throws {
        let initial = preferencesJSON([
            intPreferenceJSON(key: "playback.next_up_wait", value: 10),
        ])
        let stub = StubSession { _ in .init(json: initial) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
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
}
