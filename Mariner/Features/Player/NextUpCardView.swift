import MarinerKit
import SwiftUI

/// End-of-episode card offering the next episode without forcing playback.
struct NextUpCardView: View {
    let item: MediaItem
    let client: MarinerClient
    let onPlay: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RemoteImage(path: item.posterUrl ?? item.backdropUrl, client: client)
                .frame(width: 96, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 4) {
                Text(strings.player.nextUp.uppercased())
                    .font(.caption2.weight(.semibold))
                    .tracking(1)
                    .foregroundStyle(MarinerPalette.accent)
                Text(item.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(2)
                if let context = item.contextLabel {
                    Text(context)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    Button(action: onPlay) {
                        Text(strings.player.playNext)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(MarinerPalette.onPrimary)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(MarinerPalette.accent)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.playNamed(item.displayTitle))

                    Button(action: onDismiss) {
                        Text(strings.player.stay)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(MarinerPalette.textFoam)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(MarinerPalette.surfaceContainerHigh)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.player.stay)
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(MarinerPalette.surfaceContainer.opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1)
        )
    }
}
