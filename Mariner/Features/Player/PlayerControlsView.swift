import MarinerKit
import SwiftUI

/// Overlay controls for the video player: title bar, scrubber, skip and
/// play/pause. All actions go through `PlayerModel`; the view holds only the
/// short-lived drag value.
struct PlayerControlsView: View {
    let model: PlayerModel
    let client: MarinerClient
    let onClose: () -> Void

    @State private var scrubValue: Double?

    private var displayedSeconds: Double {
        scrubValue ?? model.position
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar
                    .background(
                        LinearGradient(
                            colors: [MarinerPalette.overlayScrim, MarinerPalette.overlayScrim.opacity(0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                Spacer(minLength: 0)
                if !model.isPlaying, !model.isBuffering, case .ready = model.phase {
                    Button {
                        model.togglePlayback()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(MarinerPalette.onMedia)
                            .frame(width: 76, height: 76)
                            .background(Circle().fill(MarinerPalette.overlayScrim))
                    }
                    .accessibilityLabel(strings.common.play)
                }
                Spacer(minLength: 0)
                bottomBar
                    .background(
                        LinearGradient(
                            colors: [MarinerPalette.overlayScrim.opacity(0), MarinerPalette.overlayScrim],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
        }
        .foregroundStyle(MarinerPalette.onMedia)
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(MarinerPalette.overlayScrim.opacity(0.7)))
            }
            .accessibilityLabel(strings.player.closePlayer)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.item?.displayTitle ?? "")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let context = model.item?.contextLabel {
                    Text(context)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.onMedia.opacity(0.75))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let modeLabel = model.modeLabel {
                Text(modeLabel)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(MarinerPalette.overlayScrim.opacity(0.7)))
                    .accessibilityLabel(strings.playbackMode(modeLabel))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 24)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            Slider(
                value: Binding(
                    get: { scrubValue ?? model.position },
                    set: { scrubValue = $0 }
                ),
                in: 0...max(model.duration, 1),
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = model.position
                    } else {
                        let target = scrubValue ?? model.position
                        scrubValue = nil
                        Task { await model.seek(to: target, client: client) }
                    }
                }
            )
            .tint(MarinerPalette.accent)
            .disabled(model.duration <= 0)
            .accessibilityLabel(strings.player.seek)

            HStack {
                Text(MediaFormatting.clockText(seconds: displayedSeconds))
                    .font(.caption.monospacedDigit())
                Spacer()
                Text(MediaFormatting.clockText(seconds: model.duration))
                    .font(.caption.monospacedDigit())
            }
            .foregroundStyle(MarinerPalette.onMedia.opacity(0.85))

            HStack(spacing: 36) {
                transportButton(
                    systemName: "gobackward.10",
                    label: strings.player.goBack10
                ) {
                    Task { await model.skip(by: -10, client: client) }
                }
                Button {
                    model.togglePlayback()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(MarinerPalette.overlayScrim.opacity(0.8)))
                }
                .accessibilityLabel(model.isPlaying ? strings.common.pause : strings.common.play)
                transportButton(
                    systemName: "goforward.10",
                    label: strings.player.goForward10
                ) {
                    Task { await model.skip(by: 10, client: client) }
                }
            }
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
    }

    private func transportButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 22, weight: .medium))
                .frame(width: 48, height: 48)
        }
        .accessibilityLabel(label)
    }
}
