import Foundation
import Observation

/// Owns viewer account mutations and stats loading so Account views stay
/// declarative and these flows are testable without SwiftUI.
@MainActor
@Observable
public final class AccountStore {
    public private(set) var stats: UserStats?
    public private(set) var profileError: String?
    public private(set) var isSavingProfile = false
    public private(set) var passwordError: String?
    public private(set) var passwordNotice: String?
    public private(set) var isChangingPassword = false
    public private(set) var pinError: String?
    public private(set) var pinNotice: String?
    public private(set) var isUnlockingPin = false
    public private(set) var authExpired = false

    public init() {}

    public func loadStats(client: MarinerClient) async {
        do {
            stats = try await client.userStats()
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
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
        do {
            let updated = try await client.updateProfile(
                displayName: trimmed,
                avatarKey: avatarKey
            )
            authExpired = false
            return updated
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            profileError = error.localizedDescription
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
        do {
            try await client.changePassword(
                currentPassword: currentPassword,
                newPassword: newPassword
            )
            passwordNotice = AppLanguage.strings.account.passwordChanged
            authExpired = false
            return true
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            passwordError = error.localizedDescription
        }
        return false
    }

    /// Returns true when the PIN was accepted. Incorrect/absent PINs surface a
    /// localized alert message without expiring the session.
    public func unlockRestrictedContent(pin: String, client: MarinerClient) async -> Bool {
        let code = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !isUnlockingPin else { return false }
        isUnlockingPin = true
        pinError = nil
        defer { isUnlockingPin = false }
        do {
            try await client.overridePin(code)
            pinNotice = AppLanguage.strings.account.pinUnlocked
            authExpired = false
            return true
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch let error as MarinerError {
            if case let .server(status, _, _) = error, status == 401 || status == 422 {
                pinError = AppLanguage.strings.account.pinError
            } else {
                pinError = error.localizedDescription
            }
        } catch {
            pinError = error.localizedDescription
        }
        return false
    }
}
