import MarinerKit
import SwiftUI

/// Real signed-in identity for the Account destination: display name, username,
/// admin status, server, persona, content limit and role. Modelled on the iOS
/// profile card without requiring the iOS artwork loader.
struct MacAccountProfileCard: View {
    @MarinerStrings private var strings
    let user: User
    let serverURL: URL
    let client: MarinerClient
    let onAvatarTap: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    private var initials: String {
        MediaFormatting.initials(for: user.effectiveDisplayName)
    }

    private var avatarKey: String? {
        AvatarCatalog.normalizedKey(user.profile.avatarKey)
    }

    private var contentLimit: String {
        user.profile.maxContentRating?.trimmedNonEmpty ?? strings.account.noLimit
    }

    private var personaValue: String {
        "\(strings.profileKind(user.profile.kind)) · \(strings.account.kindNote)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            identityHeader
                .padding(MarinerSpacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [MarinerPalette.accent.opacity(0.22), MarinerPalette.surfaceContainer.opacity(0)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            VStack(spacing: 0) {
                infoRow(label: strings.account.server, value: serverURL.absoluteString)
                MacAccountDivider()
                infoRow(label: strings.account.persona, value: personaValue)
                MacAccountDivider()
                infoRow(label: strings.account.contentLimit, value: contentLimit)
                MacAccountDivider()
                infoRow(
                    label: strings.account.role,
                    value: user.isAdmin ? strings.account.administrator : strings.account.viewer
                )
            }
            .padding(.vertical, MarinerSpacing.xs)
        }
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1)
        )
    }

    private var identityHeader: some View {
        let identityLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.lg))
        return identityLayout {
            Button(action: onAvatarTap) {
                Group {
                    if let avatarKey {
                        MacArtwork(client: client, path: "/avatars/\(avatarKey).webp")
                            .frame(width: 76, height: 76)
                            .clipShape(Circle())
                    } else {
                        Text(initials)
                            .font(MarinerTypography.itemTitle)
                            .foregroundStyle(MarinerPalette.onPrimary)
                            .padding(MarinerSpacing.sm)
                            .frame(minWidth: 76, minHeight: 76)
                            .background(Circle().fill(MarinerPalette.accent.gradient))
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "pencil")
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .frame(minWidth: 26, minHeight: 26)
                        .background(MarinerPalette.surfaceContainerHigh, in: Circle())
                        .overlay(Circle().strokeBorder(MarinerPalette.surfaceContainer, lineWidth: 2))
                        .accessibilityHidden(true)
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(format: strings.account.avatarChangeFormat, user.effectiveDisplayName))
            .accessibilityValue(strings.avatarLabel(for: user.profile.avatarKey))

            VStack(alignment: .leading, spacing: 3) {
                Text(user.effectiveDisplayName)
                    .font(MarinerTypography.itemTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: "@\(user.username)")
                    .font(MarinerTypography.subheadline)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if user.isAdmin {
                    Text(strings.account.adminBadge)
                        .font(MarinerTypography.caption2.weight(.semibold))
                        .tracking(0.8)
                        .foregroundStyle(MarinerPalette.accent)
                        .padding(.horizontal, MarinerSpacing.sm)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(MarinerPalette.accent.opacity(0.14))
                        )
                        .padding(.top, 2)
                }
            }
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: MarinerSpacing.md))
        return row {
            Text(label)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: MarinerSpacing.md)
            }
            Text(value)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(
                    maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
                    alignment: typeSize.isAccessibilitySize ? .leading : .trailing
                )
        }
        .padding(.horizontal, layout.density.cardPadding + MarinerSpacing.sm)
        .padding(.vertical, MarinerSpacing.xs + 2)
        .accessibilityElement(children: .combine)
    }
}
