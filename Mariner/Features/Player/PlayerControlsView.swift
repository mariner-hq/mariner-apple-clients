import MarinerKit
import SwiftUI

/// Overlay controls for the video player: title bar, scrubber, skip and
/// play/pause. All actions go through `PlayerModel`; the view holds only the
/// short-lived drag value.
struct PlayerControlsView: View {
    let model: PlayerModel
    let client: MarinerClient
    let onClose: () -> Void
    var onTogglePiP: (() -> Void)?
    var isPiPActive = false

    @Environment(\.marinerLayout) private var layout
    @State private var scrubValue: Double?

    private var displayedSeconds: Double {
        scrubValue ?? model.position
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar
                    .background(chromeBarBackground(isTop: true))
                Spacer(minLength: 0)
                if !model.isPlaying, !model.isBuffering, case .ready = model.phase {
                    Button {
                        model.togglePlayback()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(MarinerTypography.iconTitle)
                            .foregroundStyle(MarinerPalette.onMedia)
                            .frame(width: 76, height: 76)
                            .background(Circle().fill(controlFill))
                    }
                    .accessibilityLabel(strings.common.play)
                }
                Spacer(minLength: 0)
                bottomBar
                    .background(chromeBarBackground(isTop: false))
            }
        }
        .foregroundStyle(MarinerPalette.onMedia)
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(MarinerTypography.bodySemibold)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(controlFill))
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
                    .padding(.horizontal, MarinerSpacing.sm)
                    .padding(.vertical, MarinerSpacing.xs)
                    .background(Capsule().fill(controlFill))
                    .accessibilityLabel(strings.playbackMode(modeLabel))
            }
        }
        .padding(.horizontal, layout.density.screenMargin - 4)
        .padding(.top, MarinerSpacing.sm)
        .padding(.bottom, layout.density.detailSpacing)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if let manifest = model.trickplay, let scrubValue {
                TrickplayPreviewView(manifest: manifest, client: client, seconds: scrubValue)
                    .frame(width: 160, height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                            .stroke(MarinerPalette.onMedia.opacity(0.3), lineWidth: 1)
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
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

            HStack(spacing: 12) {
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
                        .font(MarinerTypography.itemTitleSemibold)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(controlFill))
                }
                .accessibilityLabel(model.isPlaying ? strings.common.pause : strings.common.play)
                transportButton(
                    systemName: "goforward.10",
                    label: strings.player.goForward10
                ) {
                    Task { await model.skip(by: 10, client: client) }
                }
                if model.subtitleTracks.contains(where: \.servable) {
                    subtitleMenu
                }
                if let onTogglePiP {
                    Button(action: onTogglePiP) {
                        Image(systemName: isPiPActive ? "pip.exit" : "pip.enter")
                            .font(MarinerTypography.iconBody)
                            .foregroundStyle(MarinerPalette.onMedia)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(strings.player.pictureInPicture)
                }
                AirPlayRouteButton()
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(strings.player.airPlay)
            }
            .padding(.bottom, MarinerSpacing.md)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, layout.density.detailSpacing)
    }

    @ViewBuilder
    private func chromeBarBackground(isTop: Bool) -> some View {
        if layout.chrome.usesSolidChrome {
            MarinerPalette.surfaceContainerLowest
        } else {
            LinearGradient(
                colors: isTop
                    ? [MarinerPalette.overlayScrim, MarinerPalette.overlayScrim.opacity(0)]
                    : [MarinerPalette.overlayScrim.opacity(0), MarinerPalette.overlayScrim],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private var controlFill: Color {
        layout.chrome.usesSolidChrome
            ? MarinerPalette.surfaceContainerHigh
            : MarinerPalette.overlayScrim.opacity(0.75)
    }

    private var subtitleMenu: some View {
        Menu {
            Button {
                Task { await model.selectSubtitle(nil, client: client) }
            } label: {
                if model.selectedSubtitleId == nil {
                    Label(strings.player.subtitlesOff, systemImage: "checkmark")
                } else {
                    Text(strings.player.subtitlesOff)
                }
            }
            ForEach(model.subtitleTracks.filter(\.servable)) { track in
                Button {
                    Task { await model.selectSubtitle(track.id, client: client) }
                } label: {
                    if model.selectedSubtitleId == track.id {
                        Label(track.label, systemImage: "checkmark")
                    } else {
                        Text(track.label)
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(strings.player.subtitles)
    }

    private func transportButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(MarinerTypography.iconBody)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }
}
