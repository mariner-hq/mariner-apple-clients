import MarinerKit
import SwiftUI

struct AccountView: View {
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var store

    private var user: User { session.user }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Account")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(MarinerPalette.textFoam)
                        .padding(.top, 4)

                    profileCard

                    VStack(spacing: 0) {
                        infoRow(label: "Server", value: session.serverURL.absoluteString)
                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.4))
                        infoRow(label: "Profile", value: user.profile.kind.capitalized)
                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.4))
                        infoRow(label: "Role", value: user.isAdmin ? "Administrator" : "Viewer")
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(MarinerPalette.surfaceContainer)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                    )

                    Button(role: .destructive) {
                        store.signOut()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                            Text("Sign out")
                        }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(MarinerPalette.error)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(MarinerPalette.error.opacity(0.1))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(MarinerPalette.error.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    Text("Mariner for iOS 0.1.0 (scaffold)")
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 8)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .background(MarinerPalette.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var profileCard: some View {
        HStack(spacing: 16) {
            Text(initials)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(MarinerPalette.onPrimary)
                .frame(width: 64, height: 64)
                .background(Circle().fill(MarinerPalette.accent))

            VStack(alignment: .leading, spacing: 4) {
                Text(user.effectiveDisplayName)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(1)
                Text("@\(user.username)")
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(1)
                if user.isAdmin {
                    Text("ADMIN")
                        .font(.caption2.weight(.semibold))
                        .tracking(0.8)
                        .foregroundStyle(MarinerPalette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(MarinerPalette.accent.opacity(0.14))
                        )
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var initials: String {
        let words = user.effectiveDisplayName.split(whereSeparator: \.isWhitespace)
        let letters = words.prefix(2).compactMap { $0.first.map(String.init) }
        let result = letters.joined().uppercased()
        return result.isEmpty ? "?" : result
    }
}
