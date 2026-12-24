import MarinerKit
import SwiftUI

struct AccountView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var store
    @Environment(ThemeStore.self) private var theme
    @Environment(LanguageStore.self) private var language
    @Environment(\.localItemSheetGate) private var sheetGate: LocalItemSheetGate?
    @Environment(\.marinerLayout) private var layout
    @State private var themeError: String?
    @State private var isSelectingTheme = false
    @State private var languageError: String?
    @State private var isSelectingLanguage = false
    @State private var displayName = ""
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var account = AccountStore()
    @AppStorage("mariner.easyReading") private var easyReading = false
    @State private var showPinPrompt = false
    @State private var pin = ""
    @State private var showAvatarPicker = false
    @State private var showTourReplay = false
    @State private var helpSheetOwner = UUID()
    @State private var signOutConfirmation = AccountSignOutConfirmation()

    private var user: User { session.user }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                    HStack(alignment: .center, spacing: MarinerSpacing.sm) {
                        Text(strings.account.title)
                            .font(MarinerTypography.hero)
                            .accessibilityAddTraits(.isHeader)
                            .foregroundStyle(MarinerPalette.textFoam)
                        Spacer(minLength: 0)
                        PartyIndicatorView(client: session.client, showsSurface: true)
                    }
                    .padding(.top, MarinerSpacing.xs)

                    AccountProfileCard(
                        user: user,
                        serverURL: session.serverURL,
                        client: session.client
                    ) {
                        showAvatarPicker = true
                    }

                    if user.profile.maxContentRating?.trimmedNonEmpty != nil || account.pinNotice != nil {
                        restrictionCard
                    }

                    AccountStatsCard(
                        stats: account.stats,
                        isLoading: account.isLoadingStats,
                        errorMessage: account.statsError,
                        onRetry: {
                            Task {
                                guard store.isCurrent(session.client) else { return }
                                await account.loadStats(client: session.client)
                            }
                        }
                    )

                    VStack(spacing: 0) {
                        NavigationLink(value: AppRoute.search) {
                            DestinationRow(title: strings.more.search, icon: "magnifyingglass")
                        }
                        .buttonStyle(.plain)
                        NavigationLink {
                            PreferencesView(client: session.client, language: language)
                        } label: {
                            DestinationRow(title: strings.preferences.title, icon: "slider.horizontal.3")
                        }
                        .buttonStyle(.plain)
                        helpRow
                        easyReadingCard
                    }
                    .padding(.horizontal, layout.density.cardPadding)
                    .modifier(ArtworkFrame())

                    if theme.isBootSettled && theme.isEngineEnabled {
                        appearanceCard
                    }

                    languageCard

                    editProfileCard

                    changePasswordCard

                    AccountDevicesCard(client: session.client) {
                        store.handleUnauthorized(for: session.client)
                    }

                    signOutButton

                    Text(strings.version(appVersion))
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, MarinerSpacing.sm)
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.bottom, 32)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .marinerDestinations(client: session.client)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showAvatarPicker) {
                AvatarPickerView(
                    client: session.client,
                    currentKey: user.profile.avatarKey,
                    displayName: user.profile.displayName
                ) { _ in }
            }
            .alert(strings.account.unlockPin, isPresented: $showPinPrompt) {
                TextField(strings.account.pinLabel, text: $pin)
                    .keyboardType(.numberPad)
                Button(strings.account.unlock) { unlockPin() }
                Button(strings.collections.cancel, role: .cancel) { pin = "" }
            } message: {
                Text(account.pinError ?? (user.profile.maxContentRating.map {
                    String(format: strings.account.restrictionLabel, $0)
                } ?? strings.account.pinLabel))
            }
            .task {
                guard store.isCurrent(session.client) else { return }
                displayName = user.profile.displayName
                await account.loadStats(client: session.client)
            }
            .task(id: theme.isBootSettled && theme.isEngineEnabled) {
                guard store.isCurrent(session.client),
                      theme.isBootSettled,
                      theme.isEngineEnabled
                else { return }
                await theme.loadCatalog(client: session.client)
            }
            .onChange(of: account.authExpired) { _, expired in
                if expired { store.handleUnauthorized(for: session.client) }
            }
        }
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var signOutButton: some View {
        Button(role: .destructive) {
            signOutConfirmation.request(for: session.client)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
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
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.account.signOut)
        .accessibilityIdentifier("account.requestSignOut")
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
                guard signOutConfirmation.confirm(for: session.client),
                      store.isCurrent(session.client)
                else { return }
                store.signOut(for: session.client)
            }
            Button(strings.collections.cancel, role: .cancel) {
                signOutConfirmation.cancel()
            }
        } message: {
            Text(strings.account.signOutConfirmDeviceMessage)
        }
    }

    private var helpRow: some View {
        Button {
            showTourReplay = true
        } label: {
            DestinationRow(title: strings.account.help, icon: "compass")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.account.help)
        .sheet(isPresented: $showTourReplay) {
            WelcomeTourView(onFinish: { showTourReplay = false })
        }
        .onAppear {
            sheetGate?.setPresented(showTourReplay, owner: helpSheetOwner)
        }
        .onChange(of: showTourReplay) { _, presented in
            sheetGate?.setPresented(presented, owner: helpSheetOwner)
        }
        .onDisappear {
            sheetGate?.setPresented(false, owner: helpSheetOwner)
        }
    }

    private var easyReadingCard: some View {
        Toggle(isOn: $easyReading) {
            HStack(alignment: .top, spacing: MarinerSpacing.md) {
                Image(systemName: "textformat.size")
                    .frame(width: 32)
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.meta.easyReading)
                        .font(MarinerTypography.bodyMedium)
                        .foregroundStyle(MarinerPalette.textFoam)
                    Text(strings.meta.easyReadingHint)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(MarinerPalette.accent)
        .frame(minHeight: max(54, layout.targets.minimumTargetHeight))
    }

    private var appearanceCard: some View {
        let selection = theme.selection(profileThemeID: session.user.profile.themeId)
        return VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.appearance)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)

            if theme.catalogLoading && theme.catalog.isEmpty {
                ProgressView()
                    .tint(MarinerPalette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, MarinerSpacing.xl)
            } else if let catalogError = theme.catalogError {
                errorBlock(catalogError) {
                    Task {
                        guard store.isCurrent(session.client) else { return }
                        await theme.loadCatalog(client: session.client)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    SettingsChoiceRow(
                        title: strings.account.serverDefaultTheme,
                        description: strings.account.serverDefaultThemeDescription,
                        isSelected: selection == .serverDefault,
                        isBusy: isSelectingTheme,
                        action: { selectTheme(nil) }
                    )
                    ForEach(theme.catalog) { summary in
                        Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                        SettingsChoiceRow(
                            title: summary.name,
                            description: summary.description,
                            isSelected: selection == .profileOverride(id: summary.id),
                            isBusy: isSelectingTheme,
                            action: { selectTheme(summary.id) }
                        )
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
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
                .font(MarinerTypography.sectionTitle)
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
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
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

    private var restrictionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let maxRating = user.profile.maxContentRating?.trimmedNonEmpty {
                Text(String(format: strings.account.restrictionLabel, maxRating))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
            }
            if let pinNotice = account.pinNotice {
                Text(pinNotice)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.accent)
            }
            if user.profile.maxContentRating?.trimmedNonEmpty != nil {
                Button {
                    pin = ""
                    showPinPrompt = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.open.fill")
                        Text(strings.account.unlockPin)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(account.isUnlockingPin)
            }
        }
        .padding(MarinerSpacing.compact)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
    }

    private func unlockPin() {
        let code = pin
        Task {
            let unlocked = await account.unlockRestrictedContent(pin: code, client: session.client)
            if unlocked {
                pin = ""
                if store.isCurrent(session.client) {
                    store.itemEnrichment?.invalidateCache(for: session.client)
                }
            } else if account.pinError != nil {
                showPinPrompt = true
            }
        }
    }

    private var editProfileCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.editProfile)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
            MarinerField(label: strings.account.displayName) {
                TextField(strings.account.displayName, text: $displayName)
                    .autocorrectionDisabled()
            }
            if let profileError = account.profileError {
                Text(profileError)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
            }
            Button {
                saveProfile()
            } label: {
                Text(strings.account.save)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(account.isSavingProfile || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var changePasswordCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.changePassword)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
            MarinerField(label: strings.account.currentPassword) {
                SecureField(strings.account.currentPassword, text: $currentPassword)
                    .textContentType(.password)
            }
            MarinerField(label: strings.account.newPassword) {
                SecureField(strings.account.newPassword, text: $newPassword)
                    .textContentType(.newPassword)
            }
            if let passwordError = account.passwordError {
                Text(passwordError)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
            }
            if let passwordNotice = account.passwordNotice {
                Text(passwordNotice)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.accent)
            }
            Button {
                changePassword()
            } label: {
                Text(strings.account.changePassword)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(account.isChangingPassword || currentPassword.isEmpty || newPassword.isEmpty)
        }
    }

    private func saveProfile() {
        let name = displayName
        Task {
            if let updated = await account.saveProfile(
                displayName: name,
                avatarKey: user.profile.avatarKey,
                client: session.client
            ) {
                store.updateProfile(updated, for: session.client)
            }
        }
    }

    private func changePassword() {
        let current = currentPassword
        let next = newPassword
        Task {
            if await account.changePassword(
                currentPassword: current,
                newPassword: next,
                client: session.client
            ) {
                currentPassword = ""
                newPassword = ""
            }
        }
    }

    private func selectTheme(_ id: String?) {
        guard theme.isBootSettled, theme.isEngineEnabled, !isSelectingTheme else { return }
        isSelectingTheme = true
        themeError = nil
        Task {
            guard store.isCurrent(session.client) else { return }
            do {
                let profile = try await theme.selectTheme(id: id, client: session.client)
                store.updateProfile(profile, for: session.client)
            } catch is CancellationError {
                // Superseded by another selection or a session change.
            } catch ThemeSelectionError.engineDisabled {
                // Server-managed appearance ignores profile themes while disabled.
            } catch MarinerError.unauthorized {
                store.handleUnauthorized(for: session.client)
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
            guard store.isCurrent(session.client) else { return }
            do {
                try await language.setLanguage(locale, client: session.client)
            } catch is CancellationError {
                // Superseded by another selection or a session change.
            } catch MarinerError.unauthorized {
                store.handleUnauthorized(for: session.client)
            } catch {
                languageError = error.localizedDescription
            }
            isSelectingLanguage = false
        }
    }

}

/// Explicit sign-out always starts from a confirmation state bound to the
/// client that requested it, independent of whether local downloads have been
/// loaded or restored yet.
struct AccountSignOutConfirmation: Equatable, Sendable {
    private(set) var isPresented = false
    private var pendingClientID: UUID?

    mutating func request(for client: MarinerClient) {
        pendingClientID = client.cacheNamespace
        isPresented = true
    }

    mutating func cancel() {
        isPresented = false
        pendingClientID = nil
    }

    /// Returns true once for an explicit confirmation from the requesting
    /// client; dismissal, cancellation or a replacement client cannot sign out.
    mutating func confirm(for client: MarinerClient) -> Bool {
        guard isPresented, pendingClientID == client.cacheNamespace else {
            cancel()
            return false
        }
        cancel()
        return true
    }
}
