import Foundation
import MarinerKit
import Testing
@testable import MarinerMac

private func macAccountLocaleScript(profileLanguage: String) -> String {
    """
    window.__MARINER_LOCALE__={"serverDefault":"en","acceptLanguage":"en","profileLanguage":"\(profileLanguage)"};
    """
}

private func macAccountRegistryJSON(language: String = "") -> String {
    let languageSource = language.isEmpty ? "default" : "profile"
    return macAccountPreferencesJSON([
        macAccountPreferenceJSON(
            key: "playback.autoplay_next",
            value: "true",
            kind: "bool",
            section: "playback"
        ),
        macAccountPreferenceJSON(
            key: "playback.next_up_wait",
            value: "10",
            kind: "int",
            section: "playback",
            min: 0,
            max: 30
        ),
        macAccountPreferenceJSON(
            key: "playback.default_volume",
            value: "70",
            kind: "percent",
            section: "playback"
        ),
        macAccountPreferenceJSON(
            key: "future.mode",
            value: "\"alpha\"",
            source: "profile",
            kind: "oneof",
            section: "experiments",
            options: ["alpha", "beta"]
        ),
        macAccountPreferenceJSON(
            key: "subtitles.prefer_forced",
            value: "false",
            kind: "bool",
            section: "subtitles"
        ),
        macAccountPreferenceJSON(
            key: "onboarding.tour_completed",
            value: "false",
            kind: "bool",
            section: "onboarding",
            hidden: true
        ),
        macAccountPreferenceJSON(
            key: "interface.language",
            value: "\"\(language)\"",
            source: languageSource,
            kind: "language",
            section: "interface"
        ),
    ])
}

private func macAccountAppliedNumberJSON(key: String, value: Int) -> String {
    macAccountAppliedJSON(key: key, valueJSON: "\(value)")
}

