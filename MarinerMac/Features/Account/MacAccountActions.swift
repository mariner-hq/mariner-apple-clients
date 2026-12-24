import Foundation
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

/// Explicit sign-out always starts from a confirmation state, independent of
/// whether local downloads have been loaded or restored yet.
struct MacAccountSignOutConfirmation: Equatable, Sendable {
    private var pendingClientID: UUID?

    var isPresented: Bool { pendingClientID != nil }

    mutating func request(for client: MarinerClient) {
        pendingClientID = client.cacheNamespace
    }

    mutating func cancel() {
        pendingClientID = nil
    }

    /// A replacement viewer cannot inherit a pending confirmation.
    mutating func confirm(for client: MarinerClient) -> Bool {
        defer { cancel() }
        return pendingClientID == client.cacheNamespace
    }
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

    static func loadStats(
        account: AccountStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client) else { return .ignored }
        await account.loadStats(client: client)
        if let expiry = resolveExpiry(authExpired: account.authExpired, store: store, client: client) {
            return expiry
        }
        guard store.isCurrent(client) else { return .ignored }
        if let message = account.statsError {
            return .failed(message)
        }
        return .applied
    }

    static func saveProfile(
        displayName: String,
        avatarKey: String?,
        account: AccountStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client) else { return .ignored }
        guard displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return .ignored
        }
        if let updated = await account.saveProfile(
            displayName: displayName,
            avatarKey: avatarKey,
            client: client
        ) {
            guard store.updateProfile(updated, for: client) else { return .ignored }
            return .applied
        }
        if let expiry = resolveExpiry(authExpired: account.authExpired, store: store, client: client) {
            return expiry
        }
        guard store.isCurrent(client) else { return .ignored }
        if let message = account.profileError {
            return .failed(message)
        }
        return .ignored
    }

    static func changePassword(
        currentPassword: String,
        newPassword: String,
        account: AccountStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client) else { return .ignored }
        guard !currentPassword.isEmpty, !newPassword.isEmpty else { return .ignored }
        let changed = await account.changePassword(
            currentPassword: currentPassword,
            newPassword: newPassword,
            client: client
        )
        if let expiry = resolveExpiry(authExpired: account.authExpired, store: store, client: client) {
            return expiry
        }
        guard store.isCurrent(client) else { return .ignored }
        if changed { return .applied }
        if let message = account.passwordError {
            return .failed(message)
        }
        return .ignored
    }

    static func unlockPin(
        _ pin: String,
        account: AccountStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client) else { return .ignored }
        let unlocked = await account.unlockRestrictedContent(pin: pin, client: client)
        if let expiry = resolveExpiry(authExpired: account.authExpired, store: store, client: client) {
            return expiry
        }
        guard store.isCurrent(client) else { return .ignored }
        if unlocked {
            store.itemEnrichment?.invalidateCache(for: client)
            return .applied
        }
        if let message = account.pinError {
            return .failed(message)
        }
        return .ignored
    }

    static func loadDevices(
        devices: DevicesStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client) else { return .ignored }
        await devices.load(client: client)
        return resolveDevices(
            devices: devices,
            succeeded: devices.errorMessage == nil,
            store: store,
            client: client
        )
    }

    static func renameDevice(
        id: String,
        name: String?,
        devices: DevicesStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client) else { return .ignored }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        var normalized: String?
        if let trimmed, !trimmed.isEmpty {
            normalized = trimmed
        } else {
            normalized = nil
        }
        let succeeded = await devices.rename(id: id, name: normalized, client: client)
        return resolveDevices(devices: devices, succeeded: succeeded, store: store, client: client)
    }

    static func mergeDevice(
        id: String,
        into targetId: String,
        devices: DevicesStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client) else { return .ignored }
        guard !id.isEmpty, !targetId.isEmpty, id != targetId else { return .ignored }
        let succeeded = await devices.merge(id: id, into: targetId, client: client)
        return resolveDevices(devices: devices, succeeded: succeeded, store: store, client: client)
    }

    static func revokeDevice(
        id: String,
        devices: DevicesStore,
        store: SessionStore,
        client: MarinerClient
    ) async -> MacAccountActionResult {
        guard store.isCurrent(client) else { return .ignored }
        let succeeded = await devices.revoke(id: id, client: client)
        return resolveDevices(devices: devices, succeeded: succeeded, store: store, client: client)
    }

    /// SessionStore clears credentials immediately and keeps saved downloads
    /// for this account. Server logout is best-effort.
    static func signOut(store: SessionStore, client: MarinerClient) {
        guard store.isCurrent(client) else { return }
        store.signOut(for: client)
    }

    private static func resolveExpiry(
        authExpired: Bool,
        store: SessionStore,
        client: MarinerClient
    ) -> MacAccountActionResult? {
        guard authExpired else { return nil }
        guard store.isCurrent(client) else { return .ignored }
        store.handleUnauthorized(for: client)
        return .unauthorized
    }

    private static func resolveDevices(
        devices: DevicesStore,
        succeeded: Bool,
        store: SessionStore,
        client: MarinerClient
    ) -> MacAccountActionResult {
        if let expiry = resolveExpiry(
            authExpired: devices.authExpired,
            store: store,
            client: client
        ) {
            return expiry
        }
        guard store.isCurrent(client) else { return .ignored }
        if let message = devices.errorMessage {
            return .failed(message)
        }
        return succeeded ? .applied : .ignored
    }
}
