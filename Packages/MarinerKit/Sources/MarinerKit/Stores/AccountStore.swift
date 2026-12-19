import Foundation
import Observation

/// Owns viewer account mutations and stats loading so Account views stay
/// declarative and these flows are testable without SwiftUI.
@MainActor
@Observable
public final class AccountStore {
    private struct PinRejected: LocalizedError {
        var errorDescription: String? { AppLanguage.strings.account.pinError }
    }

    public private(set) var stats: UserStats?
    public private(set) var profileError: String?
    public private(set) var isSavingProfile = false
    public private(set) var passwordError: String?
    public private(set) var passwordNotice: String?
    public private(set) var isChangingPassword = false
    public private(set) var pinError: String?
    public private(set) var pinNotice: String?
    public private(set) var isUnlockingPin = false
    private var loadState = StoreLoadState()
    public var authExpired: Bool { loadState.authExpired }
    public var isLoadingStats: Bool { loadState.isLoading }
    public var statsError: String? { loadState.errorMessage }

    public init() {}

    public func loadStats(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable { try await client.userStats() }
        guard loadState.finishRequest(id) else { return }
        guard let outcome else { return }
        if let value = outcome.applyPrimary(to: &loadState, since: revision) {
            stats = value
        } else if !outcome.isUnauthorized {
            MarinerLog.network.info("Watch stats could not be loaded")
        }
    }

    /// Returns the refreshed profile on success so the caller can update the
    /// cached session user.
    public func saveProfile(
        displayName: String,
        avatarKey: String?,
        client: MarinerClient
    ) async -> UserProfile? {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSavingProfile else { return nil }
        isSavingProfile = true
        profileError = nil
        defer { isSavingProfile = false }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.updateProfile(displayName: trimmed, avatarKey: avatarKey)
        }
        guard let outcome else { return nil }
        switch outcome {
        case let .success(updated):
            loadState.recordSuccess(since: revision)
            return updated
        case .unauthorized:
            loadState.recordExpiry()
        case let .failure(message):
            profileError = message
        }
        return nil
    }

    public func changePassword(
        currentPassword: String,
        newPassword: String,
        client: MarinerClient
    ) async -> Bool {
        guard !isChangingPassword, !currentPassword.isEmpty, !newPassword.isEmpty else { return false }
        isChangingPassword = true
        passwordError = nil
        passwordNotice = nil
        defer { isChangingPassword = false }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.changePassword(
                currentPassword: currentPassword,
                newPassword: newPassword
            )
        }
        guard let outcome else { return false }
        switch outcome {
        case .success:
            loadState.recordSuccess(since: revision)
            passwordNotice = AppLanguage.strings.account.passwordChanged
            return true
        case .unauthorized:
            loadState.recordExpiry()
        case let .failure(message):
            passwordError = message
        }
        return false
    }

    /// Returns true when the PIN was accepted. A confirmed wrong PIN surfaces
    /// the localized alert message without expiring the session; validation
    /// and server errors keep their own text.
    public func unlockRestrictedContent(pin: String, client: MarinerClient) async -> Bool {
        let code = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !isUnlockingPin else { return false }
        isUnlockingPin = true
        pinError = nil
        defer { isUnlockingPin = false }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable { () async throws -> Void in
            do {
                try await client.overridePin(code)
            } catch let error as MarinerError {
                // Only a confirmed wrong-PIN 401 maps to the localized PIN
                // message; auth/me validation errors keep their own text.
                if case let .server(status, _, _) = error, status == 401 {
                    throw PinRejected()
                }
                throw error
            }
        }
        guard let outcome else { return false }
        switch outcome {
        case .success:
            loadState.recordSuccess(since: revision)
            pinNotice = AppLanguage.strings.account.pinUnlocked
            return true
        case .unauthorized:
            loadState.recordExpiry()
        case let .failure(message):
            pinError = message
        }
        return false
    }
}
