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
    @State private var displayName = ""
    @State private var profileError: String?
    @State private var isSavingProfile = false
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var passwordError: String?
    @State private var passwordNotice: String?
    @State private var isChangingPassword = false
    @State private var stats: UserStats?
    @State private var devices: [UserDevice] = []
    @State private var devicesError: String?
    @AppStorage("mariner.easyReading") private var easyReading = false
    @State private var showPinPrompt = false
    @State private var pin = ""
    @State private var pinError: String?
    @State private var pinNotice: String?
    @State private var isUnlockingPin = false
    @State private var showAvatarPicker = false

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

                    if user.profile.maxContentRating?.trimmedNonEmpty != nil || pinNotice != nil {
                        restrictionCard
                    }

                    if let stats {
                        statsCard(stats)
                    }

                    editProfileCard

                    changePasswordCard

                    NavigationLink {
                        PreferencesView(client: session.client)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "slider.horizontal.3")
                                .foregroundStyle(MarinerPalette.accent)
                            Text(strings.preferences.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MarinerPalette.textFoam)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MarinerPalette.textMuted)
                        }
                        .padding(14)
                        .frame(minHeight: 52)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(MarinerPalette.surfaceContainer)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)

                    easyReadingCard

                    appearanceCard

                    languageCard

                    devicesCard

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
                Button(strings.collections.cancel, role: .cancel) {
                    pin = ""
                    pinError = nil
                }
            } message: {
                Text(pinError ?? (user.profile.maxContentRating.map {
                    String(format: strings.account.restrictionLabel, $0)
                } ?? strings.account.pinLabel))
            }
            .task {
                displayName = user.profile.displayName
                await theme.loadCatalog(client: session.client)
                stats = try? await session.client.userStats()
                await loadDevices()
            }
        }
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    private var easyReadingCard: some View {
        Toggle(isOn: $easyReading) {
            Text(strings.meta.easyReading)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MarinerPalette.textFoam)
        }
        .tint(MarinerPalette.accent)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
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

    private func statsCard(_ stats: UserStats) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.statsTitle)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MarinerPalette.textFoam)
            HStack(spacing: 10) {
                statTile(value: "\(stats.totalCompletedItems)", label: strings.account.statsCompleted)
                statTile(value: "\(stats.totalPlays)", label: strings.account.statsPlays)
                statTile(value: stats.watchedHoursText, label: strings.account.statsWatchTime)
            }
            if !stats.monthly.isEmpty {
                monthlyChart(stats.monthly)
            }
        }
    }

    private func monthlyChart(_ monthly: [MonthlyStat]) -> some View {
        let recent = Array(monthly.suffix(6))
        let maxSeconds = max(recent.map(\.watchedSeconds).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(recent) { entry in
                    VStack(spacing: 4) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(MarinerPalette.accent)
                            .frame(height: max(4, CGFloat(entry.watchedSeconds) / CGFloat(maxSeconds) * 64))
                        Text(monthLabel(entry.month))
                            .font(.caption2)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(monthLabel(entry.month)): \(MediaFormatting.runtimeText(minutes: max(1, entry.watchedSeconds / 60)) ?? "")")
                }
            }
            .frame(height: 90)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
            )
        }
    }

    private func monthLabel(_ raw: String) -> String {
        let parts = raw.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]), (1...12).contains(month) else {
            return raw
        }
        let symbols = DateFormatter().shortMonthSymbols ?? []
        return month <= symbols.count ? symbols[month - 1] : raw
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(MarinerPalette.accent)
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private var devicesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.devicesTitle)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MarinerPalette.textFoam)
            if let devicesError {
                Text(devicesError)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
            }
            if devices.isEmpty, devicesError == nil {
                ProgressView()
                    .tint(MarinerPalette.accent)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 {
                            Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                        }
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(device.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MarinerPalette.textFoam)
                                Text(String(format: strings.account.sessionCountFormat, device.activeSessionCount))
                                    .font(.caption)
                                    .foregroundStyle(MarinerPalette.textMuted)
                                Text(device.lastSeenDate, style: .relative)
                                    .font(.caption)
                                    .foregroundStyle(MarinerPalette.textMuted)
                            }
                            Spacer(minLength: 8)
                            Button(strings.account.revokeDevice) {
                                Task { await revoke(device) }
                            }
                            .buttonStyle(SecondaryButtonStyle())
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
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
            }
        }
    }

    private func loadDevices() async {
        do {
            devices = try await session.client.devices()
            devicesError = nil
        } catch MarinerError.unauthorized {
            store.handleUnauthorized()
        } catch {
            devicesError = error.localizedDescription
        }
    }

    private func revoke(_ device: UserDevice) async {
        do {
            try await session.client.revokeDevice(id: device.id)
            await loadDevices()
        } catch MarinerError.unauthorized {
            store.handleUnauthorized()
        } catch {
            devicesError = error.localizedDescription
        }
    }

    private var restrictionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let maxRating = user.profile.maxContentRating?.trimmedNonEmpty {
                Text(String(format: strings.account.restrictionLabel, maxRating))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
            }
            if let pinNotice {
                Text(pinNotice)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.accent)
            }
            if user.profile.maxContentRating?.trimmedNonEmpty != nil {
                Button {
                    pin = ""
                    pinError = nil
                    showPinPrompt = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.open.fill")
                        Text(strings.account.unlockPin)
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(isUnlockingPin)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
        )
    }

    private func unlockPin() {
        let code = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !isUnlockingPin else { return }
        isUnlockingPin = true
        pinError = nil
        Task {
            do {
                try await session.client.overridePin(code)
                pin = ""
                pinNotice = strings.account.pinUnlocked
            } catch MarinerError.unauthorized {
                store.handleUnauthorized()
            } catch let error as MarinerError {
                if case .server(let status, _, _) = error, status == 401 || status == 422 {
                    pinError = strings.account.pinError
                    showPinPrompt = true
                } else {
                    pinError = error.localizedDescription
                    showPinPrompt = true
                }
            } catch {
                pinError = error.localizedDescription
                showPinPrompt = true
            }
            isUnlockingPin = false
        }
    }

    private var editProfileCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.editProfile)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MarinerPalette.textFoam)
            MarinerField(label: strings.account.displayName) {
                TextField(strings.account.displayName, text: $displayName)
                    .autocorrectionDisabled()
            }
            if let profileError {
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
            .disabled(isSavingProfile || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var changePasswordCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings.account.changePassword)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MarinerPalette.textFoam)
            MarinerField(label: strings.account.currentPassword) {
                SecureField(strings.account.currentPassword, text: $currentPassword)
            }
            MarinerField(label: strings.account.newPassword) {
                SecureField(strings.account.newPassword, text: $newPassword)
            }
            if let passwordError {
                Text(passwordError)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
            }
            if let passwordNotice {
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
            .disabled(isChangingPassword || currentPassword.isEmpty || newPassword.isEmpty)
        }
    }

    private func saveProfile() {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isSavingProfile else { return }
        isSavingProfile = true
        profileError = nil
        Task {
            do {
                let updated = try await session.client.updateProfile(
                    displayName: name,
                    avatarKey: user.profile.avatarKey
                )
                store.updateProfile(updated)
            } catch MarinerError.unauthorized {
                store.handleUnauthorized()
            } catch {
                profileError = error.localizedDescription
            }
            isSavingProfile = false
        }
    }

    private func changePassword() {
        guard !isChangingPassword, !currentPassword.isEmpty, !newPassword.isEmpty else { return }
        isChangingPassword = true
        passwordError = nil
        passwordNotice = nil
        Task {
            do {
                try await session.client.changePassword(
                    currentPassword: currentPassword,
                    newPassword: newPassword
                )
                passwordNotice = strings.account.passwordChanged
                currentPassword = ""
                newPassword = ""
            } catch MarinerError.unauthorized {
                store.handleUnauthorized()
            } catch {
                passwordError = error.localizedDescription
            }
            isChangingPassword = false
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
            Button {
                showAvatarPicker = true
            } label: {
                Group {
                    if let key = user.profile.avatarKey?.trimmedNonEmpty {
                        RemoteImage(path: "/avatars/\(key).webp", client: session.client)
                            .frame(width: 64, height: 64)
                            .clipShape(Circle())
                    } else {
                        Text(initials)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(MarinerPalette.onPrimary)
                            .frame(width: 64, height: 64)
                            .background(Circle().fill(MarinerPalette.accent))
                    }
                }
                .overlay(
                    Circle().stroke(MarinerPalette.outlineVariant.opacity(0.5), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.account.avatarTitle)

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
