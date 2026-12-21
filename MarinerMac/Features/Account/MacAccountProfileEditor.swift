import MarinerKit
import SwiftUI

/// Display-name editor backed by `AccountStore`; preserving the signed-in
/// avatar key and refreshing the current session only on a confirmed save.
struct MacAccountProfileEditor: View {
    @MarinerStrings private var strings
    @Binding var displayName: String
    let user: User
    let session: SessionStore.Session
    let account: AccountStore
    @Environment(SessionStore.self) private var store
    @Environment(\.marinerLayout) private var layout

    private var canSave: Bool {
        !account.isSavingProfile
            && !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        MacAccountSection(title: strings.account.editProfile) {
            MacAccountCard {
                VStack(alignment: .leading, spacing: layout.density.textSpacing + 2) {
                    MacAccountField(strings.account.displayName) {
                        TextField(strings.account.displayName, text: $displayName)
                            .accessibilityLabel(strings.account.displayName)
                            .autocorrectionDisabled()
                            .onSubmit(save)
                    }
                    if let error = account.profileError {
                        Text(error)
                            .font(MarinerTypography.footnote)
                            .foregroundStyle(MarinerPalette.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: MarinerSpacing.sm) {
                        Button(strings.account.save, action: save)
                            .buttonStyle(MacAccountSecondaryButtonStyle())
                            .disabled(!canSave)
                            .accessibilityLabel(strings.account.save)
                        if account.isSavingProfile {
                            ProgressView()
                                .controlSize(.small)
                                .tint(MarinerPalette.accent)
                                .accessibilityLabel(strings.common.loading)
                        }
                    }
                }
            }
        }
    }

    private func save() {
        guard canSave else { return }
        let submittedName = displayName
        let avatarKey = user.profile.avatarKey
        Task {
            let result = await MacAccountActions.saveProfile(
                displayName: submittedName,
                avatarKey: avatarKey,
                account: account,
                store: store,
                client: session.client
            )
            if result == .applied {
                displayName = store.currentSession?.user.profile.displayName ?? submittedName
            }
        }
    }
}

/// Self-service password change backed by `AccountStore`. Wrong-current-password
/// rejections stay inline without signing out; only a confirmed expired
/// session clears the session through the shared action bridge.
struct MacAccountPasswordEditor: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let account: AccountStore
    @Environment(SessionStore.self) private var store
    @Environment(\.marinerLayout) private var layout
    @State private var currentPassword = ""
    @State private var newPassword = ""

    private var canSubmit: Bool {
        !account.isChangingPassword
            && !currentPassword.isEmpty
            && !newPassword.isEmpty
    }

    var body: some View {
        MacAccountSection(title: strings.account.changePassword) {
            MacAccountCard {
                VStack(alignment: .leading, spacing: layout.density.textSpacing + 2) {
                    MacAccountField(strings.account.currentPassword) {
                        SecureField(strings.account.currentPassword, text: $currentPassword)
                            .accessibilityLabel(strings.account.currentPassword)
                    }
                    MacAccountField(strings.account.newPassword) {
                        SecureField(strings.account.newPassword, text: $newPassword)
                            .accessibilityLabel(strings.account.newPassword)
                    }
                    if let error = account.passwordError {
                        Text(error)
                            .font(MarinerTypography.footnote)
                            .foregroundStyle(MarinerPalette.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let notice = account.passwordNotice {
                        Text(notice)
                            .font(MarinerTypography.footnote)
                            .foregroundStyle(MarinerPalette.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: MarinerSpacing.sm) {
                        Button(strings.account.changePassword, action: submit)
                            .buttonStyle(MacAccountSecondaryButtonStyle())
                            .disabled(!canSubmit)
                            .accessibilityLabel(strings.account.changePassword)
                        if account.isChangingPassword {
                            ProgressView()
                                .controlSize(.small)
                                .tint(MarinerPalette.accent)
                                .accessibilityLabel(strings.common.loading)
                        }
                    }
                }
            }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        let current = currentPassword
        let next = newPassword
        Task {
            let result = await MacAccountActions.changePassword(
                currentPassword: current,
                newPassword: next,
                account: account,
                store: store,
                client: session.client
            )
            if result == .applied {
                currentPassword = ""
                newPassword = ""
            }
        }
    }
}
