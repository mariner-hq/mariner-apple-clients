import MarinerKit
import SwiftUI

struct LoginView: View {
    var body: some View {
        MarinerViewportContainer {
            ScrollView {
                LoginContent()
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .background {
                LinearGradient(colors: [MarinerPalette.maritimeOuter, MarinerPalette.background, MarinerPalette.background],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
        }
    }
}

struct LoginContent: View {
    @MarinerStrings private var strings
    @Environment(\.marinerViewport) private var viewport
    @Environment(\.marinerLayout) private var themeLayout
    private enum Field: Hashable {
        case server, username, password
    }

    @Environment(SessionStore.self) private var session
    @State private var serverAddress = ServerAddress.restoreLastAddress() ?? "http://localhost:7797"
    @State private var username = ""
    @State private var password = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    private var displayedError: String? {
        errorMessage ?? session.notice
    }

    private var canSubmit: Bool {
        !isSubmitting
            && !serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    private var responsiveLayout: MarinerResponsiveLayout {
        MarinerResponsiveLayout(
            viewport: viewport,
            density: themeLayout.density,
            targets: themeLayout.targets
        )
    }

    var body: some View {
        let layout = responsiveLayout
        let composition = layout.isHorizontal
            ? AnyLayout(HStackLayout(alignment: .center, spacing: layout.columnSpacing))
            : AnyLayout(VStackLayout(alignment: .center, spacing: layout.sectionSpacing))
        composition {
            header(layout: layout)
                .frame(width: viewport.isMeasured && layout.isHorizontal ? layout.brandColumnWidth : nil)
            form(layout: layout)
                .frame(width: viewport.isMeasured ? layout.contentColumnWidth : nil)
                .frame(maxWidth: MarinerResponsiveLayout.contentMaxWidth)
        }
        .padding(.horizontal, layout.horizontalMargin)
        .padding(.top, layout.isHorizontal ? MarinerSpacing.sm : 0)
        .padding(.bottom, layout.isHorizontal ? MarinerSpacing.lg : 40)
        .frame(maxWidth: .infinity)
    }

    private func header(layout: MarinerResponsiveLayout) -> some View {
        let horizontal = viewport.isMeasured && layout.isHorizontal
        let markSize = layout.brandMarkSize(preferred: 126)
        return VStack(spacing: MarinerSpacing.sm) {
            PortLightHorizon(markSize: markSize)
                .padding(.top, horizontal ? -MarinerSpacing.sm : -42)
                .padding(.bottom, horizontal ? -MarinerSpacing.sm : -(markSize * 0.34))
            Text("Mariner")
                .font(MarinerTypography.hero)
                .fontWidth(.expanded)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(strings.login.tagline)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal, MarinerSpacing.lg)
        }
    }

    private func form(layout: MarinerResponsiveLayout) -> some View {
        VStack(alignment: .leading, spacing: layout.isHorizontal ? MarinerSpacing.md : 16) {
            if let displayedError {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MarinerPalette.warning)
                        .accessibilityHidden(true)
                    Text(displayedError)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(MarinerSpacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.error.opacity(0.12))
                )
                .transition(.opacity)
            }

            MarinerField(label: strings.login.server, symbol: "server.rack") {
                TextField("http://localhost:7797", text: $serverAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .server)
                    .onSubmit { focusedField = .username }
                    .onChange(of: serverAddress) { _, _ in errorMessage = nil }
            }

            if ServerAddress.isCleartextRemote(serverAddress) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lock.slash")
                        .foregroundStyle(MarinerPalette.warning)
                        .accessibilityHidden(true)
                    Text(strings.login.cleartextWarning)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(MarinerSpacing.ten)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                        .fill(MarinerPalette.warning.opacity(0.1))
                )
            }

            MarinerField(label: strings.login.username, symbol: "person") {
                TextField(strings.login.usernamePlaceholder, text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
                    .onChange(of: username) { _, _ in errorMessage = nil }
            }

            MarinerField(label: strings.login.password, symbol: "lock") {
                SecureField(strings.login.passwordPlaceholder, text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focusedField, equals: .password)
                    .onSubmit(submit)
                    .onChange(of: password) { _, _ in errorMessage = nil }
            }

            Button(action: submit) {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView()
                            .tint(MarinerPalette.onPrimary)
                            .controlSize(.small)
                    }
                    Text(isSubmitting ? strings.login.connecting : strings.login.connect)
                    if !isSubmitting {
                        Image(systemName: "arrow.forward").accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canSubmit)
            .padding(.top, MarinerSpacing.xs)
            .accessibilityHint(strings.login.signInHint)

            Text(strings.login.selfHostedNote)
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, MarinerSpacing.xs)
        }
    }

    private func submit() {
        guard canSubmit else { return }
        focusedField = nil
        errorMessage = nil
        isSubmitting = true
        let submittedAddress = serverAddress
        Task {
            guard session.currentSession == nil else { return }
            do {
                _ = try await session.signIn(
                    serverAddress: submittedAddress,
                    username: username,
                    password: password
                )
                ServerAddress.remember(submittedAddress)
            } catch {
                errorMessage = error.localizedDescription
            }
            isSubmitting = false
        }
    }
}

#Preview {
    LoginView()
        .environment(SessionStore(persistence: InMemorySessionPersistence()))
}
