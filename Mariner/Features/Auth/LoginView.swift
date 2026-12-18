import MarinerKit
import SwiftUI

struct LoginView: View {
    @MarinerStrings private var strings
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

    var body: some View {
        ZStack {
            MarinerPalette.maritimeGradient
                .ignoresSafeArea()
            RadialGradient(colors: [MarinerPalette.accent.opacity(0.19), .clear],
                           center: UnitPoint(x: 0.5, y: 0.15), startRadius: 4, endRadius: 310)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            ScrollView {
                VStack(spacing: 28) {
                    header
                    form
                        .padding(MarinerSpacing.xl)
                        .background(MarinerPalette.surfaceContainer.opacity(0.72),
                                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .strokeBorder(MarinerPalette.textFoam.opacity(0.09))
                        }
                }
                .padding(.horizontal, MarinerSpacing.lg)
                .padding(.top, 40)
                .padding(.bottom, 40)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(width: 88, height: 88)
                .accessibilityHidden(true)
            Text("Mariner")
                .font(MarinerTypography.hero)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(strings.login.tagline)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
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

            MarinerField(label: strings.login.server) {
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

            MarinerField(label: strings.login.username) {
                TextField(strings.login.usernamePlaceholder, text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
                    .onChange(of: username) { _, _ in errorMessage = nil }
            }

            MarinerField(label: strings.login.password) {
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
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canSubmit)
            .padding(.top, MarinerSpacing.xs)
            .accessibilityHint(strings.login.signInHint)

            Text(strings.login.selfHostedNote)
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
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
