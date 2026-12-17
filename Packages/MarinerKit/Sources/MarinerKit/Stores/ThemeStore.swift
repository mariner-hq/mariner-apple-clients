import Foundation
import Observation

/// Loads the server-resolved theme boot payload for the signed-in profile,
/// publishes the palette snapshot and refreshes the server theme catalog.
@MainActor
@Observable
public final class ThemeStore {
    public private(set) var current: ThemeSnapshot = .marinerDark
    public private(set) var resolvedTheme: ResolvedTheme?
    public private(set) var catalog: [ThemeSummary] = []
    public private(set) var isLoading = false
    public private(set) var catalogLoading = false
    public private(set) var errorMessage: String?
    public private(set) var catalogError: String?

    public init() {}

    /// Semantic layout roles resolved from the active snapshot. Views receive
    /// this through the SwiftUI environment rather than reading `ThemeRuntime`.
    public var layout: MarinerThemeLayout {
        MarinerThemeLayout(themeLayout: current.layout)
    }

    /// Web parity: kid profiles never show rating text; otherwise the active
    /// theme capability decides.
    public func shouldShowRatingText(
        profileKind: String,
        snapshot: ThemeSnapshot? = nil
    ) -> Bool {
        guard profileKind != "kid" else { return false }
        return (snapshot ?? current).capabilities.showRatingText
    }

    public func load(client: MarinerClient) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let theme = try await client.themeBoot()
            apply(theme)
        } catch {
            // A missing boot script must never break the app: keep the current
            // (or embedded default) palette.
            errorMessage = error.localizedDescription
        }
    }

    public func loadCatalog(client: MarinerClient) async {
        catalogLoading = true
        catalogError = nil
        defer { catalogLoading = false }
        do {
            catalog = try await client.themes()
        } catch {
            catalogError = error.localizedDescription
        }
    }

    /// Saves the profile theme override, reloads the boot payload and returns
    /// the updated profile so the session cache stays current.
    public func selectTheme(id: String?, client: MarinerClient) async throws -> UserProfile {
        let profile = try await client.setTheme(themeId: id)
        await load(client: client)
        return profile
    }

    public func reset() {
        resolvedTheme = nil
        let snapshot = ThemeSnapshot.marinerDark
        ThemeRuntime.apply(snapshot)
        current = snapshot
    }

    private func apply(_ theme: ResolvedTheme) {
        let snapshot = ThemeSnapshot(resolvedTheme: theme)
        resolvedTheme = theme
        ThemeRuntime.apply(snapshot)
        current = snapshot
    }
}
