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
    @ObservationIgnored private var session = AppearanceSession.standalone()
    @ObservationIgnored private var boot = AppearanceRequests()
    @ObservationIgnored private var listing = AppearanceRequests()

    private let fetchTheme: @Sendable (MarinerClient) async throws -> ResolvedTheme
    private let fetchCatalog: @Sendable (MarinerClient) async throws -> [ThemeSummary]
    private let publish: @Sendable (ThemeSnapshot) -> Void

    public convenience init() {
        self.init(publish: ThemeRuntime.apply)
    }

    init(
        fetchTheme: @escaping @Sendable (MarinerClient) async throws -> ResolvedTheme = { try await $0.themeBoot() },
        fetchCatalog: @escaping @Sendable (MarinerClient) async throws -> [ThemeSummary] = { try await $0.themes() },
        publish: @escaping @Sendable (ThemeSnapshot) -> Void
    ) {
        self.fetchTheme = fetchTheme
        self.fetchCatalog = fetchCatalog
        self.publish = publish
    }

    public func bind(to client: MarinerClient?) {
        let next = AppearanceSession.bound(client?.cacheNamespace)
        guard next != session else { return }
        session = next
        reset()
    }

    /// Use native tabs for all server navigation placements. Profile
    /// restrictions still apply if a theme supplies the full destination set.
    public func navigationSet(profileKind: String) -> MarinerNavSet {
        if profileKind == "kid" { return .kid }
        if profileKind == "grandparent", layout.navSet == .full { return .simple }
        return layout.navSet
    }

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
        guard session.accept(client, onChange: reset), let id = boot.begin() else { return }
        defer { boot.finish(id) }
        await refresh(client: client, request: id)
    }

    private func refresh(client: MarinerClient, request: UUID) async {
        isLoading = true
        errorMessage = nil
        defer { if boot.owns(request) { isLoading = false } }
        do {
            let theme = try await fetchTheme(client)
            guard boot.accepts(request) else { return }
            apply(theme)
        } catch {
            guard boot.accepts(request) else { return }
            // A missing boot script must never break the app: keep the current
            // (or embedded default) palette.
            errorMessage = error.localizedDescription
        }
    }

    public func loadCatalog(client: MarinerClient) async {
        guard session.accept(client, onChange: reset), let request = listing.begin() else { return }
        catalogLoading = true
        catalogError = nil
        defer {
            if listing.owns(request) { catalogLoading = false }
            listing.finish(request)
        }
        do {
            let result = try await fetchCatalog(client)
            guard listing.accepts(request) else { return }
            catalog = result
        } catch {
            guard listing.accepts(request) else { return }
            catalogError = error.localizedDescription
        }
    }

    /// Saves the profile theme override, reloads the boot payload and returns
    /// the updated profile so the session cache stays current.
    public func selectTheme(id: String?, client: MarinerClient) async throws -> UserProfile {
        guard session.accept(client, onChange: reset), let request = boot.begin(selection: true)
        else { throw CancellationError() }
        defer { boot.finish(request) }
        isLoading = false
        errorMessage = nil
        do {
            let profile = try await client.setTheme(themeId: id)
            guard boot.accepts(request) else { throw CancellationError() }
            await refresh(client: client, request: request)
            guard boot.accepts(request) else { throw CancellationError() }
            return profile
        } catch {
            guard boot.accepts(request) else { throw CancellationError() }
            throw error
        }
    }

    public func reset() {
        boot = AppearanceRequests()
        listing = AppearanceRequests()
        isLoading = false
        catalogLoading = false
        errorMessage = nil
        catalogError = nil
        catalog = []
        resolvedTheme = nil
        let snapshot = ThemeSnapshot.marinerDark
        publish(snapshot)
        current = snapshot
    }

    private func apply(_ theme: ResolvedTheme) {
        let snapshot = ThemeSnapshot(resolvedTheme: theme)
        resolvedTheme = theme
        publish(snapshot)
        current = snapshot
    }
}
