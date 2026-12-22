import Foundation
import Testing
@testable import MarinerKit

private func parityPreferenceJSON(
    key: String,
    value: String,
    source: String = "default",
    kind: String = "bool",
    section: String = "playback",
    options: [String] = [],
    hidden: Bool = false,
    min: Int? = nil,
    max: Int? = nil
) -> String {
    let minValue = min.map(String.init) ?? "null"
    let maxValue = max.map(String.init) ?? "null"
    let optionsValue = options.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"key":"\#(key)","value":\#(value),"source":"\#(source)","kind":"\#(kind)","section":"\#(section)","options":[\#(optionsValue)],"hidden":\#(hidden),"min":\#(minValue),"max":\#(maxValue)}"#
}

private func parityPreferencesJSON(_ entries: [String]) -> String {
    "{\"preferences\":[" + entries.joined(separator: ",") + "]}"
}

private func parityAppliedJSON(key: String, value: String, source: String = "profile") -> String {
    #"{"key":"\#(key)","value":\#(value),"source":"\#(source)","applied":true}"#
}

private func parityRequestBodyValue(_ request: URLRequest) -> Any? {
    guard let object = try? JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any] else {
        return nil
    }
    return object["value"]
}

private func parityAppliedNumberJSON(key: String, value: Int) -> String {
    #"{"key":"\#(key)","value":\#(value),"source":"profile","applied":true}"#
}

private func parityAppliedBoolJSON(key: String, value: Bool) -> String {
    #"{"key":"\#(key)","value":\#(value),"source":"profile","applied":true}"#
}

private func parityStatsJSON(
    completed: Int = 1,
    plays: Int = 1,
    watched: Int = 60
) -> String {
    #"{"total_watched_seconds":\#(watched),"total_completed_items":\#(completed),"total_plays":\#(plays),"monthly":[{"month":"2026-02","watched_seconds":60}]}"#
}

private func parityDeviceJSON(
    id: String,
    name: String?,
    platform: String? = "iOS",
    browser: String? = nil,
    activeSessions: Int = 1,
    lastSeen: Int = 1700000000
) -> String {
    let nameValue = name.map { "\"\($0)\"" } ?? "null"
    let platformValue = platform.map { "\"\($0)\"" } ?? "null"
    let browserValue = browser.map { "\"\($0)\"" } ?? "null"
    return #"{"id":"\#(id)","kind":"web","label":null,"name":\#(nameValue),"platform":\#(platformValue),"browser":\#(browserValue),"active_session_count":\#(activeSessions),"session_count":1,"last_seen_at":\#(lastSeen)}"#
}

private func parityDeviceList(_ entries: [String]) -> String {
    "[" + entries.joined(separator: ",") + "]"
}

