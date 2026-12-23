import MarinerKit
import SwiftUI

/// Single shared seek/timeline bar for solo and party players. One slider is
/// the only bar; elapsed and total time sit beneath it as plain text with no
/// capsule background. Scrubbing stays local until release, then the owning
/// player performs the seek. Trickplay previews render above this control.
struct MacPlayerTimelineView: View {
    @MarinerStrings private var strings
    @Binding var scrubValue: Double?
    let positionSeconds: Double
    let durationSeconds: Double
    let isDisabled: Bool
    var onInteraction: () -> Void = {}
    let onSeek: (Double) -> Void

    private var total: Double {
        max(durationSeconds, 0)
    }

    private var sliderUpperBound: Double {
        max(total, 1)
    }

    private var clampedPosition: Double {
        min(max(positionSeconds, 0), sliderUpperBound)
    }

    private var current: Double {
        if let scrubValue {
            return min(max(scrubValue, 0), sliderUpperBound)
        }
        return total > 0 ? min(max(positionSeconds, 0), total) : max(positionSeconds, 0)
    }

    private var accessibilityValue: String {
        "\(MediaFormatting.clockText(seconds: current)) / \(MediaFormatting.clockText(seconds: total))"
    }

    var body: some View {
        VStack(spacing: MarinerSpacing.xs) {
            Slider(
                value: Binding(
                    get: { scrubValue ?? clampedPosition },
                    set: { scrubValue = $0 }
                ),
                in: 0...sliderUpperBound,
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = PlayerTimelineScrub.beginning(
                            current: clampedPosition,
                            existing: scrubValue
                        )
                        onInteraction()
                    } else {
                        let target = PlayerTimelineScrub.ending(
                            existing: scrubValue,
                            current: positionSeconds
                        )
                        scrubValue = nil
                        onInteraction()
                        onSeek(target)
                    }
                }
            )
            .tint(MarinerPalette.accent)
            .disabled(isDisabled || total <= 0)
            .accessibilityLabel(strings.player.seek)
            .accessibilityValue(accessibilityValue)

            HStack(spacing: MarinerSpacing.sm) {
                Text(MediaFormatting.clockText(seconds: current))
                Spacer(minLength: 0)
                Text(MediaFormatting.clockText(seconds: total))
            }
            .font(MarinerTypography.caption.monospacedDigit())
            .foregroundStyle(MarinerPalette.onMedia.opacity(0.85))
        }
    }
}
