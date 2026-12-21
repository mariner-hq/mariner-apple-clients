import Foundation
import MarinerKit
import Observation

/// Owns the registry-driven preferences store shared by the native Settings
/// window and Account's preferences sheet. One store exists per signed-in
/// session; session changes, expiry and sign-out replace or drop it so an old
/// account's preferences can never leak into the next session.
@MainActor
@Observable
final class MacSettingsModel {
    private let language: LanguageStore
    private(set) var store: PreferencesStore?
    private(set) var sessionID: UUID?
    private(set) var hasRequestedLoad = false

    init(language: LanguageStore) {
        self.language = language
    }

    /// Rebinds to the active session. Repeating the same session id keeps the
    /// existing shared store so Settings and Account observe one source.
    func bind(to session: SessionStore.Session?) {
        let nextID = session?.id
        guard nextID != sessionID || (nextID != nil && store == nil) else { return }
        sessionID = nextID
        hasRequestedLoad = false
        store = nextID == nil ? nil : PreferencesStore(language: language)
    }

    func clear() {
        bind(to: nil)
    }

    func loadIfNeeded(sessionStore: SessionStore, client: MarinerClient) async {
        guard let active = sessionStore.currentSession,
              sessionStore.isCurrent(client),
              active.id == client.cacheNamespace
        else { return }
        if sessionID != active.id || store == nil {
            bind(to: active)
        }
        guard !hasRequestedLoad, let store else { return }
        hasRequestedLoad = true
        await store.load(client: client)
        finishLoad(store: store, client: client, sessionStore: sessionStore)
        resetLoadFlagIfCancelled(store: store)
    }

    func reload(sessionStore: SessionStore, client: MarinerClient) async {
        guard let active = sessionStore.currentSession,
              sessionStore.isCurrent(client),
              active.id == client.cacheNamespace
        else { return }
        if sessionID != active.id || store == nil {
            bind(to: active)
        }
        guard let store else { return }
        hasRequestedLoad = true
        await store.load(client: client)
        finishLoad(store: store, client: client, sessionStore: sessionStore)
        resetLoadFlagIfCancelled(store: store)
    }

    @discardableResult
    func submit(
        _ pref: PreferenceValue,
        value: JSONValue,
        sessionStore: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard isCurrent(sessionStore: sessionStore, client: client), let store else {
            return .ignored
        }
        await store.submit(pref, value: value, client: client)
        if let outcome = settle(store, pref: pref, client: client, sessionStore: sessionStore) {
            return outcome
        }
        return .applied
    }

    @discardableResult
    func reset(
        _ pref: PreferenceValue,
        sessionStore: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard isCurrent(sessionStore: sessionStore, client: client), let store else {
            return .ignored
        }
        await store.reset(pref, client: client)
        if let outcome = settle(store, pref: pref, client: client, sessionStore: sessionStore) {
            return outcome
        }
        return .applied
    }

    private func isCurrent(sessionStore: SessionStore, client: MarinerClient) -> Bool {
        sessionStore.isCurrent(client)
            && sessionID == client.cacheNamespace
            && store != nil
    }

    private func settle(
        _ store: PreferencesStore,
        pref: PreferenceValue,
        client: MarinerClient,
        sessionStore: SessionStore
    ) -> MacAccountActionResult? {
        guard self.store === store else { return .ignored }
        if store.authExpired {
            let current = sessionStore.isCurrent(client)
            if current {
                sessionStore.handleUnauthorized(for: client)
            }
            if sessionID == client.cacheNamespace || sessionStore.currentSession == nil {
                clear()
            }
            return current ? .unauthorized : .ignored
        }
        guard sessionStore.isCurrent(client), sessionID == client.cacheNamespace else {
            return .ignored
        }
        if let message = store.rowError(for: pref.key) {
            return .failed(message)
        }
        return nil
    }

    private func finishLoad(
        store: PreferencesStore,
        client: MarinerClient,
        sessionStore: SessionStore
    ) {
        guard self.store === store else { return }
        if store.authExpired {
            let current = sessionStore.isCurrent(client)
            if current {
                sessionStore.handleUnauthorized(for: client)
            }
            if sessionID == client.cacheNamespace || sessionStore.currentSession == nil {
                clear()
            }
        }
    }

    /// A view or sheet dismissal cancels its load task before any preferences
    /// arrive. Release the requested flag so retry and reopen can load instead
    /// of getting stuck on an empty, non-retryable state.
    private func resetLoadFlagIfCancelled(store: PreferencesStore) {
        guard Task.isCancelled, self.store === store else { return }
        guard store.preferences.isEmpty, store.errorMessage == nil, !store.isLoading else {
            return
        }
        hasRequestedLoad = false
    }
}