@Suite("Account viewer parity models", .timeLimit(.minutes(1)))
@MainActor
struct AccountViewerParityModelTests {
    @Test("avatar manifest matches the Web keys and labels stay meaningful")
    func avatarManifestAndLabels() {
        #expect(AvatarCatalog.portraitKeys == ["38", "39"])
        #expect(AvatarCatalog.crewKeys.count == 81)
        #expect(AvatarCatalog.keys.count == 83)
        #expect(AvatarCatalog.crewKeys.last == "37")
        #expect(AvatarCatalog.normalizedKey(" 38 ") == "38")
        #expect(AvatarCatalog.normalizedKey("unknown") == nil)
        #expect(AvatarCatalog.normalizedKey(nil) == nil)

        let english = AppStrings.english
        #expect(english.avatarLabel(for: "38") == "NourAlhadi")
        #expect(english.avatarLabel(for: "39") == "Zaina")
        #expect(english.avatarLabel(for: "1") == "Avatar 1")
        #expect(english.avatarLabel(for: "37") == "Avatar 81")
        #expect(english.avatarLabel(for: nil) == english.account.avatarInitials)
        #expect(english.avatarLabel(for: "not-a-key") == english.account.avatarInitials)
        #expect(String(format: english.account.avatarChangeFormat, "Ada").contains("Ada"))

        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(strings.account.avatarOptionFormat.contains("%d"))
            #expect(strings.account.avatarChangeFormat.contains("%@"))
            #expect(strings.avatarLabel(for: "38") == strings.account.avatarPortraitNour)
            #expect(strings.avatarLabel(for: "1").contains("1"))
            #expect(!strings.avatarLabel(for: nil).isEmpty)
        }
    }

    @Test("stats report empty state and expose loading and error channels")
    func statsLoadingErrorAndEmpty() async throws {
        let initial = parityStatsJSON(completed: 2, plays: 3, watched: 7200)
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in barrier.hold(.init(json: initial)) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = AccountStore()
        let load = Task { await store.loadStats(client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isLoadingStats)
        #expect(store.statsError == nil)
        barrier.release()
        await load.value
        #expect(!store.isLoadingStats)
        #expect(store.statsError == nil)
        #expect(store.stats?.totalPlays == 3)
        #expect(store.stats?.isEmpty == false)

        stub.setHandler { _ in .init(status: 422, json: viewerInvalidBody("stats failed")) }
        await store.loadStats(client: mariner)
        #expect(!store.isLoadingStats)
        #expect(store.statsError == AppLanguage.strings.errors.requestRejected)
        #expect(store.stats?.totalPlays == 3)

        stub.setHandler { _ in .init(json: parityStatsJSON(completed: 0, plays: 0, watched: 0)) }
        await store.loadStats(client: mariner)
        #expect(store.statsError == nil)
        #expect(store.stats?.isEmpty == true)

        let statsDecoder = JSONDecoder()
        statsDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let playsOnly = try statsDecoder.decode(
            UserStats.self,
            from: Data(#"{"total_watched_seconds":0,"total_completed_items":0,"total_plays":4,"monthly":[]}"#.utf8)
        )
        #expect(playsOnly.isEmpty)

        stub.setHandler { _ in .init(status: 401, json: viewerUnauthorizedJSON) }
        await store.loadStats(client: mariner)
        #expect(store.authExpired)
        #expect(!store.isLoadingStats)
    }

    @Test("device labels join platform and browser and active-now uses the 90 second window")
    func deviceLabelsAndActiveWindow() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let full = try decoder.decode(
            UserDevice.self,
            from: Data(parityDeviceJSON(id: "d1", name: "Laptop", platform: "macOS", browser: "Safari").utf8)
        )
        #expect(full.platformBrowserText == "macOS · Safari")

        let platformOnly = try decoder.decode(
            UserDevice.self,
            from: Data(parityDeviceJSON(id: "d2", name: "Phone", platform: " iOS ", browser: "  ").utf8)
        )
        #expect(platformOnly.platformBrowserText == "iOS")

        let none = try decoder.decode(
            UserDevice.self,
            from: Data(parityDeviceJSON(id: "d3", name: "TV", platform: nil, browser: nil).utf8)
        )
        #expect(none.platformBrowserText == nil)

        let seen = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(full.isActiveNow(now: seen.addingTimeInterval(89)))
        #expect(!full.isActiveNow(now: seen.addingTimeInterval(90)))
        #expect(full.isActiveNow(now: seen.addingTimeInterval(-5)))

        let activeText = full.lastActiveText(strings: .english, now: seen.addingTimeInterval(30))
        #expect(activeText.contains(AppStrings.english.account.activeNow))
        #expect(activeText.hasPrefix(AppStrings.english.account.lastActive))
        let inactiveText = full.lastActiveText(
            strings: .english,
            now: seen.addingTimeInterval(3600),
            locale: Locale(identifier: "en_US")
        )
        #expect(!inactiveText.contains(AppStrings.english.account.activeNow))
        #expect(inactiveText.hasPrefix(AppStrings.english.account.lastActive))
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(!full.lastActiveText(strings: strings, now: seen.addingTimeInterval(30)).isEmpty)
        }
    }

    @Test("devices block duplicate mutations while a revoke refresh supersedes a stale listing")
    func devicesRevokePendingAndAuthoritativeRefresh() async throws {
        let initial = parityDeviceList([
            parityDeviceJSON(id: "d1", name: "Living room", platform: "webOS", browser: "TV"),
            parityDeviceJSON(id: "d2", name: "Phone"),
        ])
        let stale = parityDeviceList([
            parityDeviceJSON(id: "d1", name: "Living room"),
            parityDeviceJSON(id: "d2", name: "Phone"),
            parityDeviceJSON(id: "d3", name: "Stale"),
        ])
        let revoked = parityDeviceList([
            parityDeviceJSON(id: "d2", name: "Phone", activeSessions: 2),
        ])
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.httpMethod == "POST", request.url?.path == "/api/v1/me/devices/d1/revoke" {
                return barrier.hold(.init(status: 204, headers: [:], body: Data()))
            }
            if request.httpMethod == "GET", request.url?.path == "/api/v1/me/devices" {
                return .init(json: initial)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = DevicesStore()
        await store.load(client: mariner)
        #expect(store.devices.map(\.id) == ["d1", "d2"])

        let revoke = Task { await store.revoke(id: "d1", client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isMutating(id: "d1"))
        #expect(!store.isMutating(id: "d2"))
        #expect(await store.revoke(id: "d1", client: mariner) == false)
        #expect(await store.rename(id: "d1", name: "Blocked", client: mariner) == false)
        let writeCount = log.requests.filter { $0.url?.path == "/api/v1/me/devices/d1/revoke" }.count
        #expect(writeCount == 1)

        barrier.release()
        _ = await revoke.value
        #expect(store.isMutating(id: "d1") == false)
        #expect(store.devices.map(\.id) == ["d1", "d2"])

        let refreshBarrier = ResponseBarrier()
        let revokeRefreshLog = RequestLog()
        stub.setHandler { request in
            revokeRefreshLog.append(request)
            if request.httpMethod == "GET", request.url?.path == "/api/v1/me/devices" {
                return refreshBarrier.hold(.init(json: stale))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        let staleRefresh = Task { await store.load(client: mariner) }
        await refreshBarrier.waitForRequest()

        stub.setHandler { request in
            revokeRefreshLog.append(request)
            if request.httpMethod == "POST", request.url?.path == "/api/v1/me/devices/d1/revoke" {
                return .init(status: 204, headers: [:], body: Data())
            }
            if request.httpMethod == "GET", request.url?.path == "/api/v1/me/devices" {
                return .init(json: revoked)
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        #expect(await store.revoke(id: "d1", client: mariner))
        #expect(store.devices.map(\.id) == ["d2"])
        #expect(store.devices.first?.activeSessionCount == 2)
        refreshBarrier.release()
        await staleRefresh.value
        #expect(store.devices.map(\.id) == ["d2"])
        #expect(store.errorMessage == nil && !store.authExpired && !store.isLoading)
    }
}

@Suite("Preferences registry parity", .timeLimit(.minutes(1)))
@MainActor
struct PreferencesRegistryParityTests {
    @Test("sections stay server-driven and unknown keys, hints and sources fall back honestly")
    func serverDrivenSectionsAndFallbacks() async throws {
        let json = parityPreferencesJSON([
            parityPreferenceJSON(
                key: "playback.autoplay_next",
                value: "true",
                kind: "bool",
                section: "playback"
            ),
            parityPreferenceJSON(
                key: "future.mode",
                value: "\"alpha\"",
                source: "profile",
                kind: "oneof",
                section: "experimental",
                options: ["alpha", "beta"]
            ),
            parityPreferenceJSON(
                key: "onboarding.tour_completed",
                value: "false",
                section: "onboarding",
                hidden: true
            ),
            parityPreferenceJSON(
                key: "interface.language",
                value: "\"\"",
                kind: "language",
                section: "interface"
            ),
        ])
        let stub = StubSession { _ in .init(json: json) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)

        #expect(store.sections == ["playback", "experimental", "interface"])
        #expect(store.visiblePreferences.map(\.key) == [
            "playback.autoplay_next",
            "future.mode",
            "interface.language",
        ])
        let experimental = try #require(store.preferences(in: "experimental").first)
        #expect(experimental.key == "future.mode")
        #expect(experimental.isProfileSourced)

        let english = AppStrings.english
        #expect(english.preferenceSectionTitle("experimental") == "experimental")
        #expect(english.preferenceKeyLabel("future.mode") == "future.mode")
        #expect(english.preferenceHint("future.mode") == nil)
        #expect(english.preferenceOptionLabel(key: "future.mode", option: "alpha") == "alpha")
        #expect(english.preferenceOptionLabel(key: "future.mode", option: "beta") == "beta")
        #expect(english.preferenceSourceLabel("profile") == english.preferences.sourceProfile)
        #expect(english.preferenceSourceLabel("default") == english.preferences.sourceDefault)
        #expect(english.preferenceSourceLabel("unknown") == english.preferences.sourceDefault)
        #expect(english.preferenceLanguageLabel("") == english.preferences.languageNone)
        #expect(english.preferenceLanguageLabel("ja") == english.preferences.languageJa)
        #expect(english.preferenceLanguageLabel("xx") == "xx")
        #expect(AppStrings.preferenceLanguageCodes.count == 15)

        let knownKeys = [
            "interface.language",
            "playback.autoplay_next",
            "playback.next_up_wait",
            "playback.resume_behaviour",
            "playback.default_volume",
            "playback.on_finish",
            "subtitles.default_mode",
            "subtitles.preferred_language",
            "subtitles.prefer_forced",
            "home.ordering",
        ]
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            for key in knownKeys {
                #expect(strings.preferenceHint(key)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                #expect(!strings.preferenceKeyLabel(key).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            for code in AppStrings.preferenceLanguageCodes + [""] {
                #expect(!strings.preferenceLanguageLabel(code).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @Test("optimistic preference writes roll back per row and disable dependent rows")
    func optimisticRollbackRowErrorsAndDependentRows() async throws {
        let json = parityPreferencesJSON([
            parityPreferenceJSON(
                key: "playback.autoplay_next",
                value: "true",
                kind: "bool",
                section: "playback"
            ),
            parityPreferenceJSON(
                key: "playback.next_up_wait",
                value: "10",
                kind: "int",
                section: "playback",
                min: 0,
                max: 30
            ),
        ])
        let failureBarrier = ResponseBarrier()
        let stub = StubSession { _ in .init(json: json) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let autoplay = try #require(store.visiblePreferences.first { $0.key == "playback.autoplay_next" })
        let wait = try #require(store.visiblePreferences.first { $0.key == "playback.next_up_wait" })
        #expect(!store.isDisabled(wait))

        stub.setHandler { request in
            if request.httpMethod == "PUT" {
                return failureBarrier.hold(.init(status: 422, json: viewerInvalidBody("autoplay rejected")))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        let failedWrite = Task {
            await store.set(autoplay, value: .bool(false), client: mariner)
        }
        await failureBarrier.waitForRequest()
        #expect(store.savingKeys == ["playback.autoplay_next"])
        #expect(store.preferences[0].boolValue == true)
        let optimisticAutoplay = try #require(store.visiblePreferences.first { $0.key == "playback.autoplay_next" })
        #expect(optimisticAutoplay.boolValue == false)
        #expect(optimisticAutoplay.source == "profile")
        #expect(store.visiblePreferences[1].intValue == 10)
        let optimisticWait = try #require(store.visiblePreferences.first { $0.key == "playback.next_up_wait" })
        #expect(store.isDisabled(optimisticWait))
        #expect(store.rowError(for: "playback.autoplay_next") == nil)

        failureBarrier.release()
        await failedWrite.value
        #expect(store.savingKeys.isEmpty)
        #expect(store.visiblePreferences[0].boolValue == true)
        #expect(store.visiblePreferences[0].source == "default")
        #expect(store.rowError(for: "playback.autoplay_next") == AppLanguage.strings.errors.requestRejected)
        #expect(store.hasRowErrors)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(!store.isDisabled(wait))

        stub.setHandler { request in
            if request.httpMethod == "PUT" {
                return .init(json: parityAppliedJSON(
                    key: "playback.autoplay_next",
                    value: "false"
                ))
            }
            return .init(status: 404, json: viewerMissingJSON)
        }
        await store.set(autoplay, value: .bool(false), client: mariner)
        #expect(store.visiblePreferences[0].boolValue == false)
        #expect(store.visiblePreferences[0].source == "profile")
        #expect(store.preferences[0].boolValue == false)
        #expect(store.rowError(for: "playback.autoplay_next") == nil)
        #expect(!store.hasRowErrors)
        #expect(store.errorMessage == nil)
        #expect(store.isDisabled(wait))

        stub.setHandler { _ in
            .init(status: 422, json: viewerInvalidBody("reset rejected"))
        }
        await store.reset(wait, client: mariner)
        #expect(store.rowError(for: "playback.next_up_wait") == AppLanguage.strings.errors.requestRejected)
        #expect(store.visiblePreferences[1].intValue == 10)
        #expect(store.savingKeys.isEmpty)
    }

    @Test("coalesced writes keep the latest drag value and persist it after the held write")
    func coalescedWritesKeepLatestValue() async throws {
        let json = parityPreferencesJSON([
            parityPreferenceJSON(
                key: "playback.default_volume",
                value: "55",
                kind: "percent",
                section: "playback"
            ),
        ])
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { _ in .init(json: json) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let volume = try #require(store.visiblePreferences.first)

        stub.setHandler { request in
            log.append(request)
            let value = Int((parityRequestBodyValue(request) as? NSNumber)?.doubleValue ?? -1)
            let response = parityAppliedNumberJSON(key: "playback.default_volume", value: value)
            let writes = log.requests.filter { $0.httpMethod == "PUT" }.count
            if writes == 1 {
                return barrier.hold(.init(json: response))
            }
            return .init(json: response)
        }
        let first = Task {
            await store.submit(volume, value: .number(20), client: mariner)
        }
        await barrier.waitForRequest()
        await store.submit(volume, value: .number(40), client: mariner)
        await store.submit(volume, value: .number(65), client: mariner)
        #expect(store.savingKeys == ["playback.default_volume"])
        #expect(store.preferences[0].intValue == 55)
        #expect(store.visiblePreferences[0].intValue == 65)
        #expect(store.visiblePreferences[0].source == "profile")
        #expect(store.rowError(for: "playback.default_volume") == nil)
        let heldWrites = log.requests.filter { $0.httpMethod == "PUT" }
        #expect(heldWrites.count == 1)
        #expect((parityRequestBodyValue(heldWrites[0]) as? NSNumber)?.doubleValue == 20)

        barrier.release()
        await first.value
        let putWrites = log.requests.filter { $0.httpMethod == "PUT" }
        #expect(putWrites.count == 2)
        #expect(putWrites.compactMap { (parityRequestBodyValue($0) as? NSNumber)?.doubleValue } == [20, 65])
        #expect(store.preferences[0].intValue == 65)
        #expect(store.preferences[0].source == "profile")
        #expect(store.visiblePreferences[0].intValue == 65)
        #expect(store.savingKeys.isEmpty)
        #expect(store.errorMessage == nil && !store.hasRowErrors && !store.authExpired)
    }

    @Test("a failed latest coalesced write rolls back to the last confirmed snapshot with a row error")
    func coalescedWriteFailureRollsBackToConfirmed() async throws {
        let json = parityPreferencesJSON([
            parityPreferenceJSON(
                key: "playback.default_volume",
                value: "55",
                kind: "percent",
                section: "playback"
            ),
        ])
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { _ in .init(json: json) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let volume = try #require(store.visiblePreferences.first)

        stub.setHandler { request in
            log.append(request)
            let writes = log.requests.filter { $0.httpMethod == "PUT" }.count
            if writes == 1 {
                return barrier.hold(.init(json: parityAppliedNumberJSON(
                    key: "playback.default_volume",
                    value: 20
                )))
            }
            return .init(status: 422, json: viewerInvalidBody("volume rejected"))
        }
        let first = Task {
            await store.submit(volume, value: .number(20), client: mariner)
        }
        await barrier.waitForRequest()
        await store.submit(volume, value: .number(65), client: mariner)
        #expect(store.visiblePreferences[0].intValue == 65)
        #expect(store.preferences[0].intValue == 55)

        barrier.release()
        await first.value
        #expect(log.requests.filter { $0.httpMethod == "PUT" }.count == 2)
        #expect(store.preferences[0].intValue == 20)
        #expect(store.preferences[0].source == "profile")
        #expect(store.visiblePreferences[0].intValue == 20)
        #expect(store.visiblePreferences[0].source == "profile")
        #expect(store.rowError(for: "playback.default_volume") == AppLanguage.strings.errors.requestRejected)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(store.savingKeys.isEmpty && !store.authExpired)
    }

    @Test("slider drafts track drag values, commit the latest, and persist accessibility adjustments")
    func sliderDraftCommitsAccessibilityAdjustments() {
        var draft = PreferenceSliderDraft(initialValue: 70, bounds: 0...100)
        draft.drag(to: 64.2)
        #expect(draft.value == 64)
        #expect(draft.lastCommitted == 70)
        draft.drag(to: 80)
        #expect(draft.value == 80)
        #expect(draft.lastCommitted == 70)
        #expect(draft.commit(Double(draft.value)) == 80)
        #expect(draft.value == 80 && draft.lastCommitted == 80)
        #expect(draft.commit(80) == nil)

        #expect(draft.commit(92.6) == 93)
        #expect(draft.value == 93 && draft.lastCommitted == 93)
        #expect(draft.commit(93) == nil)

        draft.synchronize(with: 70)
        #expect(draft.value == 70 && draft.lastCommitted == 70)
        draft.drag(to: -5)
        #expect(draft.value == 0)
        draft.drag(to: 150)
        #expect(draft.value == 100)
        #expect(draft.commit(100) == 100)

        let clamped = PreferenceSliderDraft(initialValue: 500, bounds: 0...30)
        #expect(clamped.value == 30 && clamped.lastCommitted == 30)
    }

    @Test("rapid boolean taps coalesce to the latest intent while a write is held")
    func rapidBooleanTapsCoalesce() async throws {
        let json = parityPreferencesJSON([
            parityPreferenceJSON(
                key: "playback.autoplay_next",
                value: "true",
                kind: "bool",
                section: "playback"
            ),
        ])
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { _ in .init(json: json) }
        defer { stub.invalidate() }
        let mariner = try viewerTestClient(stub)
        let store = PreferencesStore()
        await store.load(client: mariner)
        let autoplay = try #require(store.visiblePreferences.first)

        stub.setHandler { request in
            log.append(request)
            let writes = log.requests.filter { $0.httpMethod == "PUT" }.count
            if writes == 1 {
                return barrier.hold(.init(json: parityAppliedBoolJSON(
                    key: "playback.autoplay_next",
                    value: false
                )))
            }
            return .init(json: parityAppliedBoolJSON(
                key: "playback.autoplay_next",
                value: true
            ))
        }
        let first = Task {
            await store.submit(autoplay, value: .bool(false), client: mariner)
        }
        await barrier.waitForRequest()
        await store.submit(autoplay, value: .bool(true), client: mariner)
        await store.submit(autoplay, value: .bool(false), client: mariner)
        await store.submit(autoplay, value: .bool(true), client: mariner)
        #expect(store.visiblePreferences[0].boolValue == true)
        #expect(store.preferences[0].boolValue == true)

        barrier.release()
        await first.value
        let writes = log.requests.filter { $0.httpMethod == "PUT" }
        #expect(writes.count == 2)
        #expect(writes.compactMap { parityRequestBodyValue($0) as? Bool } == [false, true])
        #expect(store.preferences[0].boolValue == true)
        #expect(store.visiblePreferences[0].boolValue == true)
        #expect(store.preferences[0].source == "profile")
        #expect(store.savingKeys.isEmpty && !store.hasRowErrors && !store.authExpired)
    }
}
