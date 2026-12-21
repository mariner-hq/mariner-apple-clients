import MarinerKit
import SwiftUI

/// Circular party avatar backed by the server-served avatar art with an
/// initials fallback. The surrounding row supplies the accessible name.
struct MacPartyAvatarView: View {
    let name: String
    let avatarKey: String?
    let client: MarinerClient
    var size: CGFloat = 36

    private var initials: String {
        MediaFormatting.initials(for: name)
    }

    var body: some View {
        Group {
            if let key = avatarKey?.trimmedNonEmpty {
                MacArtwork(client: client, path: "/avatars/\(key).webp")
            } else {
                ZStack {
                    Circle().fill(MarinerPalette.surfaceContainerHigh)
                    Text(initials)
                        .font(MarinerTypography.captionSemibold)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .padding(4)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle().stroke(MarinerPalette.outlineVariant.opacity(0.5), lineWidth: 1)
        )
        .accessibilityHidden(true)
    }
}

/// Live or lobby status with a text label so colour is never the only cue.
struct MacPartyStatusPill: View {
    @MarinerStrings private var strings
    let live: Bool

    var body: some View {
        Text(live ? strings.party.live : strings.party.lobby)
            .font(MarinerTypography.captionSemibold)
            .foregroundStyle(live ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
            .padding(.horizontal, MarinerSpacing.sm)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(
                    live ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                )
            )
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Shared inline notice for lobby warnings, action errors and membership
/// changes. Text and symbol carry the meaning; tint is supplementary.
struct MacPartyNoticeView: View {
    let text: String
    var symbol: String = "exclamationmark.triangle.fill"
    var tint: Color = MarinerPalette.warning

    var body: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.sm) {
            Image(systemName: symbol)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(MarinerTypography.footnote)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(MarinerSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(tint.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(tint.opacity(0.4), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

/// Rising reaction emoji overlay; the persistent chat line remains the record.
struct MacPartyReactionFlyOver: View {
    let reactions: [PartyReactionBurst]

    var body: some View {
        HStack(spacing: MarinerSpacing.compact) {
            ForEach(reactions) { reaction in
                MacPartyReactionEmoji(emoji: reaction.emoji)
                    .id(reaction.id)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct MacPartyReactionEmoji: View {
    let emoji: String
    @State private var risen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Text(emoji)
            .font(MarinerTypography.iconHero)
            .offset(y: risen ? -64 : 0)
            .opacity(risen ? 0 : 1)
            .onAppear {
                guard !reduceMotion, layout.motion.allowsMotion else { return }
                withAnimation(
                    layout.motion.animation(
                        .easeOut(duration: PartyChatPolicy.reactionVisibleSeconds),
                        reduceMotion: reduceMotion
                    )
                ) {
                    risen = true
                }
            }
    }
}
