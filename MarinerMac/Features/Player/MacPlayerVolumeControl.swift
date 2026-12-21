import MarinerKit
import Observation
import SwiftUI

/// Presentation state shared by the compact volume button and its anchored
/// panel so hover can travel between the two without dismissing the panel.
@MainActor
@Observable
final class MacPlayerVolumePanelState {
    private(set) var isPresented = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    func reveal() {
        hideTask?.cancel()
        hideTask = nil
        if !isPresented {
            isPresented = true
        }
    }

    func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(220))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.isPresented = false
        }
    }

    func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    isolated deinit {
        hideTask?.cancel()
    }
}

extension VerticalAlignment {
    private enum VolumePanelAboveChrome: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[.top]
        }
    }

    /// Anchors the compact volume panel above the top edge of the timeline
    /// and time labels instead of over the bottom chrome.
    static let volumePanelAboveChrome = VerticalAlignment(VolumePanelAboveChrome.self)
}

extension Alignment {
    static let volumePanelAboveChromeLeading = Alignment(
        horizontal: .leading,
        vertical: .volumePanelAboveChrome
    )
}

/// Compact local volume control shared by solo and party playback. The
/// circular speaker button toggles mute on click; hover, keyboard focus or
/// VoiceOver reveals an anchored compact panel with the volume slider and a
/// mute/unmute action. Party volume stays local to this viewer.
struct MacPlayerVolumeControl: View {
    static let buttonSize: CGFloat = 44
    static let panelSpacing: CGFloat = MarinerSpacing.md

    @MarinerStrings private var strings
    let panelState: MacPlayerVolumePanelState
    let volumePercent: Double
    let effectiveVolumePercent: Double
    let isMuted: Bool
    let fill: Color
    let onSetVolumePercent: (Double) -> Void
    let onToggleMute: () -> Void
    var onInteraction: () -> Void = {}

    private var muteLabel: String {
        MacPlayerChromeText.muteLabel(isMuted: isMuted, strings: strings)
    }

    private var volumeValue: String {
        MacPlayerChromeText.volumeValue(strings, percent: effectiveVolumePercent)
    }

    private var symbolName: String {
        MacPlayerChromeText.volumeSymbolName(percent: volumePercent, isMuted: isMuted)
    }

    var body: some View {
        Button {
            panelState.reveal()
            onInteraction()
            onToggleMute()
        } label: {
            Image(systemName: symbolName)
                .font(MarinerTypography.iconBody)
        }
        .buttonStyle(MacPlayerChromeIconButtonStyle(fill: fill, size: Self.buttonSize))
        .accessibilityLabel(muteLabel)
        .accessibilityValue(volumeValue)
        .help(muteLabel)
        .onHover { hovering in
            if hovering {
                panelState.reveal()
            } else {
                panelState.scheduleHide()
            }
        }
        .onDisappear {
            panelState.cancelHide()
        }
    }
}

/// Anchored volume panel rendered by the bottom chrome above the timeline so
/// it never covers the seek bar, time labels or transport controls.
struct MacPlayerVolumePanel: View {
    static let accessibilityIdentifier = "mac.player.volumePanel"

    @MarinerStrings private var strings
    let panelState: MacPlayerVolumePanelState
    let volumePercent: Double
    let effectiveVolumePercent: Double
    let isMuted: Bool
    let fill: Color
    let onSetVolumePercent: (Double) -> Void
    let onToggleMute: () -> Void
    var onInteraction: () -> Void = {}

    private var muteLabel: String {
        MacPlayerChromeText.muteLabel(isMuted: isMuted, strings: strings)
    }

    private var volumeLabel: String {
        MacPlayerChromeText.volumeLabel(strings)
    }

    private var volumeValue: String {
        MacPlayerChromeText.volumeValue(strings, percent: effectiveVolumePercent)
    }

    private var symbolName: String {
        MacPlayerChromeText.volumeSymbolName(percent: volumePercent, isMuted: isMuted)
    }

    var body: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Button {
                onInteraction()
                onToggleMute()
            } label: {
                Image(systemName: symbolName)
                    .font(MarinerTypography.iconBody)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(muteLabel)
            .accessibilityValue(volumeValue)
            .help(muteLabel)

            Slider(
                value: Binding(
                    get: { effectiveVolumePercent },
                    set: { newValue in
                        onSetVolumePercent(newValue)
                        onInteraction()
                    }
                ),
                in: 0...100
            )
            .frame(minWidth: 80, idealWidth: 140, maxWidth: 140)
            .tint(MarinerPalette.onMedia)
            .accessibilityLabel(volumeLabel)
            .accessibilityValue(volumeValue)

            Text(volumeValue)
                .font(MarinerTypography.caption.monospacedDigit())
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(minWidth: 36, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, MarinerSpacing.sm)
        .padding(.vertical, 6)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.mediaControlBacking.opacity(0.75))
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(fill)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.onMedia.opacity(0.25), lineWidth: 1)
        )
        .shadow(
            color: MarinerPalette.mediaSubtitleBackingOpaque.opacity(0.35),
            radius: 12,
            x: 0,
            y: 4
        )
        .onHover { hovering in
            if hovering {
                panelState.reveal()
            } else {
                panelState.scheduleHide()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(Self.accessibilityIdentifier)
    }
}

extension View {
    /// Anchors the compact volume panel to the leading edge of the bottom
    /// chrome content and places it with comfortable spacing above the top
    /// edge of the attached timeline and time labels.
    func macPlayerVolumePanelOverlay(
        isPresented: Bool,
        panelState: MacPlayerVolumePanelState,
        volumePercent: Double,
        effectiveVolumePercent: Double,
        isMuted: Bool,
        fill: Color,
        onSetVolumePercent: @escaping (Double) -> Void,
        onToggleMute: @escaping () -> Void,
        onInteraction: @escaping () -> Void
    ) -> some View {
        overlay(alignment: .volumePanelAboveChromeLeading) {
            if isPresented {
                MacPlayerVolumePanel(
                    panelState: panelState,
                    volumePercent: volumePercent,
                    effectiveVolumePercent: effectiveVolumePercent,
                    isMuted: isMuted,
                    fill: fill,
                    onSetVolumePercent: onSetVolumePercent,
                    onToggleMute: onToggleMute,
                    onInteraction: onInteraction
                )
                .padding(.bottom, MacPlayerVolumeControl.panelSpacing)
                .alignmentGuide(.volumePanelAboveChrome) { $0[.bottom] }
                .transition(.opacity)
            }
        }
    }
}
