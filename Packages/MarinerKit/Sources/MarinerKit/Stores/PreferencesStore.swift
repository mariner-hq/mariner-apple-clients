import Foundation
import Observation

/// Loads and mutates the viewer's profile preferences through the registry
/// endpoints. The server exposes labels via keys; the UI maps them to localized
/// text and control types from `kind`, `options`, `min` and `max`.
@MainActor
@Observable
public final class PreferencesStore {
    private struct PreferenceUpdate: Sendable {
        let key: String
        let value: JSONValue
        let source: String
    }

    public private(set) var preferences: [PreferenceValue] = []
    private var loadState = StoreLoadState()
    @ObservationIgnored private var pendingLoadUpdates: [PreferenceUpdate] = []
    /// Optimistic values shown while a write is in flight; confirmed server
    /// snapshots in `preferences` stay untouched until the write succeeds.
    private var optimisticValues: [String: PreferenceUpdate] = [:]
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }
    public private(set) var savingKeys: Set<String> = []
    public private(set) var rowErrors: [String: String] = [:]

    public init() {}

    public var visiblePreferences: [PreferenceValue] {
        preferences.compactMap { pref in
            let shown = displayed(pref)
            return shown.hidden || shown.section == "onboarding" ? nil : shown
        }
    }

    /// Visible sections in the order the server returned them.
    public var sections: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for pref in visiblePreferences where seen.insert(pref.section).inserted {
            ordered.append(pref.section)
        }
        return ordered
    }

    public var hasRowErrors: Bool { !rowErrors.isEmpty }

    public func preferences(in section: String) -> [PreferenceValue] {
        visiblePreferences.filter { $0.section == section }
    }

    public func rowError(for key: String) -> String? {
        rowErrors[key]
    }

    /// Rows that depend on another preference are disabled without touching
    /// their stored value. Uses the optimistic autoplay value so the
    /// dependent wait slider disables immediately.
    public func isDisabled(_ pref: PreferenceValue) -> Bool {
        guard pref.key == "playback.next_up_wait" else { return false }
        let autoplay = visiblePreferences.first { $0.key == "playback.autoplay_next" }
        return autoplay?.boolValue == false
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        pendingLoadUpdates.removeAll()
        rowErrors.removeAll()
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable { try await client.preferences() }
        guard loadState.finishRequest(id) else { return }
        let updates = pendingLoadUpdates
        pendingLoadUpdates.removeAll()
        guard let outcome else { return }
        if let response = outcome.applyPrimary(to: &loadState, since: revision) {
            var merged = response.preferences
            for update in updates {
                apply(update, to: &merged)
            }
            preferences = merged
            rowErrors.removeAll()
        }
    }

    public func set(_ pref: PreferenceValue, value: JSONValue, client: MarinerClient) async {
        guard !savingKeys.contains(pref.key) else { return }
        savingKeys.insert(pref.key)
        rowErrors[pref.key] = nil
        loadState.errorMessage = nil
        optimisticValues[pref.key] = PreferenceUpdate(
            key: pref.key,
            value: value,
            source: "profile"
        )
        defer { savingKeys.remove(pref.key) }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.setPreference(key: pref.key, value: value)
        }
        guard let outcome else {
            optimisticValues[pref.key] = nil
            return
        }
        guard let applied = outcome.applyMutation(to: &loadState, since: revision) else {
            optimisticValues[pref.key] = nil
            if !loadState.authExpired, let message = loadState.errorMessage {
                rowErrors[pref.key] = message
            }
            return
        }
        optimisticValues[pref.key] = nil
        record(PreferenceUpdate(key: pref.key, value: applied.value, source: applied.source))
    }

    public func reset(_ pref: PreferenceValue, client: MarinerClient) async {
        guard !savingKeys.contains(pref.key) else { return }
        savingKeys.insert(pref.key)
        rowErrors[pref.key] = nil
        loadState.errorMessage = nil
        defer { savingKeys.remove(pref.key) }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.deletePreference(key: pref.key)
        }
        guard let outcome else { return }
        guard outcome.applyMutation(to: &loadState, since: revision) != nil else {
            if !loadState.authExpired, let message = loadState.errorMessage {
                rowErrors[pref.key] = message
            }
            return
        }
        guard !loadState.authExpired else { return }
        await load(client: client)
    }

    private func record(_ update: PreferenceUpdate) {
        if loadState.isLoading {
            pendingLoadUpdates.append(update)
        }
        apply(update, to: &preferences)
    }

    private func displayed(_ pref: PreferenceValue) -> PreferenceValue {
        guard let optimistic = optimisticValues[pref.key] else { return pref }
        return copied(pref, value: optimistic.value, source: optimistic.source)
    }

    private func apply(_ update: PreferenceUpdate, to list: inout [PreferenceValue]) {
        guard let index = list.firstIndex(where: { $0.key == update.key }) else { return }
        list[index] = copied(list[index], value: update.value, source: update.source)
    }

    private func copied(
        _ pref: PreferenceValue,
        value: JSONValue,
        source: String
    ) -> PreferenceValue {
        PreferenceValue(
            key: pref.key,
            value: value,
            source: source,
            kind: pref.kind,
            section: pref.section,
            options: pref.options,
            hidden: pref.hidden,
            min: pref.min,
            max: pref.max
        )
    }
}
