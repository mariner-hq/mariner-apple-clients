import MarinerKit
import SwiftUI

/// Native macOS Account destination for the sidebar: real profile identity
/// and edits, watch stats, registry preferences, Easy Reading, boot-gated
/// server appearance controls, language controls, password change, devices,
/// inline errors and local-first sign-out through the shared stores.
struct MacAccountView: View {
    private enum Sheet: Identifiable {
        case avatar
        case preferences

        var id: String {
            switch self {
            case .avatar: "avatar"
            case .preferences: "preferences"
            }
        }
    }

    let session: SessionStore.Session
    @MarinerStrings private var strings
    @Environment(SessionStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @Environment(LanguageStore.self) private var language
    @Environment(MacSettingsModel.self) private var settingsModel
    @Environment(\.marinerLayout) private var layout
    @State private var themeError: String?
    @State private var isSelectingTheme = false
    @State private var languageError: String?
    @State private var isSelectingLanguage = false
    @State private var displayName = ""
    @State private var account = AccountStore()
    @Environment(DevicesStore.self) private var devices
    @State private var activeSheet: Sheet?
    @State private var showPinPrompt = false
    @State private var pin = ""
    @State private var signOutConfirmation = MacAccountSignOutConfirmation()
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

    private var showsRestriction: Bool {
        user.profile.maxContentRating?.trimmedNonEmpty != nil || account.pinNotice != nil
    }

    private var pinAlertMessage: String {
        if let error = account.pinError {
            return error
        }
        if let maxRating = user.profile.maxContentRating?.trimmedNonEmpty {
            return String(format: strings.account.restrictionLabel, maxRating)
        }
        return strings.account.pinLabel
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                Text(strings.account.title)
                    .font(MarinerTypography.screenTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                MacAccountProfileCard(
                    user: user,
                    serverURL: session.serverURL,
                    client: session.client
                ) {
                    activeSheet = .avatar
                }

                if showsRestriction {
                    restrictionCard
                }

                MacAccountStatsCard(
                    stats: account.stats,
                    isLoading: account.isLoadingStats,
                    errorMessage: account.statsError,
                    onRetry: reloadStats
                )

                preferencesRow

                easyReadingSection

                if appearanceAvailable {
                    appearanceSection
                }

                languageSection

                MacAccountProfileEditor(
                    displayName: $displayName,
                    user: user,
                    session: session,
                    account: account
                )

                MacAccountPasswordEditor(
                    session: session,
                    account: account
                )

                MacAccountDevicesCard(
                    session: session,
                    devices: devices
                )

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
        .task(id: session.client.cacheNamespace) {
            _ = await MacAccountActions.loadStats(
                account: account,
                store: store,
                client: session.client
            )
        }
        .onAppear {
            if displayName.isEmpty {
                displayName = user.profile.displayName
            }
        }
        .onChange(of: user.profile.displayName) { previous, next in
            if displayName.isEmpty || displayName == previous {
                displayName = next
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .avatar:
                MacAccountAvatarPicker(
                    client: session.client,
                    currentKey: user.profile.avatarKey,
                    displayName: user.profile.displayName
                )
                .environment(store)
            case .preferences:
                MacPreferencesView(onClose: { activeSheet = nil })
                    .environment(store)
                    .environment(settingsModel)
                    .frame(minWidth: 620, idealWidth: 680, minHeight: 560, idealHeight: 640)
            }
        }
        .alert(strings.account.unlockPin, isPresented: $showPinPrompt) {
            SecureField(strings.account.pinLabel, text: $pin)
            Button(strings.account.unlock) { unlockPin() }
            Button(strings.collections.cancel, role: .cancel) { pin = "" }
        } message: {
            Text(pinAlertMessage)
        }
        .onChange(of: showPinPrompt) { _, showing in
            if !showing {
                pin = ""
            }
        }
        .confirmationDialog(
            strings.account.signOutConfirmTitle,
            isPresented: Binding(
                get: { signOutConfirmation.isPresented },
                set: { presented in
                    if !presented {
                        signOutConfirmation.cancel()
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            Button(strings.account.signOutConfirmAction, role: .destructive) {
                guard signOutConfirmation.confirm(for: session.client) else { return }
                MacAccountActions.signOut(store: store, client: session.client)
            }
            Button(strings.collections.cancel, role: .cancel) {
                signOutConfirmation.cancel()
            }
        } message: {
            Text(strings.account.signOutConfirmMessage)
        }
    }

    private var restrictionCard: some View {
        MacAccountCard {
            VStack(alignment: .leading, spacing: MarinerSpacing.ten) {
                if let maxRating = user.profile.maxContentRating?.trimmedNonEmpty {
                    Text(String(format: strings.account.restrictionLabel, maxRating))
                        .font(MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let pinNotice = account.pinNotice {
                    Text(pinNotice)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if user.profile.maxContentRating?.trimmedNonEmpty != nil {
                    Button {
                        pin = ""
                        showPinPrompt = true
                    } label: {
                        Label(strings.account.unlockPin, systemImage: "lock.open.fill")
                    }
                    .buttonStyle(MacAccountSecondaryButtonStyle())
                    .disabled(account.isUnlockingPin)
                    .accessibilityLabel(strings.account.unlockPin)
                }
            }
        }
    }

    private var preferencesRow: some View {
        MacAccountCard {
            Button {
                activeSheet = .preferences
            } label: {
                HStack(alignment: .center, spacing: MarinerSpacing.md) {
                    Image(systemName: "slider.horizontal.3")
                        .frame(width: 28)
                        .foregroundStyle(MarinerPalette.accent)
                        .accessibilityHidden(true)
                    Text(strings.preferences.title)
                        .font(MarinerTypography.bodyMedium)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: MarinerSpacing.sm)
                    Image(systemName: "chevron.forward")
                        .foregroundStyle(MarinerPalette.textMuted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.preferences.title)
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
                    Spacer(minLength: MarinerSpacing.md)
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
            signOutConfirmation.request(for: session.client)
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

    private func reloadStats() {
        Task {
            _ = await MacAccountActions.loadStats(
                account: account,
                store: store,
                client: session.client
            )
        }
    }

    private func unlockPin() {
        let code = pin
        pin = ""
        Task {
            let result = await MacAccountActions.unlockPin(
                code,
                account: account,
                store: store,
                client: session.client
            )
            if case .failed = result, account.pinError != nil {
                showPinPrompt = true
            }
        }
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
