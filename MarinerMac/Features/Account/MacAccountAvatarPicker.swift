import MarinerKit
import SwiftUI

/// Built-in avatar grid mirroring the Web manifest plus an initials choice.
/// Selecting an avatar saves through `AccountStore`, preserving the profile's
/// display name and refreshing the signed-in session.
struct MacAccountAvatarPicker: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    let currentKey: String?
    let displayName: String
    @Environment(SessionStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @State private var account = AccountStore()

    private var selectedKey: String? {
        AvatarCatalog.normalizedKey(currentKey)
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 64), spacing: MarinerSpacing.ten)]
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            ScrollView {
                VStack(alignment: .leading, spacing: MarinerSpacing.compact) {
                    Text(strings.account.avatarHint)
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let errorMessage = account.profileError {
                        Text(errorMessage)
                            .font(MarinerTypography.footnote)
                            .foregroundStyle(MarinerPalette.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LazyVGrid(columns: columns, spacing: MarinerSpacing.ten) {
                        initialsButton
                        ForEach(AvatarCatalog.keys, id: \.self) { key in
                            avatarButton(key)
                        }
                    }
                }
                .padding(MarinerSpacing.xl)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 420, idealHeight: 520)
        .background(MarinerPalette.background)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.sm) {
            Text(strings.account.avatarTitle)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if account.isSavingProfile {
                ProgressView()
                    .controlSize(.small)
                    .tint(MarinerPalette.accent)
                    .accessibilityLabel(strings.common.loading)
            }
            Button(strings.common.close) {
                dismiss()
            }
            .buttonStyle(MacAccountSecondaryButtonStyle())
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(strings.common.close)
        }
        .padding(.horizontal, layout.density.screenMargin + MarinerSpacing.sm)
        .padding(.vertical, MarinerSpacing.md)
    }

    private var initialsButton: some View {
        let selected = selectedKey == nil
        return Button {
            select(nil)
        } label: {
            Text(MediaFormatting.initials(for: displayName))
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.onPrimary)
                .frame(width: 64, height: 64)
                .background(Circle().fill(MarinerPalette.accent))
                .overlay(
                    Circle().stroke(
                        selected
                            ? MarinerPalette.accent
                            : MarinerPalette.outlineVariant.opacity(0.5),
                        lineWidth: selected ? 3 : 1
                    )
                )
        }
        .buttonStyle(.plain)
        .disabled(account.isSavingProfile)
        .accessibilityLabel(strings.account.avatarUseInitials)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func avatarButton(_ key: String) -> some View {
        let selected = selectedKey == key
        return Button {
            select(key)
        } label: {
            MacArtwork(client: client, path: "/avatars/\(key).webp")
                .frame(width: 64, height: 64)
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(
                        selected
                            ? MarinerPalette.accent
                            : MarinerPalette.outlineVariant.opacity(0.5),
                        lineWidth: selected ? 3 : 1
                    )
                )
        }
        .buttonStyle(.plain)
        .disabled(account.isSavingProfile)
        .accessibilityLabel(strings.avatarLabel(for: key))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func select(_ key: String?) {
        guard !account.isSavingProfile else { return }
        Task {
            let result = await MacAccountActions.saveProfile(
                displayName: displayName,
                avatarKey: key,
                account: account,
                store: store,
                client: client
            )
            switch result {
            case .applied, .unauthorized:
                dismiss()
            case .cancelled, .ignored, .failed:
                break
            }
        }
    }
}
