import MarinerKit
import SwiftUI

/// Profile header with avatar, identity and account connection summary.
struct AccountProfileCard: View {
    @MarinerStrings private var strings
    let user: User
    let serverURL: URL
    let client: MarinerClient
    let onAvatarTap: () -> Void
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let identity = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
                : AnyLayout(HStackLayout(spacing: MarinerSpacing.lg))
            identity {
                Button(action: onAvatarTap) {
                    Group {
                        if let key = avatarKey {
                            RemoteImage(path: "/avatars/\(key).webp", client: client)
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

                VStack(alignment: .leading, spacing: 4) {
                    Text(user.effectiveDisplayName)
                        .font(MarinerTypography.itemTitle)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("@\(user.username)")
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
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
            }
            .padding(MarinerSpacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [MarinerPalette.accent.opacity(0.25), .clear],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))

            VStack(spacing: 0) {
                infoRow(label: strings.account.server, value: serverURL.absoluteString)
                infoRow(
                    label: strings.account.persona,
                    value: "\(strings.profileKind(user.profile.kind)) · \(strings.account.kindNote)"
                )
                infoRow(label: strings.account.contentLimit, value: contentLimit)
                infoRow(
                    label: strings.account.role,
                    value: user.isAdmin ? strings.account.administrator : strings.account.viewer
                )
            }
            .padding(.top, MarinerSpacing.sm)
            .padding(.bottom, MarinerSpacing.md)
        }
        .modifier(ArtworkFrame())
    }

    private func infoRow(label: String, value: String) -> some View {
        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return row {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 12)
            }
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(
                    maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
                    alignment: typeSize.isAccessibilitySize ? .leading : .trailing
                )
        }
        .padding(.horizontal, MarinerSpacing.xl)
        .padding(.vertical, MarinerSpacing.xs)
        .accessibilityElement(children: .combine)
    }
}
