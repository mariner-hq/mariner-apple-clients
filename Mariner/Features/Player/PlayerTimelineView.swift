import MarinerKit
import SwiftUI

/// Pure timeline copy shared by solo and party scrubbers and tests.
enum PlayerTimelineText {
    static func accessibilityValue(position: Double, duration: Double) -> String {
        let clampedDuration = duration.isFinite ? max(duration, 0) : 0
        let clampedPosition = position.isFinite
            ? min(max(position, 0), clampedDuration > 0 ? clampedDuration : max(position, 0))
            : 0
        return "\(MediaFormatting.clockText(seconds: clampedPosition)) / \(MediaFormatting.clockText(seconds: clampedDuration))"
    }
}

/// Shared seek scrubber for solo and party playback: one native slider with a
/// trickplay preview above while scrubbing and plain time labels directly
/// below. The owning model/controller remains the transport authority; this
/// view only owns the drag draft and reports scrub start/end and seeks.
struct PlayerTimelineView: View {
    @MarinerStrings private var strings
    let position: Double
    let duration: Double
    let client: MarinerClient
    var trickplay: TrickplayManifest? = nil
    let compactHeight: Bool
    let isDisabled: Bool
    let onSeek: (Double) -> Void
    var onScrubbingChanged: (Bool) -> Void = { _ in }
    var onInteraction: () -> Void = {}

    @State private var scrubValue: Double?

    private var total: Double {
        duration.isFinite ? max(duration, 0) : 0
    }

    private var currentSeconds: Double {
        if let scrubValue { return scrubValue }
        guard position.isFinite else { return 0 }
        if total > 0 {
            return min(max(position, 0), total)
        }
        return max(position, 0)
    }

    private var sliderRange: ClosedRange<Double> {
        0...max(total, 1)
    }

    private var displayedSeconds: Double {
        min(max(currentSeconds, sliderRange.lowerBound), sliderRange.upperBound)
    }

    private var accessibilityValue: String {
        PlayerTimelineText.accessibilityValue(position: currentSeconds, duration: total)
    }

    var body: some View {
        VStack(spacing: compactHeight ? 2 : 6) {
            if let manifest = trickplay, let scrubValue {
                TrickplayPreviewView(manifest: manifest, client: client, seconds: scrubValue)
                    .frame(width: compactHeight ? 96 : 160, height: compactHeight ? 54 : 90)
                    .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                            .stroke(MarinerPalette.onMedia.opacity(0.3), lineWidth: 1)
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Slider(
                value: Binding(
                    get: { displayedSeconds },
                    set: { scrubValue = $0 }
                ),
                in: sliderRange,
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = currentSeconds
                        onScrubbingChanged(true)
                        onInteraction()
                    } else {
                        let target = scrubValue ?? currentSeconds
                        scrubValue = nil
                        onScrubbingChanged(false)
                        onInteraction()
                        onSeek(target)
                    }
                }
            )
            .tint(MarinerPalette.accent)
            .frame(minHeight: 44)
            .disabled(isDisabled || total <= 0)
            .accessibilityLabel(strings.player.seek)
            .accessibilityValue(accessibilityValue)

            HStack {
                Text(MediaFormatting.clockText(seconds: currentSeconds))
                    .font(.caption.monospacedDigit())
                Spacer()
                Text(MediaFormatting.clockText(seconds: total))
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(MarinerPalette.onMedia.opacity(0.85))
            .accessibilityHidden(true)
        }
    }
}
