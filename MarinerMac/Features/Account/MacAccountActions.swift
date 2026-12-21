import MarinerKit

/// View-independent outcome of an Account store action so the view and tests
/// share one error and session-expiry mapping.
enum MacAccountActionResult: Equatable, Sendable {
    case applied
    case cancelled
    case ignored
    case unauthorized
    case failed(String)
}

@MainActor
enum MacAccountActions {
    /// Appearance controls wait for the first boot resolution (or failed-open
    /// compatibility state) and stay hidden while the server theming engine is
    /// disabled.
    static func showsAppearanceSection(isBootSettled: Bool, isEngineEnabled: Bool) -> Bool {
        isBootSettled && isEngineEnabled
    }

    static func loadAppearanceCatalog(
        theme: ThemeStore,
        store: SessionStore,
        client: MarinerClient
    ) async {
        guard store.isCurrent(client),
              showsAppearanceSection(
                  isBootSettled: theme.isBootSettled,
                  isEngineEnabled: theme.isEngineEnabled
              )
        else { return }
        await theme.loadCatalog(client: client)
    }

    static func selectTheme(
        id: String?,
        theme: ThemeStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client),
              showsAppearanceSection(
                  isBootSettled: theme.isBootSettled,
                  isEngineEnabled: theme.isEngineEnabled
              )
        else { return .ignored }
        do {
            let profile = try await theme.selectTheme(id: id, client: client)
            store.updateProfile(profile, for: client)
            return .applied
        } catch is CancellationError {
            return .cancelled
        } catch ThemeSelectionError.engineDisabled {
            return .ignored
        } catch MarinerError.unauthorized {
            store.handleUnauthorized(for: client)
            return .unauthorized
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func selectLanguage(
        _ locale: AppLocale?,
        language: LanguageStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client) else { return .ignored }
        do {
            try await language.setLanguage(locale, client: client)
            return .applied
        } catch is CancellationError {
            return .cancelled
        } catch MarinerError.unauthorized {
            store.handleUnauthorized(for: client)
            return .unauthorized
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Local-first sign-out: clearing Keychain state and purging account-scoped
    /// cleanup starts synchronously in `SessionStore`; server logout is
    /// best-effort. A stale client can never sign out the current account.
    static func signOut(store: SessionStore, client: MarinerClient) {
        guard store.isCurrent(client) else { return }
        store.signOut(for: client)
    }
}
