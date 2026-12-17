import MarinerKit
import SwiftUI

/// Profile header with avatar, identity and account connection summary.
struct AccountProfileCard: View {
    @MarinerStrings private var strings
    let user: User
    let serverURL: URL
    let client: MarinerClient
    let onAvatarTap: () -> Void

    private var initials: String {
        MediaFormatting.initials(for: user.effectiveDisplayName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Button(action: onAvatarTap) {
                    Group {
                        if let key = user.profile.avatarKey?.trimmedNonEmpty {
                            RemoteImage(path: "/avatars/\(key).webp", client: client)
                                .frame(width: 64, height: 64)
                                .clipShape(Circle())
                        } else {
                            Text(initials)
                                .font(MarinerTypography.sectionTitle)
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
                        .font(MarinerTypography.sectionTitle)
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
                            .padding(.horizontal, MarinerSpacing.sm)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(MarinerPalette.accent.opacity(0.14))
                            )
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(MarinerSpacing.lg)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
            )

            VStack(spacing: 0) {
                infoRow(label: strings.account.server, value: serverURL.absoluteString)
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
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
            )
        }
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
        }
        .padding(.horizontal, MarinerSpacing.compact)
        .padding(.vertical, MarinerSpacing.md)
    }
}
