import Foundation
import Observation

/// A theme selection cannot run while the server's theming kill switch is off.
public enum ThemeSelectionError: Error, Equatable, Sendable {
    case engineDisabled
}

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
    /// Mirror of the boot script's engine flag. When false, the server pins
    /// everyone to the built-in default and profile theme actions are hidden.
    public private(set) var isEngineEnabled = true
    /// Whether the first boot resolution for the bound session has finished or
    /// failed open. Catalog loads and selections wait for this boundary.
    public private(set) var isBootSettled = false
    @ObservationIgnored private var session = AppearanceSession.standalone()
    @ObservationIgnored private var boot = AppearanceRequests()
    @ObservationIgnored private var listing = AppearanceRequests()
    @ObservationIgnored private var bootWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    private let fetchBoot: @Sendable (MarinerClient) async throws -> ThemeBootPayload
    private let fetchCatalog: @Sendable (MarinerClient) async throws -> [ThemeSummary]
    private let publish: @Sendable (ThemeSnapshot) -> Void

    public convenience init() {
        self.init(
            fetchBoot: { try await $0.themeBootPayload() },
            publish: ThemeRuntime.apply
        )
    }

    init(
        fetchTheme: @escaping @Sendable (MarinerClient) async throws -> ResolvedTheme = { try await $0.themeBoot() },
        fetchCatalog: @escaping @Sendable (MarinerClient) async throws -> [ThemeSummary] = { try await $0.themes() },
        publish: @escaping @Sendable (ThemeSnapshot) -> Void
    ) {
        self.fetchBoot = { client in
            ThemeBootPayload(theme: try await fetchTheme(client))
        }
        self.fetchCatalog = fetchCatalog
        self.publish = publish
    }

    init(
        fetchBoot: @escaping @Sendable (MarinerClient) async throws -> ThemeBootPayload,
        fetchCatalog: @escaping @Sendable (MarinerClient) async throws -> [ThemeSummary] = { try await $0.themes() },
        publish: @escaping @Sendable (ThemeSnapshot) -> Void
    ) {
        self.fetchBoot = fetchBoot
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

    /// The picker marks only the profile's saved override against this store's
    /// loaded catalog. Inherited effective themes (`current.id`) never count as
    /// a saved selection, and a deleted override falls back to Server default
    /// like the web picker.
    public func selection(profileThemeID: String?) -> ThemeSelection {
        guard let profileThemeID,
              catalog.contains(where: { $0.id == profileThemeID })
        else {
            return .serverDefault
        }
        return .profileOverride(id: profileThemeID)
    }

    public func load(client: MarinerClient) async {
        guard session.accept(client, onChange: reset), let id = boot.begin() else { return }
        defer {
            if boot.owns(id) {
                boot.finish(id)
                if !isBootSettled { settleBoot() }
            }
        }
        await refresh(client: client, request: id)
    }

    private func refresh(client: MarinerClient, request: UUID) async {
        isLoading = true
        errorMessage = nil
        defer { if boot.owns(request) { isLoading = false } }
        do {
            let payload = try await fetchBoot(client)
            guard boot.accepts(request) else { return }
            apply(payload.theme, engineEnabled: payload.engineEnabled)
        } catch {
            guard boot.accepts(request) else { return }
            // A missing boot script must never break the app: keep the current
            // (or embedded default) palette.
            errorMessage = error.localizedDescription
        }
    }

    public func loadCatalog(client: MarinerClient) async {
        guard session.accept(client, onChange: reset) else { return }
        do {
            try await waitForBootSettled()
        } catch {
            return
        }
        guard session.accept(client, onChange: reset),
              isEngineEnabled,
              let request = listing.begin()
        else { return }
        catalogLoading = true
        catalogError = nil
        defer {
            if listing.owns(request) { catalogLoading = false }
            listing.finish(request)
        }
        do {
            let result = try await fetchCatalog(client)
            guard isEngineEnabled, listing.accepts(request) else { return }
            catalog = result
        } catch {
            guard isEngineEnabled, listing.accepts(request) else { return }
            catalogError = error.localizedDescription
        }
    }

    /// Saves the profile theme override, reloads the boot payload and returns
    /// the updated profile so the session cache stays current. The save waits
    /// for the session boot boundary so an early tap cannot supersede boot; a
    /// disabled engine ignores profile themes, so no request is issued.
    public func selectTheme(id: String?, client: MarinerClient) async throws -> UserProfile {
        guard session.accept(client, onChange: reset) else { throw CancellationError() }
        do {
            try await waitForBootSettled()
        } catch {
            throw CancellationError()
        }
        guard session.accept(client, onChange: reset) else { throw CancellationError() }
        guard isEngineEnabled else { throw ThemeSelectionError.engineDisabled }
        guard let request = boot.begin(selection: true) else { throw CancellationError() }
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
        let waiters = bootWaiters
        bootWaiters.removeAll()
        isLoading = false
        catalogLoading = false
        errorMessage = nil
        catalogError = nil
        catalog = []
        resolvedTheme = nil
        isEngineEnabled = true
        isBootSettled = false
        let snapshot = ThemeSnapshot.marinerDark
        publish(snapshot)
        current = snapshot
        for continuation in waiters.values {
            continuation.resume(throwing: CancellationError())
        }
    }

    private func settleBoot() {
        guard !isBootSettled else { return }
        isBootSettled = true
        let waiters = bootWaiters
        bootWaiters.removeAll()
        for continuation in waiters.values {
            continuation.resume()
        }
    }

    private func waitForBootSettled() async throws {
        if isBootSettled { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if isBootSettled {
                    continuation.resume()
                } else {
                    bootWaiters[id] = continuation
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard let self,
                      let continuation = self.bootWaiters.removeValue(forKey: id)
                else { return }
                continuation.resume(throwing: CancellationError())
            }
        }
    }

    private func apply(_ theme: ResolvedTheme, engineEnabled: Bool) {
        let snapshot = ThemeSnapshot(resolvedTheme: theme)
        resolvedTheme = theme
        isEngineEnabled = engineEnabled
        if !engineEnabled {
            catalog = []
            catalogError = nil
            listing = AppearanceRequests()
            catalogLoading = false
        }
        publish(snapshot)
        current = snapshot
    }
}
