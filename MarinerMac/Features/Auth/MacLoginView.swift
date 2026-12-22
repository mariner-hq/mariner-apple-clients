import MarinerKit
import SwiftUI

/// Native macOS sign-in surface. Reuses the shared `SessionStore` for Keychain
/// persistence and the last successful server address; the password stays in
/// transient view state only.
struct MacLoginView: View {
    private enum Field: Hashable {
        case server, username, password
    }

    @MarinerStrings private var strings
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var form: MacLoginForm
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    init(form: MacLoginForm = MacLoginForm()) {
        _form = State(initialValue: form)
    }

    private var displayedError: String? {
        errorMessage ?? session.notice
    }

    private var canSubmit: Bool {
        !isSubmitting && form.canSubmit
    }

    private var markSize: CGFloat {
        typeSize.isAccessibilitySize ? 78 : 112
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 980 && !typeSize.isAccessibilitySize
            ZStack {
                MacLoginBackdrop()
                ScrollView {
                    Group {
                        if wide {
                            wideContent
                        } else {
                            stackedContent
                        }
                    }
                    .padding(.horizontal, MarinerSpacing.xxl)
                    .padding(.vertical, MarinerSpacing.xxl)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollIndicators(.hidden)
            }
        }
        .background(MarinerPalette.background)
    }

    private var wideContent: some View {
        HStack(alignment: .center, spacing: 72) {
            brandColumn(includePrivacyNote: true)
                .frame(maxWidth: 420)
            formCard
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: 1040)
    }

    private var stackedContent: some View {
        VStack(spacing: MarinerSpacing.xl) {
            brandColumn(includePrivacyNote: false)
            formCard
            privacyNote
        }
        .frame(maxWidth: 440)
    }

    private func brandColumn(includePrivacyNote: Bool) -> some View {
        VStack(spacing: MarinerSpacing.md) {
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(width: markSize, height: markSize)
                .shadow(color: MarinerPalette.accent.opacity(0.36), radius: 26)
                .accessibilityHidden(true)
            Text("Mariner")
                .font(MarinerTypography.hero)
                .fontWidth(.expanded)
                .foregroundStyle(MarinerPalette.textFoam)
                .accessibilityAddTraits(.isHeader)
            Text(strings.login.tagline)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, MarinerSpacing.lg)
            if includePrivacyNote {
                privacyNote
                    .padding(.top, MarinerSpacing.sm)
            }
        }
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            if let displayedError {
                errorBanner(displayedError)
            }

