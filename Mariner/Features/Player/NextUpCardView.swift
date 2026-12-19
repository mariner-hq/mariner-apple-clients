import MarinerKit
import SwiftUI

struct NextUpCardView: View {
    @MarinerStrings private var strings
    let offer: NextUpOffer
    let client: MarinerClient
    let onAutoplay: @MainActor @Sendable (Bool) -> Void
    let onPlay: () -> Void
    let onDismiss: () -> Void
    let onClose: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    private var item: MediaItem { offer.item }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack {
                Text(strings.player.nextUp.uppercased(with: locale))
                    .font(.caption.weight(.semibold))
                    .tracking(1)
                    .foregroundStyle(MarinerPalette.accent)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(strings.player.closePlayer)
            }
            HStack(spacing: MarinerSpacing.md) {
                if !typeSize.isAccessibilitySize {
                    RemoteImage(path: item.backdropUrl ?? item.posterUrl, client: client)
                        .frame(width: 96, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.tiny))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    Text(item.displayTitle)
                        .font(.headline)
                    let metadata = [
                        item.contextLabel(locale: locale),
                        MediaFormatting.runtimeText(minutes: item.runtime, locale: locale)
                    ].compactMap { $0 }
                    if !metadata.isEmpty {
                        Text(MediaFormatting.metadataLine(metadata, locale: locale))
                            .font(.subheadline)
                            .foregroundStyle(MarinerPalette.textMuted)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Toggle(isOn: Binding(get: { offer.autoplay }, set: onAutoplay)) {
                Text(strings.preferences.autoplayNext)
            }
            .tint(MarinerPalette.accent)
            .disabled(offer.isSaving)
            .frame(minHeight: 44)
            if let message = offer.errorMessage {
                Text(message).font(.footnote)
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions }
                VStack { actions }
            }
        }
        .foregroundStyle(MarinerPalette.textFoam)
        .padding(MarinerSpacing.md)
        .background(MarinerPalette.surfaceContainer, in: RoundedRectangle(cornerRadius: MarinerRadius.panel))
    }

    @ViewBuilder
    private var actions: some View {
        Button(action: onPlay) {
            HStack {
                Text(strings.player.playNext)
                if let seconds = offer.remaining {
                    Text(Duration.seconds(seconds), format: .units(allowed: [.seconds], width: .abbreviated))
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, MarinerSpacing.md)
        }
        .buttonStyle(PrimaryButtonStyle())
        .accessibilityHint(strings.playNamed(item.displayTitle))
        Button(strings.player.stay, action: onDismiss)
            .buttonStyle(SecondaryButtonStyle())
    }
}
