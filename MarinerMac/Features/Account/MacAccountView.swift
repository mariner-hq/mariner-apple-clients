import MarinerKit
import SwiftUI

/// Native macOS Account destination for the sidebar: real profile identity,
/// Easy Reading, boot-gated server appearance controls, language controls,
/// honest inline errors and local-first sign-out through the shared stores.
struct MacAccountView: View {
    let session: SessionStore.Session
    @MarinerStrings private var strings
    @Environment(SessionStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @Environment(LanguageStore.self) private var language
    @Environment(\.marinerLayout) private var layout
    @State private var themeError: String?
    @State private var isSelectingTheme = false
    @State private var languageError: String?
    @State private var isSelectingLanguage = false
    @AppStorage(MacAppStorageKeys.easyReading) private var easyReading = false

    init(session: SessionStore.Session) {
        self.session = session
    }

    private var user: User {
        store.currentSession?.user ?? session.user
    }

    private var appearanceAvailable: Bool {
        MacAccountActions.showsAppearanceSection(
            isBootSettled: theme.isBootSettled,
            isEngineEnabled: theme.isEngineEnabled
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                Text(strings.account.title)
                    .font(MarinerTypography.screenTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                MacAccountProfileCard(user: user, serverURL: session.serverURL)

                easyReadingSection

                if appearanceAvailable {
                    appearanceSection
                }

                languageSection

                signOutButton
            }
            .padding(.horizontal, max(MarinerSpacing.xxl, layout.density.screenMargin + MarinerSpacing.sm))
            .padding(.vertical, MarinerSpacing.xxl)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(MarinerPalette.background)
        .navigationTitle(strings.account.title)
        .task(id: appearanceAvailable) {
            await MacAccountActions.loadAppearanceCatalog(
                theme: theme,
                store: store,
                client: session.client
            )
        }
    }

    private var easyReadingSection: some View {
        MacAccountCard {
            Toggle(isOn: $easyReading) {
                HStack(alignment: .top, spacing: MarinerSpacing.md) {
                    Image(systemName: "textformat.size")
                        .frame(width: 28)
                        .foregroundStyle(MarinerPalette.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.meta.easyReading)
                            .font(MarinerTypography.bodyMedium)
                            .foregroundStyle(MarinerPalette.textFoam)
                        Text(strings.meta.easyReadingHint)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .toggleStyle(.switch)
            .tint(MarinerPalette.accent)
            .frame(minHeight: max(54, layout.targets.minimumTargetHeight))
            .accessibilityLabel(strings.meta.easyReading)
            .accessibilityHint(strings.meta.easyReadingHint)
        }
    }

    private var appearanceSection: some View {
        let selection = theme.selection(profileThemeID: user.profile.themeId)
        return MacAccountSection(title: strings.account.appearance) {
            if theme.catalogLoading && theme.catalog.isEmpty {
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, MarinerSpacing.xl)
            } else if let catalogError = theme.catalogError {
                MacAccountErrorBlock(message: catalogError) {
                    Task {
                        await MacAccountActions.loadAppearanceCatalog(
                            theme: theme,
                            store: store,
                            client: session.client
                        )
                    }
                }
            } else {
                MacAccountChoiceGroup {
                    MacAccountChoiceRow(
                        title: strings.account.serverDefaultTheme,
                        description: strings.account.serverDefaultThemeDescription,
                        isSelected: selection == .serverDefault,
                        isBusy: isSelectingTheme,
                        action: { selectTheme(nil) }
                    )
                    ForEach(theme.catalog) { summary in
                        MacAccountDivider()
                        MacAccountChoiceRow(
                            title: summary.name,
                            description: summary.description,
                            isSelected: selection == .profileOverride(id: summary.id),
                            isBusy: isSelectingTheme,
                            action: { selectTheme(summary.id) }
                        )
                    }
                }
                if let themeError {
                    Text(themeError)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var languageSection: some View {
        MacAccountSection(title: strings.account.language) {
            MacAccountChoiceGroup {
                MacAccountChoiceRow(
                    title: strings.account.matchDevice,
                    description: strings.account.matchDeviceDescription,
                    isSelected: language.profileLanguage.isEmpty,
                    isBusy: isSelectingLanguage,
                    action: { selectLanguage(nil) }
                )
                ForEach(AppLocale.allCases, id: \.rawValue) { locale in
                    MacAccountDivider()
                    MacAccountChoiceRow(
                        title: locale.nativeName,
                        description: nil,
                        isSelected: language.profileLanguage == locale.rawValue,
                        isBusy: isSelectingLanguage,
                        action: { selectLanguage(locale) }
                    )
                }
            }
            if let languageError {
                Text(languageError)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var signOutButton: some View {
        Button(role: .destructive) {
            MacAccountActions.signOut(store: store, client: session.client)
        } label: {
            HStack(spacing: MarinerSpacing.sm) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .accessibilityHidden(true)
                Text(strings.account.signOut)
            }
            .font(MarinerTypography.bodySemibold)
            .foregroundStyle(MarinerPalette.error)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.error.opacity(0.1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(MarinerPalette.error.opacity(0.35), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.account.signOut)
    }

    private func selectTheme(_ id: String?) {
        guard !isSelectingTheme else { return }
        isSelectingTheme = true
        themeError = nil
        Task {
            let result = await MacAccountActions.selectTheme(
                id: id,
                theme: theme,
                store: store,
                client: session.client
            )
            if case let .failed(message) = result {
                themeError = message
            }
            isSelectingTheme = false
        }
    }

    private func selectLanguage(_ locale: AppLocale?) {
        guard !isSelectingLanguage else { return }
        isSelectingLanguage = true
        languageError = nil
        Task {
            let result = await MacAccountActions.selectLanguage(
                locale,
                language: language,
                store: store,
                client: session.client
            )
            if case let .failed(message) = result {
                languageError = message
            }
            isSelectingLanguage = false
        }
    }
}