            loginField(
                label: strings.login.server,
                symbol: "server.rack",
                field: .server
            ) {
                TextField(strings.login.serverPlaceholder, text: $form.serverAddress)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(strings.login.server)
                    .accessibilityIdentifier("login.server")
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .server)
                    .onSubmit { focusedField = .username }
                    .onChange(of: form.serverAddress) { _, _ in errorMessage = nil }
            }

            if form.showsCleartextWarning, let address = form.effectiveHTTPAddress {
                cleartextWarning(address: address)
            }

            loginField(
                label: strings.login.username,
                symbol: "person",
                field: .username
            ) {
                TextField(strings.login.usernamePlaceholder, text: $form.username)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(strings.login.username)
                    .accessibilityIdentifier("login.username")
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
                    .onChange(of: form.username) { _, _ in errorMessage = nil }
            }

            loginField(
                label: strings.login.password,
                symbol: "lock",
                field: .password
            ) {
                SecureField(strings.login.passwordPlaceholder, text: $form.password)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(strings.login.password)
                    .accessibilityIdentifier("login.password")
                    .focused($focusedField, equals: .password)
                    .onSubmit(submit)
                    .onChange(of: form.password) { _, _ in errorMessage = nil }
            }

            Button(action: submit) {
                HStack(spacing: MarinerSpacing.sm) {
                    if isSubmitting {
                        ProgressView()
                            .tint(MarinerPalette.onPrimary)
                            .controlSize(.small)
                    }
                    Text(isSubmitting ? strings.login.connecting : strings.login.connect)
                    if !isSubmitting {
                        Image(systemName: "arrow.forward")
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(MacLoginPrimaryButtonStyle())
            .disabled(!canSubmit)
            .padding(.top, MarinerSpacing.xs)
            .accessibilityHint(strings.login.signInHint)
            .accessibilityIdentifier("login.connect")
        }
        .padding(MarinerSpacing.xxl)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: MarinerPalette.maritimeOuter.opacity(0.35), radius: 24, y: 12)
        .animation(
            layout.motion.animation(.easeOut(duration: 0.15), reduceMotion: reduceMotion),
            value: displayedError
        )
    }

    private func loginField<Content: View>(
        label: String,
        symbol: String,
        field: Field,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isFocused = focusedField == field
        return VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            Text(label)
                .font(MarinerTypography.captionSemibold)
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(MarinerPalette.textMuted)
            HStack(spacing: MarinerSpacing.md) {
                Image(systemName: symbol)
                    .frame(width: 20)
                    .foregroundStyle(isFocused ? MarinerPalette.accent : MarinerPalette.textMuted)
                    .accessibilityHidden(true)
                content()
                    .font(MarinerTypography.body)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .tint(MarinerPalette.accent)
            }
            .padding(.horizontal, layout.density.cardPadding)
            .frame(minHeight: max(46, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainerLowest)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        isFocused
                            ? MarinerPalette.accent.opacity(layout.focus.ringOpacity)
                            : MarinerPalette.outlineVariant.opacity(0.7),
                        lineWidth: isFocused ? layout.focus.ringWidth : layout.focus.borderWidth
                    )
            )
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: MarinerSpacing.ten) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(MarinerPalette.warning)
                .accessibilityHidden(true)
            Text(message)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MarinerSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.error.opacity(0.12))
        )
        .accessibilityElement(children: .combine)
    }

    private func cleartextWarning(address: String) -> some View {
        MacLoginHTTPWarning(address: address, strings: strings)
    }

    private var privacyNote: some View {
        Text(strings.login.selfHostedNote)
            .font(MarinerTypography.caption)
            .foregroundStyle(MarinerPalette.textMuted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func submit() {
        guard canSubmit else { return }
        focusedField = nil
        errorMessage = nil
        isSubmitting = true
        let submittedAddress = form.serverAddress
        let submittedUsername = form.username
        let submittedPassword = form.password
        Task {
            defer { isSubmitting = false }
            guard session.currentSession == nil else { return }
            do {
                _ = try await session.signIn(
                    serverAddress: submittedAddress,
                    username: submittedUsername,
                    password: submittedPassword
                )
                form.password = ""
                ServerAddress.remember(submittedAddress)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct MacLoginHTTPWarning: View {
    let address: String
    let strings: AppStrings

    var body: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.sm) {
            Image(systemName: "lock.slash")
                .foregroundStyle(MarinerPalette.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.login.cleartextWarning)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Text(address)
                    .font(MarinerTypography.caption.monospaced())
                    .foregroundStyle(MarinerPalette.warning)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(MarinerSpacing.ten)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.warning.opacity(0.1))
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("login.httpWarning")
    }
}

/// Sea-glass primary action for sign-in with a reduced-motion-aware press cue.
private struct MacLoginPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    private var background: Color {
        isEnabled ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MarinerTypography.bodySemibold)
            .foregroundStyle(isEnabled ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
            .frame(maxWidth: .infinity, minHeight: max(50, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(background)
            )
            .scaleEffect(
                configuration.isPressed && isEnabled && !reduceMotion && layout.motion.allowsMotion
                    ? 0.985
                    : 1
            )
            .animation(
                layout.motion.animation(.easeOut(duration: 0.12), reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
            .contentShape(Rectangle())
    }
}