@Suite("Mac shared registry preferences", .timeLimit(.minutes(1)))
@MainActor
struct MacAccountPreferencesTests {
    @Test("server order, dependency disabling and optimistic rollback work through the shared store")
    func registryOrderDependencyAndRollback() async throws {
        let log = MacAccountRequestLog()
        let autoplayMode = MacAccountBox("success")
        let barrier = MacAccountBarrier()
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/preferences", method == "GET" {
                return .init(json: macAccountRegistryJSON())
            }
            if path == "/api/v1/me/preferences/playback.autoplay_next", method == "PUT" {
                switch autoplayMode.get() {
                case "hold_failure":
                    return barrier.hold(.init(
                        status: 422,
                        json: #"{"code":"invalid","message":"autoplay rejected"}"#
                    ))
                case "failure":
                    return .init(
                        status: 422,
                        json: #"{"code":"invalid","message":"autoplay rejected"}"#
                    )
                default:
                    let value = macAccountJSONBody(request)?["value"] as? Bool ?? false
                    return .init(json: macAccountAppliedJSON(
                        key: "playback.autoplay_next",
                        valueJSON: value ? "true" : "false"
                    ))
                }
            }
            if path == "/api/v1/me/preferences/playback.default_volume", method == "PUT" {
                let value = (macAccountJSONBody(request)?["value"] as? NSNumber)?.intValue ?? 0
                return .init(json: macAccountAppliedNumberJSON(
                    key: "playback.default_volume",
                    value: value
                ))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        let store = try #require(rig.settings.store)
        #expect(rig.settings.hasRequestedLoad)
        #expect(rig.settings.sessionID == active.id)
        #expect(log.count(path: "/api/v1/me/preferences") == 1)
        #expect(store.sections == ["playback", "experiments", "subtitles", "interface"])
        #expect(store.visiblePreferences.map(\.key) == [
            "playback.autoplay_next",
            "playback.next_up_wait",
            "playback.default_volume",
            "future.mode",
            "subtitles.prefer_forced",
            "interface.language",
        ])
        #expect(store.visiblePreferences.contains { $0.key == "onboarding.tour_completed" } == false)
        let experimental = try #require(store.preferences(in: "experiments").first)
        #expect(experimental.source == "profile")
        #expect(experimental.options == ["alpha", "beta"])

        // Account and Settings share one store for the same session.
        let sharedStore = try #require(rig.settings.store)
        rig.settings.bind(to: active)
        #expect(rig.settings.store === sharedStore)
        await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        #expect(log.count(path: "/api/v1/me/preferences") == 1)

        let initialPlayback = PlaybackPreferences(
            response: PreferencesResponse(preferences: store.preferences)
        )
        #expect(initialPlayback.autoplayNext)
        #expect(initialPlayback.nextUpWait == 10)
        #expect(initialPlayback.defaultVolume == 70)
        #expect(initialPlayback.subtitleDefaultMode == "always")

        let autoplay = try #require(store.visiblePreferences.first { $0.key == "playback.autoplay_next" })
        let wait = try #require(store.visiblePreferences.first { $0.key == "playback.next_up_wait" })
        #expect(!store.isDisabled(wait))

        autoplayMode.set("hold_failure")
        let held = Task {
            await rig.settings.submit(
                autoplay,
                value: .bool(false),
                sessionStore: rig.store,
                client: active.client
            )
        }
        await barrier.waitForRequest()
        let optimistic = try #require(store.visiblePreferences.first { $0.key == "playback.autoplay_next" })
        #expect(optimistic.boolValue == false)
        #expect(optimistic.source == "profile")
        #expect(store.savingKeys.contains("playback.autoplay_next"))
        #expect(store.isDisabled(wait))
        #expect(store.preferences.first { $0.key == "playback.autoplay_next" }?.boolValue == true)

        barrier.release()
        let rolledBack = await held.value
        #expect(rolledBack == .failed(AppStrings.english.errors.requestRejected))
        let restored = try #require(store.visiblePreferences.first { $0.key == "playback.autoplay_next" })
        #expect(restored.boolValue == true)
        #expect(restored.source == "default")
        #expect(!store.isDisabled(wait))
        #expect(store.rowError(for: "playback.autoplay_next") == AppStrings.english.errors.requestRejected)
        #expect(rig.store.currentSession?.id == active.id)
        #expect(rig.persistence.load() != nil)
        #expect(rig.settings.store != nil)

        autoplayMode.set("success")
        let committed = await rig.settings.submit(
            autoplay,
            value: .bool(false),
            sessionStore: rig.store,
            client: active.client
        )
        #expect(committed == .applied)
        let confirmed = try #require(store.visiblePreferences.first { $0.key == "playback.autoplay_next" })
        #expect(confirmed.boolValue == false)
        #expect(confirmed.source == "profile")
        #expect(store.isDisabled(wait))
        #expect(store.rowError(for: "playback.autoplay_next") == nil)
        let updatedPlayback = PlaybackPreferences(
            response: PreferencesResponse(preferences: store.preferences)
        )
        #expect(!updatedPlayback.autoplayNext)
        #expect(updatedPlayback.nextUpWait == 10)

        let volume = try #require(store.visiblePreferences.first { $0.key == "playback.default_volume" })
        let volumeResult = await rig.settings.submit(
            volume,
            value: .number(40),
            sessionStore: rig.store,
            client: active.client
        )
        #expect(volumeResult == .applied)
        #expect(store.visiblePreferences.first { $0.key == "playback.default_volume" }?.intValue == 40)
        let volumePut = try #require(log.first(path: "/api/v1/me/preferences/playback.default_volume", method: "PUT"))
        #expect((macAccountJSONBody(volumePut)?["value"] as? NSNumber)?.intValue == 40)
    }

    @Test("interface language preference updates locale metadata and rolls back on failure")
    func interfaceLanguageMetadataChanges() async throws {
        let log = MacAccountRequestLog()
        let profileLanguage = MacAccountBox("")
        let failLanguage = MacAccountBox(false)
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/preferences", method == "GET" {
                return .init(json: macAccountRegistryJSON(language: profileLanguage.get()))
            }
            if path == "/api/v1/locale/boot.js" {
                return .init(
                    headers: ["Content-Type": "application/javascript"],
                    json: macAccountLocaleScript(profileLanguage: profileLanguage.get())
                )
            }
            if path == "/api/v1/me/preferences/interface.language" {
                if method == "DELETE" {
                    profileLanguage.set("")
                    return .init(status: 204, body: Data())
                }
                if failLanguage.get() {
                    return .init(
                        status: 422,
                        json: #"{"code":"invalid","message":"Language locked"}"#
                    )
                }
                let value = macAccountJSONBody(request)?["value"] as? String ?? ""
                profileLanguage.set(value)
                return .init(json: macAccountAppliedJSON(
                    key: "interface.language",
                    valueJSON: "\"\(value)\""
                ))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let language = LanguageStore(deviceLanguage: "en")
        let rig = try MacAccountRig(stub: stub, language: language)
        let active = try #require(rig.active)
        await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        let store = try #require(rig.settings.store)
        let row = try #require(store.visiblePreferences.first { $0.key == "interface.language" })
        #expect(row.stringValue == "")
        #expect(language.profileLanguage.isEmpty)
        #expect(language.current.locale == .en)
        #expect(language.metadataRevision == 0)

        let applied = await rig.settings.submit(
            row,
            value: .string("ar"),
            sessionStore: rig.store,
            client: active.client
        )
        #expect(applied == .applied)
        #expect(language.profileLanguage == "ar")
        #expect(language.current.locale == .ar)
        #expect(language.current.direction == .rtl)
        #expect(language.metadataRevision == 1)
        #expect(log.count(path: "/api/v1/locale/boot.js") == 1)
        let appliedRow = try #require(store.visiblePreferences.first { $0.key == "interface.language" })
        #expect(appliedRow.stringValue == "ar")
        #expect(appliedRow.source == "profile")
        let put = try #require(log.first(path: "/api/v1/me/preferences/interface.language", method: "PUT"))
        #expect(macAccountJSONBody(put)?["value"] as? String == "ar")

        failLanguage.set(true)
        let failed = await rig.settings.submit(
            row,
            value: .string("fr"),
            sessionStore: rig.store,
            client: active.client
        )
        #expect(failed == .failed(AppStrings.forLocale(.ar).errors.requestRejected))
        #expect(store.rowError(for: "interface.language") == AppStrings.forLocale(.ar).errors.requestRejected)
        let rolledBackRow = try #require(store.visiblePreferences.first { $0.key == "interface.language" })
        #expect(rolledBackRow.stringValue == "ar")
        #expect(rolledBackRow.source == "profile")
        #expect(language.profileLanguage == "ar")
        #expect(language.current.locale == .ar)
        #expect(language.metadataRevision == 1)
        #expect(log.count(path: "/api/v1/locale/boot.js") == 1)
        #expect(rig.store.currentSession?.id == active.id)

        let reset = await rig.settings.reset(
            rolledBackRow,
            sessionStore: rig.store,
            client: active.client
        )
        #expect(reset == .applied)
        #expect(language.profileLanguage.isEmpty)
        #expect(language.current.locale == .en)
        #expect(language.current.direction == .ltr)
        #expect(language.metadataRevision == 2)
        #expect(log.count(path: "/api/v1/locale/boot.js") == 2)
        #expect(log.count(path: "/api/v1/me/preferences/interface.language", method: "DELETE") == 1)
        let resetRow = try #require(store.visiblePreferences.first { $0.key == "interface.language" })
        #expect(resetRow.stringValue == "")
        #expect(resetRow.source == "default")
        #expect(store.rowError(for: "interface.language") == nil)
    }

    @Test("expiry clears preferences and blocks stale or private settings access")
    func expiryClearsSettings() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/preferences", request.httpMethod == "GET" {
                return .init(json: macAccountRegistryJSON())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        let store = try #require(rig.settings.store)
        let pref = try #require(store.visiblePreferences.first)
        #expect(!store.visiblePreferences.isEmpty)
        #expect(rig.settings.hasRequestedLoad)

        rig.store.handleUnauthorized(for: active.client)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
        #expect(rig.settings.store == nil)
        #expect(rig.settings.sessionID == nil)
        #expect(!rig.settings.hasRequestedLoad)
        let notice = try #require(rig.store.notice)
        let presentation = MacPreferencesPresentation(
            isSignedIn: rig.store.currentSession != nil,
            signedOutMessage: notice,
            hasRequestedLoad: true,
            isLoading: false,
            hasPreferences: true,
            errorMessage: nil
        )
        #expect(presentation == .signedOut(notice))
        #expect(presentation.isStandaloneState)

        let staleWrite = await rig.settings.submit(
            pref,
            value: .bool(false),
            sessionStore: rig.store,
            client: active.client
        )
        #expect(staleWrite == .ignored)
        await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        #expect(log.count(path: "/api/v1/me/preferences/playback.autoplay_next") == 0)
        #expect(log.count(path: "/api/v1/me/preferences") == 1)
        #expect(rig.settings.store == nil)
    }

    @Test("sign-out clears preferences and a new session starts with a fresh store")
    func signOutAndNewSessionPrivacy() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/preferences", request.httpMethod == "GET" {
                return .init(json: macAccountRegistryJSON())
            }
            if request.url?.path == "/api/v1/auth/logout" {
                return .init(status: 204, body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        let oldStore = try #require(rig.settings.store)
        #expect(!oldStore.visiblePreferences.isEmpty)

        MacAccountActions.signOut(store: rig.store, client: active.client)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
        #expect(rig.store.notice == nil)
        #expect(rig.settings.store == nil)
        #expect(rig.settings.sessionID == nil)

        let fallback = AppStrings.forLocale(.en).login.enterCredentials
        let signedOut = MacPreferencesPresentation(
            isSignedIn: false,
            signedOutMessage: fallback,
            hasRequestedLoad: true,
            isLoading: false,
            hasPreferences: true,
            errorMessage: nil
        )
        #expect(signedOut == .signedOut(fallback))

        let secondURL = try #require(URL(string: "http://second.account.test:7797"))
        let secondClient = MarinerClient(
            baseURL: secondURL,
            token: "token-2",
            deviceToken: "dev-2",
            session: stub.session
        )
        let secondSession = SessionStore.Session(
            serverURL: secondURL,
            token: "token-2",
            deviceToken: "dev-2",
            user: macAccountUser(
                id: "u2",
                username: "ada",
                displayName: "Ada",
                profileID: "p2",
                profileDisplayName: "Ada"
            ),
            client: secondClient
        )
        rig.settings.bind(to: secondSession)
        let newStore = try #require(rig.settings.store)
        #expect(newStore !== oldStore)
        #expect(rig.settings.sessionID == secondSession.id)
        #expect(!rig.settings.hasRequestedLoad)
        #expect(newStore.visiblePreferences.isEmpty)
        #expect(newStore.preferences.isEmpty)

        let oldPref = try #require(oldStore.visiblePreferences.first)
        let staleWrite = await rig.settings.submit(
            oldPref,
            value: .bool(false),
            sessionStore: rig.store,
            client: active.client
        )
        #expect(staleWrite == .ignored)
        #expect(log.count(path: "/api/v1/me/preferences/playback.autoplay_next", method: "PUT") == 0)
    }

    @Test("a late preferences response cannot repopulate settings after expiry")
    func lateLoadAfterExpiry() async throws {
        let barrier = MacAccountBarrier()
        let stub = MacAccountStubSession { request in
            if request.url?.path == "/api/v1/me/preferences" {
                return barrier.hold(.init(json: macAccountRegistryJSON()))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let load = Task {
            await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        }
        await barrier.waitForRequest()
        #expect(rig.settings.store != nil)
        rig.store.handleUnauthorized(for: active.client)
        #expect(rig.settings.store == nil)
        barrier.release()
        await load.value
        #expect(rig.settings.store == nil)
        #expect(rig.settings.sessionID == nil)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
    }

    @Test("a cancelled initial preferences load releases hasRequestedLoad for reopen")
    func cancelledInitialLoadAllowsRetry() async throws {
        let log = MacAccountRequestLog()
        let attempts = MacAccountBox(0)
        let barrier = MacAccountBarrier()
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/preferences" {
                let attempt = attempts.get()
                attempts.set(attempt + 1)
                if attempt == 0 {
                    return barrier.hold(.init(json: macAccountRegistryJSON()))
                }
                return .init(json: macAccountRegistryJSON())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let initial = Task {
            await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        }
        await barrier.waitForRequest()
        #expect(rig.settings.hasRequestedLoad)
        #expect(rig.settings.store?.isLoading == true)
        initial.cancel()
        barrier.release()
        await initial.value

        #expect(!rig.settings.hasRequestedLoad)
        #expect(rig.settings.store?.preferences.isEmpty == true)
        #expect(rig.settings.store?.isLoading == false)
        #expect(rig.settings.store?.errorMessage == nil)
        let presentation = MacPreferencesPresentation(
            isSignedIn: rig.store.currentSession != nil,
            signedOutMessage: "",
            hasRequestedLoad: rig.settings.hasRequestedLoad,
            isLoading: rig.settings.store?.isLoading ?? false,
            hasPreferences: !(rig.settings.store?.visiblePreferences.isEmpty ?? true),
            errorMessage: rig.settings.store?.errorMessage
        )
        #expect(presentation == .loading)

        await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        #expect(rig.settings.hasRequestedLoad)
        #expect(log.count(path: "/api/v1/me/preferences") == 2)
        #expect(rig.settings.store?.visiblePreferences.isEmpty == false)
        #expect(rig.settings.store?.sections.first == "playback")
    }

    @Test("a cancelled retry after a failed load unlocks reopening preferences")
    func cancelledRetryAllowsReopen() async throws {
        let log = MacAccountRequestLog()
        let attempts = MacAccountBox(0)
        let barrier = MacAccountBarrier()
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/preferences" {
                let attempt = attempts.get()
                attempts.set(attempt + 1)
                if attempt == 0 {
                    return .init(status: 422, json: #"{"code":"invalid","message":"load failed"}"#)
                }
                if attempt == 1 {
                    return barrier.hold(.init(json: macAccountRegistryJSON()))
                }
                return .init(json: macAccountRegistryJSON())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        #expect(rig.settings.hasRequestedLoad)
        #expect(rig.settings.store?.errorMessage == AppStrings.english.errors.requestRejected)
        #expect(rig.settings.store?.preferences.isEmpty == true)

        let retry = Task {
            await rig.settings.reload(sessionStore: rig.store, client: active.client)
        }
        await barrier.waitForRequest()
        retry.cancel()
        barrier.release()
        await retry.value
        #expect(!rig.settings.hasRequestedLoad)
        #expect(rig.settings.store?.preferences.isEmpty == true)
        #expect(rig.settings.store?.errorMessage == nil)
        #expect(rig.settings.store?.isLoading == false)

        await rig.settings.loadIfNeeded(sessionStore: rig.store, client: active.client)
        #expect(rig.settings.hasRequestedLoad)
        #expect(log.count(path: "/api/v1/me/preferences") == 3)
        #expect(rig.settings.store?.visiblePreferences.isEmpty == false)
        #expect(rig.settings.store?.errorMessage == nil)
    }

    @Test("preferences presentation state machine covers loading, failure, empty and populated")
    func presentationStates() {
        let populated = MacPreferencesPresentation(
            isSignedIn: true,
            signedOutMessage: "signed out",
            hasRequestedLoad: true,
            isLoading: false,
            hasPreferences: true,
            errorMessage: nil
        )
        #expect(populated == .populated)
        #expect(!populated.isStandaloneState)

        let loadingInitial = MacPreferencesPresentation(
            isSignedIn: true,
            signedOutMessage: "signed out",
            hasRequestedLoad: false,
            isLoading: false,
            hasPreferences: false,
            errorMessage: nil
        )
        #expect(loadingInitial == .loading)
        #expect(loadingInitial.isStandaloneState)

        let loadingRefresh = MacPreferencesPresentation(
            isSignedIn: true,
            signedOutMessage: "signed out",
            hasRequestedLoad: true,
            isLoading: true,
            hasPreferences: false,
            errorMessage: nil
        )
        #expect(loadingRefresh == .loading)

        let failed = MacPreferencesPresentation(
            isSignedIn: true,
            signedOutMessage: "signed out",
            hasRequestedLoad: true,
            isLoading: false,
            hasPreferences: false,
            errorMessage: "offline"
        )
        #expect(failed == .failed("offline"))

        let empty = MacPreferencesPresentation(
            isSignedIn: true,
            signedOutMessage: "signed out",
            hasRequestedLoad: true,
            isLoading: false,
            hasPreferences: false,
            errorMessage: nil
        )
        #expect(empty == .empty)

        let signedOut = MacPreferencesPresentation(
            isSignedIn: false,
            signedOutMessage: "sign in again",
            hasRequestedLoad: true,
            isLoading: false,
            hasPreferences: true,
            errorMessage: nil
        )
        #expect(signedOut == .signedOut("sign in again"))
    }

    @Test("account and preference labels resolve from all six locale catalogues")
    func localizedLabelsAcrossLocales() throws {
        let message = AppStrings.forLocale(.en).account.signOutConfirmMessage
        #expect(message.contains("Saved downloads stay on this Mac"))
        #expect(message.contains("only when you sign in with the same account on this server"))
        let knownKeys = [
            "interface.language",
            "playback.autoplay_next",
            "playback.next_up_wait",
            "playback.on_finish",
            "playback.resume_behaviour",
            "playback.default_volume",
            "subtitles.default_mode",
            "subtitles.preferred_language",
            "subtitles.prefer_forced",
            "home.ordering",
        ]
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let accountFields = [
                strings.account.editProfile,
                strings.account.displayName,
                strings.account.save,
                strings.account.changePassword,
                strings.account.currentPassword,
                strings.account.newPassword,
                strings.account.passwordChanged,
                strings.account.statsTitle,
                strings.account.statsCompleted,
                strings.account.statsPlays,
                strings.account.statsWatchTime,
                strings.account.statsLoading,
                strings.account.statsEmpty,
                strings.account.statsLoadError,
                strings.account.statsLastSixMonths,
                strings.account.devicesTitle,
                strings.account.devicesEmpty,
                strings.account.renameDevice,
                strings.account.mergeDevice,
                strings.account.mergeInto,
                strings.account.revokeDevice,
                strings.account.pinError,
                strings.account.pinUnlocked,
                strings.account.avatarTitle,
                strings.account.avatarHint,
                strings.account.avatarUseInitials,
                strings.account.signOutConfirmTitle,
                strings.account.signOutConfirmMessage,
                strings.account.signOutConfirmAction,
                strings.preferences.title,
                strings.preferences.couldNotLoad,
                strings.preferences.emptyTitle,
                strings.preferences.emptyMessage,
                strings.preferences.reset,
                strings.preferences.matchDevice,
            ]
            for value in accountFields {
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale.rawValue)")
            }
            #expect(strings.account.restrictionLabel.contains("%@"))
            #expect(strings.account.avatarChangeFormat.contains("%@"))
            #expect(strings.account.deviceActionsFormat.contains("%@"))
            #expect(strings.account.signOutConfirmAction == strings.account.signOut)
            #expect(strings.account.signOutConfirmMessage.contains("Mac"))
            #expect(
                strings.account.signOutConfirmMessage.localizedCaseInsensitiveContains(
                    strings.downloads.title
                ),
                "\(locale.rawValue)"
            )
            #expect(strings.preferences.resetNamedFormat.contains("%@"))
            #expect(strings.preferences.secondsFormat.contains("%d"))
            #expect(strings.preferences.percentFormat.contains("%d"))
            for key in knownKeys {
                #expect(!strings.preferenceKeyLabel(key).isEmpty)
                #expect(strings.preferenceHint(key)?.isEmpty == false)
                #expect(!strings.preferenceSourceLabel("profile").isEmpty)
                #expect(!strings.preferenceSourceLabel("default").isEmpty)
            }
            for section in ["interface", "playback", "subtitles", "accessibility", "discovery", "experiments"] {
                #expect(!strings.preferenceSectionTitle(section).isEmpty)
            }
            #expect(strings.preferenceSectionTitle("experiments") == "experiments")
            for option in ["stay", "home", "details", "ask", "resume", "restart", "off", "always", "foreign_audio", "smart", "recent"] {
                #expect(!strings.preferenceOptionLabel(key: "k", option: option).isEmpty)
            }
            #expect(!strings.preferenceLanguageLabel("").isEmpty)
            for code in AppStrings.preferenceLanguageCodes {
                #expect(!strings.preferenceLanguageLabel(code).isEmpty)
            }
            for localeOption in AppLocale.allCases {
                #expect(!localeOption.nativeName.isEmpty)
            }
        }
    }
}
