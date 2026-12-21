import MarinerKit
import SwiftUI

/// Shared bottom transport for the live party player: one combined timeline,
/// compact leading local volume beside transport, and trailing captions, PiP
/// and AirPlay actions. All transport commands still go through the party
/// model so the server stays authoritative; volume and mute stay local.
struct PartyLiveTransportControlsView: View {
    @MarinerStrings private var strings
    let model: PartyLivePlayerModel
    let client: MarinerClient
    let pip: PictureInPictureController
    let compactHeight: Bool
    let isLeaving: Bool
    @Binding var isScrubbing: Bool
    @Binding var showsVolumePopover: Bool
    let onInteraction: () -> Void

    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var controlFill: Color {
        layout.chrome.usesSolidChrome || reduceTransparency
            ? MarinerPalette.mediaControlBacking
            : MarinerPalette.overlayScrim.opacity(0.85)
    }

    var body: some View {
        VStack(spacing: compactHeight ? 4 : 8) {
            PlayerTimelineView(
                position: model.position,
                duration: model.duration,
                client: client,
                trickplay: model.trickplay,
                compactHeight: compactHeight,
                isDisabled: model.duration <= 0 || isLeaving,
                onSeek: { target in
                    onInteraction()
                    Task { await model.seek(to: target) }
                },
                onScrubbingChanged: { editing in
                    isScrubbing = editing
                    onInteraction()
                },
                onInteraction: onInteraction
            )
            transportRow
        }
    }

    /// Local volume and primary transport sit together on the leading edge in
    /// both LTR and RTL; secondary actions wrap to a trailing line only when
    /// compact widths cannot fit one row.
    private var transportRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MarinerSpacing.sm) {
                leadingTransportControls
                Spacer(minLength: 4)
                trailingTransportControls
            }
            VStack(spacing: 4) {
                HStack(spacing: MarinerSpacing.sm) {
                    leadingTransportControls
                    Spacer(minLength: 0)
                }
                HStack(spacing: MarinerSpacing.sm) {
                    Spacer(minLength: 0)
                    trailingTransportControls
                }
            }
        }
    }

    private var leadingTransportControls: some View {
        HStack(spacing: 4) {
            PlayerVolumeControlView(
                volumePercent: model.volumePercent,
                isMuted: model.isMuted,
                fill: controlFill,
                onSetVolume: { model.setVolumePercent($0) },
                onToggleMute: { model.toggleMute() },
                onInteraction: onInteraction,
                isPresented: $showsVolumePopover
            )
            transportButton(systemName: "gobackward.10", label: strings.player.goBack10) {
                Task { await model.skip(by: -10) }
            }
            playPauseButton
            transportButton(systemName: "goforward.10", label: strings.player.goForward10) {
                Task { await model.skip(by: 10) }
            }
        }
    }

    private var playPauseButton: some View {
        Button {
            onInteraction()
            Task { await model.togglePlayback() }
        } label: {
            PlayerSymbolView(systemName: model.isPlaying ? "pause.fill" : "play.fill", size: 28)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 64, height: 64)
                .background(Circle().fill(controlFill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.isPlaying ? strings.common.pause : strings.common.play)
        .frame(minWidth: 44, minHeight: 44)
    }

    @ViewBuilder
    private var trailingTransportControls: some View {
        HStack(spacing: 4) {
            if model.hasCaptionsMenu {
                partyCaptionsMenu
            }
            if pip.isSupported {
                Button {
                    onInteraction()
                    pip.toggle()
                } label: {
                    PlayerSymbolView(systemName: pip.isActive ? "pip.exit" : "pip.enter", size: 20)
                        .foregroundStyle(MarinerPalette.onMedia)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(controlFill))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(strings.player.pictureInPicture)
                .frame(minWidth: 44, minHeight: 44)
            }
            AirPlayRouteButton()
                .frame(width: 44, height: 44)
                .accessibilityLabel(strings.player.airPlay)
                .simultaneousGesture(TapGesture().onEnded { onInteraction() })
        }
    }

    private func transportButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            onInteraction()
            action()
        } label: {
            PlayerSymbolView(systemName: systemName, size: 24)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .frame(minWidth: 44, minHeight: 44)
    }

    private var partyCaptionsMenu: some View {
        Menu {
            if !model.textSubtitleTracks.isEmpty {
                Section(strings.player.subtitleTextGroup) {
                    Button {
                        onInteraction()
                        Task { await model.selectSidecarSubtitle(nil) }
                    } label: {
                        menuItemText(strings.player.subtitlesOff, selected: model.selectedSubtitleId == nil)
                    }
                    ForEach(model.textSubtitleTracks) { track in
                        Button {
                            onInteraction()
                            Task { await model.selectSidecarSubtitle(track.id) }
                        } label: {
                            menuItemText(track.label, selected: model.selectedSubtitleId == track.id)
                        }
                    }
                }
            }
            if !model.burnableSubtitleTracks.isEmpty {
                Section(strings.player.subtitleImageGroup) {
                    ForEach(model.burnableSubtitleTracks) { track in
                        Button {
                            onInteraction()
                            Task { await model.selectSharedBurnTrack(track.id) }
                        } label: {
                            menuItemText(
                                track.label,
                                selected: model.effectiveSharedBurnTrackId == track.id
                            )
                        }
                    }
                }
            }
            if model.sharedBurnTrackId != nil, !model.burnTracker.isClearing {
                Button {
                    onInteraction()
                    Task { await model.clearSharedBurn() }
                } label: {
                    Text(strings.party.sharedSubtitlesClear)
                }
            }
        } label: {
            PlayerSymbolView(systemName: "captions.bubble", size: 20)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
                .background(Circle().fill(controlFill))
        }
        .accessibilityLabel(strings.player.subtitles)
        .simultaneousGesture(TapGesture().onEnded { onInteraction() })
    }

    @ViewBuilder
    private func menuItemText(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }
}
