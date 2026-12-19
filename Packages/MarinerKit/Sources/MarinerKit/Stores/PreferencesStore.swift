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
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }
    public private(set) var savingKeys: Set<String> = []

    public init() {}

    public var visiblePreferences: [PreferenceValue] {
        preferences.filter { !$0.hidden && $0.section != "onboarding" }
    }

    public func preferences(in section: String) -> [PreferenceValue] {
        visiblePreferences.filter { $0.section == section }
    }

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        pendingLoadUpdates.removeAll()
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
        }
    }

    public func set(_ pref: PreferenceValue, value: JSONValue, client: MarinerClient) async {
        guard !savingKeys.contains(pref.key) else { return }
        savingKeys.insert(pref.key)
        loadState.errorMessage = nil
        defer { savingKeys.remove(pref.key) }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.setPreference(key: pref.key, value: value)
        }
        guard let outcome else { return }
        guard let applied = outcome.applyMutation(to: &loadState, since: revision) else { return }
        record(PreferenceUpdate(key: pref.key, value: applied.value, source: applied.source))
    }

    public func reset(_ pref: PreferenceValue, client: MarinerClient) async {
        guard !savingKeys.contains(pref.key) else { return }
        savingKeys.insert(pref.key)
        loadState.errorMessage = nil
        defer { savingKeys.remove(pref.key) }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.deletePreference(key: pref.key)
        }
        guard let outcome else { return }
        guard outcome.applyMutation(to: &loadState, since: revision) != nil else { return }
        guard !loadState.authExpired else { return }
        await load(client: client)
    }

    private func record(_ update: PreferenceUpdate) {
        if loadState.isLoading {
            pendingLoadUpdates.append(update)
        }
        apply(update, to: &preferences)
    }

    private func apply(_ update: PreferenceUpdate, to list: inout [PreferenceValue]) {
        guard let index = list.firstIndex(where: { $0.key == update.key }) else { return }
        let old = list[index]
        list[index] = PreferenceValue(
            key: old.key,
            value: update.value,
            source: update.source,
            kind: old.kind,
            section: old.section,
            options: old.options,
            hidden: old.hidden,
            min: old.min,
            max: old.max
        )
    }
}
