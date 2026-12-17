import MarinerKit
import SwiftUI

struct AccountView: View {
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @Environment(LanguageStore.self) private var language
    @State private var themeError: String?
    @State private var isSelectingTheme = false
    @State private var languageError: String?
    @State private var isSelectingLanguage = false

    private var user: User { session.user }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(strings.account.title)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(MarinerPalette.textFoam)
                        .padding(.top, 4)

                    profileCard

                    appearanceCard

                    languageCard

                    VStack(spacing: 0) {
                        infoRow(label: strings.account.server, value: session.serverURL.absoluteString)
                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.4))
                        infoRow(
                            label: strings.account.profile,
                            value: strings.profileKind(user.profile.kind)
                        )
                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.4))
                        infoRow(
                            label: strings.account.role,
                            value: user.isAdmin ? strings.account.administrator : strings.account.viewer
                        )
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
                        language.resetToDevice()
                        store.signOut()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                            Text(strings.account.signOut)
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

                    Text(strings.version(appVersion))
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

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.appearance)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MarinerPalette.textFoam)

            if theme.catalogLoading && theme.catalog.isEmpty {
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else if let catalogError = theme.catalogError {
                errorBlock(catalogError) {
                    Task { await theme.loadCatalog(client: session.client) }
                }
            } else {
                VStack(spacing: 0) {
                    SettingsChoiceRow(
                        title: strings.account.serverDefaultTheme,
                        description: strings.account.serverDefaultThemeDescription,
                        isSelected: session.user.profile.themeId == nil,
                        isBusy: isSelectingTheme,
                        action: { selectTheme(nil) }
                    )
                    ForEach(theme.catalog) { summary in
                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                        SettingsChoiceRow(
                            title: summary.name,
                            description: summary.description,
                            isSelected: theme.current.id == summary.id,
                            isBusy: isSelectingTheme,
                            action: { selectTheme(summary.id) }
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

    private var languageCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.language)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MarinerPalette.textFoam)

            VStack(spacing: 0) {
                SettingsChoiceRow(
                    title: strings.account.matchDevice,
                    description: strings.account.matchDeviceDescription,
                    isSelected: language.profileLanguage.isEmpty,
                    isBusy: isSelectingLanguage,
                    action: { selectLanguage(nil) }
                )
                ForEach(AppLocale.allCases, id: \.rawValue) { locale in
                    Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                    SettingsChoiceRow(
                        title: locale.nativeName,
                        description: nil,
                        isSelected: language.profileLanguage == locale.rawValue,
                        isBusy: isSelectingLanguage,
                        action: { selectLanguage(locale) }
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

            if let languageError {
                Text(languageError)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
            }
        }
    }

    private func errorBlock(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(MarinerPalette.error)
            Button(strings.common.tryAgain, action: retry)
                .buttonStyle(SecondaryButtonStyle())
        }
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

    private func selectLanguage(_ locale: AppLocale?) {
        guard !isSelectingLanguage else { return }
        isSelectingLanguage = true
        languageError = nil
        Task {
            do {
                try await language.setLanguage(locale, client: session.client)
            } catch MarinerError.unauthorized {
                store.handleUnauthorized()
            } catch {
                languageError = error.localizedDescription
            }
            isSelectingLanguage = false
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
                    Text(strings.account.adminBadge)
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
        MediaFormatting.initials(for: user.effectiveDisplayName)
    }
}
