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

/// Compact local player volume control shared by solo and party playback: a
/// 44pt speaker button reflecting mute state that opens a popover with a
/// horizontal slider and a mute/unmute action. Volume stays local to the
/// device and never changes the shared party room transport.
struct PlayerVolumeControlView: View {
    @MarinerStrings private var strings
    let volumePercent: Double
    let isMuted: Bool
    let fill: Color
    let onSetVolume: (Double) -> Void
    let onToggleMute: () -> Void
    var onInteraction: () -> Void = {}
    var isPresented: Binding<Bool>? = nil

    @State private var internalPresented = false

    private var presented: Binding<Bool> {
        isPresented ?? Binding(
            get: { internalPresented },
            set: { internalPresented = $0 }
        )
    }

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
        Button {
            onInteraction()
            presented.wrappedValue.toggle()
        } label: {
            PlayerSymbolView(systemName: symbolName, size: 22)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
                .background(Circle().fill(fill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel(PlayerChromeText.volumeLabel(strings))
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(.isButton)
        .popover(isPresented: presented) {
            PlayerVolumePopoverView(
                volumePercent: volumePercent,
                isMuted: isMuted,
                onSetVolume: { value in
                    onInteraction()
                    onSetVolume(value)
                },
                onToggleMute: {
                    onInteraction()
                    onToggleMute()
                }
            )
            .presentationCompactAdaptation(.popover)
            .presentationBackground(MarinerPalette.surfaceContainerHigh)
        }
    }
}

/// Popover body for the compact volume control. The vertical stack keeps the
/// horizontal slider and 44pt mute/unmute action legible without clipping at
/// compact widths, six locales or accessibility text sizes.
struct PlayerVolumePopoverView: View {
    @MarinerStrings private var strings
    let volumePercent: Double
    let isMuted: Bool
    let onSetVolume: (Double) -> Void
    let onToggleMute: () -> Void

    private var effectivePercent: Double {
        min(100, max(0, isMuted ? 0 : volumePercent.isFinite ? volumePercent : 0))
    }

    private var accessibilityValue: String {
        PlayerChromeText.volumeValue(strings, percent: effectivePercent)
    }

    private var muteActionSymbol: String {
        isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Slider(
                value: Binding(
                    get: { effectivePercent },
                    set: { onSetVolume($0) }
                ),
                in: 0...100
            )
            .tint(MarinerPalette.accent)
            .frame(minHeight: 44)
            .accessibilityLabel(PlayerChromeText.volumeLabel(strings))
            .accessibilityValue(accessibilityValue)

            Button(action: onToggleMute) {
                HStack(spacing: MarinerSpacing.sm) {
                    PlayerSymbolView(systemName: muteActionSymbol, size: 18)
                        .foregroundStyle(MarinerPalette.textFoam)
                    Text(PlayerChromeText.muteLabel(isMuted: isMuted, strings: strings))
                        .font(MarinerTypography.footnoteSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, MarinerSpacing.sm)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .fill(MarinerPalette.surfaceContainer)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(PlayerChromeText.muteLabel(isMuted: isMuted, strings: strings))
            .accessibilityValue(accessibilityValue)
        }
        .padding(MarinerSpacing.md)
        .frame(width: 250)
        .background(MarinerPalette.surfaceContainerHigh)
        .foregroundStyle(MarinerPalette.textFoam)
    }
}
