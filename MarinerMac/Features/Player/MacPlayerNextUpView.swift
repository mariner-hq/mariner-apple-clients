import MarinerKit
import SwiftUI

/// End-of-playback next-up offer for the macOS player. Autoplay writes the
/// same shared preference as iOS; the countdown only runs with autoplay on.
struct MacPlayerNextUpView: View {
    @MarinerStrings private var strings
    let offer: NextUpOffer
    let client: MarinerClient
    let onAutoplay: @MainActor @Sendable (Bool) -> Void
    let onPlay: () -> Void
    let onDismiss: () -> Void
    let onClose: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    private var item: MediaItem { offer.item }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack {
                Text(strings.player.nextUp.uppercased(with: locale))
                    .font(MarinerTypography.captionSemibold)
                    .tracking(1)
                    .foregroundStyle(MarinerPalette.accent)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(MarinerTypography.bodySemibold)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(strings.player.closePlayer)
            }
            HStack(spacing: MarinerSpacing.md) {
                if !typeSize.isAccessibilitySize {
                    MacArtwork(
                        client: client,
                        path: item.backdropUrl ?? item.posterUrl,
                        rendition: .card
                    )
                    .frame(width: 110, height: 64)
                    .clipShape(
                        RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous)
                    )
                }
                VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                    Text(item.displayTitle)
                        .font(MarinerTypography.heading)
                        .fixedSize(horizontal: false, vertical: true)
                    let metadata = [
                        item.contextLabel(locale: locale),
                        MediaFormatting.runtimeText(minutes: item.runtime, locale: locale),
                    ].compactMap { $0 }
                    if !metadata.isEmpty {
                        Text(MacMediaFormatting.metadataLine(metadata, locale: locale))
                            .font(MarinerTypography.subheadline)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Toggle(
                isOn: Binding(
                    get: { offer.autoplay },
                    set: { onAutoplay($0) }
                )
            ) {
                Text(strings.preferences.autoplayNext)
                    .font(MarinerTypography.subheadline)
            }
            .tint(MarinerPalette.accent)
            .disabled(offer.isSaving)
            .frame(minHeight: 44)
            if let message = offer.errorMessage {
                Text(message)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: MarinerSpacing.sm) { actions }
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) { actions }
            }
        }
        .foregroundStyle(MarinerPalette.textFoam)
        .padding(layout.density.cardPadding)
        .background(
            MarinerPalette.surfaceContainer,
            in: RoundedRectangle(cornerRadius: MarinerRadius.panel, style: .continuous)
        )
    }

    @ViewBuilder
    private var actions: some View {
        Button(action: onPlay) {
            HStack(spacing: MarinerSpacing.xs) {
                Text(strings.player.playNext)
                if let seconds = offer.remaining {
                    Text(Duration.seconds(seconds), format: .units(allowed: [.seconds], width: .abbreviated))
                        .monospacedDigit()
                }
            }
        }
        .buttonStyle(MacPlayerPrimaryButtonStyle())
        .accessibilityHint(strings.playNamed(item.displayTitle))
        Button(strings.player.stay, action: onDismiss)
            .buttonStyle(MacLibrarySecondaryButtonStyle())
    }
}
