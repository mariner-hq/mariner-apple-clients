import Foundation
import Observation

/// Loads and mutates the viewer's profile preferences through the registry
/// endpoints. The server exposes labels via keys; the UI maps them to localized
/// text and control types from `kind`, `options`, `min` and `max`.
@MainActor
@Observable
public final class PreferencesStore {
    public private(set) var preferences: [PreferenceValue] = []
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false
    public private(set) var savingKeys: Set<String> = []

    public init() {}

    public var visiblePreferences: [PreferenceValue] {
        preferences.filter { !$0.hidden && $0.section != "onboarding" }
    }

    public func preferences(in section: String) -> [PreferenceValue] {
        visiblePreferences.filter { $0.section == section }
    }

    public func load(client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            preferences = try await client.preferences().preferences
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func set(_ pref: PreferenceValue, value: JSONValue, client: MarinerClient) async {
        guard !savingKeys.contains(pref.key) else { return }
        savingKeys.insert(pref.key)
        errorMessage = nil
        defer { savingKeys.remove(pref.key) }
        do {
            let applied = try await client.setPreference(key: pref.key, value: value)
            update(key: pref.key, value: applied.value, source: applied.source)
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func reset(_ pref: PreferenceValue, client: MarinerClient) async {
        guard !savingKeys.contains(pref.key) else { return }
        savingKeys.insert(pref.key)
        errorMessage = nil
        defer { savingKeys.remove(pref.key) }
        do {
            try await client.deletePreference(key: pref.key)
            authExpired = false
            if let refreshed = try? await client.preferences() {
                preferences = refreshed.preferences
            }
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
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
