import MarinerKit
import SwiftUI

/// Pure chrome labels and symbols kept consistent across player locales.
enum PlayerChromeText {
    static func volumeLabel(_ strings: AppStrings) -> String {
        strings.player.volume
    }

    static func volumeValue(_ strings: AppStrings, percent: Double) -> String {
        let clamped = min(100, max(0, percent.isFinite ? percent : 0))
        return String(format: strings.preferences.percentFormat, Int(clamped.rounded()))
    }

    static func muteLabel(isMuted: Bool, strings: AppStrings) -> String {
        isMuted ? strings.player.unmute : strings.player.mute
    }

    static func volumeSymbolName(percent: Double, isMuted: Bool = false) -> String {
        if isMuted || percent <= 0 { return "speaker.slash.fill" }
        if percent < 50 { return "speaker.wave.1.fill" }
        if percent < 75 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

/// Local player volume capsule: a mute toggle bound to the remembered level
/// and an inline slider for touch. Used by party playback today; volume stays
/// local to the device and never changes the shared room transport.
struct PlayerVolumeControlView: View {
    @MarinerStrings private var strings
    let volumePercent: Double
    let isMuted: Bool
    let fill: Color
    let onSetVolume: (Double) -> Void
    let onToggleMute: () -> Void
    @Environment(\.marinerLayout) private var layout

    private var effectivePercent: Double {
        isMuted ? 0 : volumePercent
    }

    private var symbolName: String {
        PlayerChromeText.volumeSymbolName(percent: volumePercent, isMuted: isMuted)
    }

    private var accessibilityValue: String {
        PlayerChromeText.volumeValue(strings, percent: effectivePercent)
    }

    var body: some View {
        HStack(spacing: MarinerSpacing.xs) {
            Button(action: onToggleMute) {
                Image(systemName: symbolName)
                    .font(MarinerTypography.iconBody)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(PlayerChromeText.muteLabel(isMuted: isMuted, strings: strings))
            .accessibilityValue(accessibilityValue)

            Slider(
                value: Binding(
                    get: { effectivePercent },
                    set: { onSetVolume($0) }
                ),
                in: 0...100
            )
            .tint(MarinerPalette.onMedia)
            .frame(minWidth: 72, maxWidth: 150)
            .accessibilityLabel(PlayerChromeText.volumeLabel(strings))
            .accessibilityValue(accessibilityValue)
        }
        .padding(.horizontal, MarinerSpacing.xs)
        .frame(minHeight: 44)
        .background(Capsule().fill(fill))
    }
}
