import MarinerKit
import SwiftUI

struct LoginView: View {
    private enum Field: Hashable {
        case server, username, password
    }

    @Environment(SessionStore.self) private var session
    @AppStorage("mariner.lastServerAddress") private var serverAddress = "http://localhost:7797"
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

            ScrollView {
                VStack(spacing: 28) {
                    header
                    form
                }
                .padding(.horizontal, 24)
                .padding(.top, 64)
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
                .font(.system(size: 38, weight: .bold))
                .foregroundStyle(MarinerPalette.textFoam)
            Text("Your media. Your server. Your rules.")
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
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(MarinerPalette.error.opacity(0.12))
                )
                .transition(.opacity)
            }

            MarinerField(label: "Server") {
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

            MarinerField(label: "Username") {
                TextField("Your username", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
                    .onChange(of: username) { _, _ in errorMessage = nil }
            }

            MarinerField(label: "Password") {
                SecureField("Your password", text: $password)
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
                    Text(isSubmitting ? "Connecting…" : "Connect")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canSubmit)
            .padding(.top, 4)
            .accessibilityHint("Signs in to your Mariner server")

            Text("Mariner is self-hosted. Sign in with the account on your server; your password never leaves this device except to authenticate.")
                .font(.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
    }

    private func submit() {
        guard canSubmit else { return }
        focusedField = nil
        errorMessage = nil
        isSubmitting = true
        Task {
            do {
                _ = try await session.signIn(
                    serverAddress: serverAddress,
                    username: username,
                    password: password
                )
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
