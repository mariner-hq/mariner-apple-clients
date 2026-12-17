import MarinerKit
import SwiftUI

struct AccountView: View {
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @State private var themeError: String?
    @State private var isSelectingTheme = false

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

                    appearanceCard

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
                        theme.reset()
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
            .marinerScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .task {
                await theme.loadCatalog(client: session.client)
            }
        }
    }

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Appearance")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MarinerPalette.textFoam)

            if theme.catalogLoading && theme.catalog.isEmpty {
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else if let catalogError = theme.catalogError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(catalogError)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                    Button("Try again") {
                        Task { await theme.loadCatalog(client: session.client) }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            } else {
                VStack(spacing: 0) {
                    themeRow(
                        id: nil,
                        name: "Server default",
                        description: "Follow your profile persona and the server default.",
                        selected: session.user.profile.themeId == nil
                    )
                    ForEach(theme.catalog) { summary in
                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                        themeRow(
                            id: summary.id,
                            name: summary.name,
                            description: summary.description,
                            selected: theme.current.id == summary.id
                        )
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                )

                if let themeError {
                    Text(themeError)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                }
            }
        }
    }

    private func themeRow(
        id: String?,
        name: String,
        description: String?,
        selected: Bool
    ) -> some View {
        Button {
            selectTheme(id)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.textFoam)
                    if let description = description?.trimmedNonEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MarinerPalette.accent)
                } else if isSelectingTheme {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isSelectingTheme)
        .accessibilityLabel(selected ? "\(name), selected" : name)
    }

    private func selectTheme(_ id: String?) {
        guard !isSelectingTheme else { return }
        isSelectingTheme = true
        themeError = nil
        Task {
            do {
                let profile = try await theme.selectTheme(id: id, client: session.client)
                store.updateProfile(profile)
            } catch MarinerError.unauthorized {
                store.handleUnauthorized()
            } catch {
                themeError = error.localizedDescription
            }
            isSelectingTheme = false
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
