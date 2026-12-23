import MarinerKit
import SwiftUI
import UIKit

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

    @State private var scrub = PlayerTimelineScrub()

    private var scrubValue: Double? { scrub.value }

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
            TimelineSlider(
                seconds: currentSeconds,
                duration: total,
                label: strings.player.seek,
                time: accessibilityValue,
                onDraft: { value in
                    let wasEditing = scrub.isScrubbing
                    if let value { scrub.update(value) } else { scrub.reset() }
                    if wasEditing != scrub.isScrubbing {
                        onScrubbingChanged(scrub.isScrubbing)
                        onInteraction()
                    }
                },
                onSeek: { target in
                    onInteraction()
                    onSeek(target)
                }
            )
            .tint(MarinerPalette.accent)
            .frame(height: 44)
            .disabled(isDisabled || total <= 0)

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

/// A clear-track tap need not start native slider tracking. Let UIKit cancel
/// tracking for a recognized tap; a drag instead fails the tap recognizer and
/// commits only on touch-up. Scroll cancellation discards the draft.
private struct TimelineSlider: UIViewRepresentable {
    let seconds: Double
    let duration: Double
    let label: String
    let time: String
    let onDraft: (Double?) -> Void
    let onSeek: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        let coordinator = context.coordinator
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap))
        tap.delaysTouchesEnded = true
        slider.addGestureRecognizer(tap)
        slider.addTarget(coordinator, action: #selector(Coordinator.begin), for: .touchDown)
        slider.addTarget(coordinator, action: #selector(Coordinator.change), for: .valueChanged)
        slider.addTarget(coordinator, action: #selector(Coordinator.end), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(coordinator, action: #selector(Coordinator.cancel), for: .touchCancel)
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.parent = self
        slider.semanticContentAttribute = context.environment.layoutDirection == .rightToLeft
            ? .forceRightToLeft : .forceLeftToRight
        slider.isEnabled = context.environment.isEnabled
        slider.accessibilityLabel = label
        slider.accessibilityValue = time
        if !slider.isTracking {
            slider.value = duration > 0 ? Float(seconds / duration) : 0
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: TimelineSlider
        private var editing = false

        init(_ parent: TimelineSlider) { self.parent = parent }

        @objc func begin(_ slider: UISlider) {
            editing = true
            parent.onDraft(Double(slider.value) * parent.duration)
        }

        @objc func change(_ slider: UISlider) {
            guard slider.isEnabled else { return }
            let target = Double(slider.value) * parent.duration
            if editing {
                parent.onDraft(target)
            } else {
                // Native accessibility adjustments have no touch sequence.
                parent.onSeek(target)
            }
        }

        @objc func cancel() {
            guard editing else { return }
            editing = false
            parent.onDraft(nil)
        }

        @objc func end(_ slider: UISlider) {
            guard editing else { return }
            cancel()
            if slider.isEnabled { parent.onSeek(Double(slider.value) * parent.duration) }
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let slider = gesture.view as? UISlider, slider.isEnabled else { return }
            cancel()
            let track = slider.trackRect(forBounds: slider.bounds)
            let left = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: 0).midX
            let right = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: 1).midX
            let width = abs(right - left)
            guard width > 0 else { return }
            let x = gesture.location(in: slider).x
            let fraction = min(max((x - min(left, right)) / width, 0), 1)
            let rtl = slider.effectiveUserInterfaceLayoutDirection == .rightToLeft
            parent.onSeek(Double(rtl ? 1 - fraction : fraction) * parent.duration)
        }
    }
}
