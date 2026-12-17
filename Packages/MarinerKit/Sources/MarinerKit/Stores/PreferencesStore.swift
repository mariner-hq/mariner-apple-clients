import Foundation
import Observation

/// Loads and mutates the viewer's profile preferences through the registry
/// endpoints. The server exposes labels via keys; the UI maps them to localized
/// text and control types from `kind`, `options`, `min` and `max`.
@MainActor
@Observable
public final class PreferencesStore {
    public private(set) var preferences: [PreferenceValue] = []
    private var loadState = StoreLoadState()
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
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        let outcome = await StoreOperation.run { try await client.preferences() }
        if let response = outcome.applyPrimary(to: &loadState) {
            preferences = response.preferences
        }
    }

    public func set(_ pref: PreferenceValue, value: JSONValue, client: MarinerClient) async {
        guard !savingKeys.contains(pref.key) else { return }
        savingKeys.insert(pref.key)
        loadState.errorMessage = nil
        defer { savingKeys.remove(pref.key) }
        let outcome = await StoreOperation.run {
            try await client.setPreference(key: pref.key, value: value)
        }
        if let applied = outcome.applyMutation(to: &loadState) {
            update(key: pref.key, value: applied.value, source: applied.source)
        }
    }

    public func reset(_ pref: PreferenceValue, client: MarinerClient) async {
        guard !savingKeys.contains(pref.key) else { return }
        savingKeys.insert(pref.key)
        loadState.errorMessage = nil
        defer { savingKeys.remove(pref.key) }
        let outcome = await StoreOperation.run {
            try await client.deletePreference(key: pref.key)
        }
        guard outcome.applyMutation(to: &loadState) != nil else { return }
        let refresh = await StoreOperation.run { try await client.preferences() }
        switch refresh {
        case let .success(response):
            preferences = response.preferences
        case .unauthorized:
            MarinerLog.store.info("Preferences refresh after reset saw an expired session")
        case .failure:
            MarinerLog.store.info("Preferences refresh after reset failed")
        }
    }

    private func update(key: String, value: JSONValue, source: String) {
        guard let index = preferences.firstIndex(where: { $0.key == key }) else { return }
        let old = preferences[index]
        preferences[index] = PreferenceValue(
            key: old.key,
            value: value,
            source: source,
            kind: old.kind,
            section: old.section,
            options: old.options,
            hidden: old.hidden,
            min: old.min,
            max: old.max
        )
    }
}
