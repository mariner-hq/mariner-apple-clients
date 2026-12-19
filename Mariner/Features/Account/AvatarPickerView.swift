import MarinerKit
import SwiftUI

/// Built-in avatar grid mirroring the web manifest plus an initials choice.
struct AvatarPickerView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    let currentKey: String?
    let displayName: String
    let onSelect: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var account = AccountStore()

    private var selectedKey: String? {
        AvatarCatalog.normalizedKey(currentKey)
    }

    private var keys: [String] { AvatarCatalog.keys }
    private let columns = [GridItem(.adaptive(minimum: 64), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(strings.account.avatarHint)
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let errorMessage = account.profileError {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(MarinerPalette.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LazyVGrid(columns: columns, spacing: 10) {
                        Button {
                            select(nil)
                        } label: {
                            Text(initials)
                                .font(MarinerTypography.sectionTitle)
                                .foregroundStyle(MarinerPalette.onPrimary)
                                .frame(width: 64, height: 64)
                                .background(Circle().fill(MarinerPalette.accent))
                                .overlay(
                                    Circle().stroke(
                                        selectedKey == nil ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.5),
                                        lineWidth: selectedKey == nil ? 3 : 1
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(account.isSavingProfile)
                        .accessibilityLabel(strings.account.avatarUseInitials)
                        .accessibilityAddTraits(selectedKey == nil ? .isSelected : [])

                        ForEach(keys, id: \.self) { key in
                            Button {
                                select(key)
                            } label: {
                                RemoteImage(path: "/avatars/\(key).webp", client: client)
                                    .frame(width: 64, height: 64)
                                    .clipShape(Circle())
                                    .overlay(
                                        Circle().stroke(
                                            selectedKey == key ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.5),
                                            lineWidth: selectedKey == key ? 3 : 1
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(account.isSavingProfile)
                            .accessibilityLabel(strings.avatarLabel(for: key))
                            .accessibilityAddTraits(selectedKey == key ? .isSelected : [])
                        }
                    }
                }
                .padding(MarinerSpacing.xl)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .navigationTitle(strings.account.avatarTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(strings.common.close) { dismiss() }
                }
            }
        }
        .onChange(of: account.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    private var initials: String {
        let parts = displayName.split(whereSeparator: \.isWhitespace).prefix(2)
        let letters = parts.compactMap { $0.first.map { String($0).uppercased() } }.joined()
        return letters.isEmpty ? "?" : letters
    }

    private func select(_ key: String?) {
        Task {
            if let updated = await account.saveProfile(
                displayName: displayName,
                avatarKey: key,
                client: client
            ) {
                guard session.updateProfile(updated, for: client) else { return }
                onSelect(key)
                dismiss()
            }
        }
    }
}
