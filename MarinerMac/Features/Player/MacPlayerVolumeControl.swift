import MarinerKit
import SwiftUI

/// Compact local volume control shared by solo and party playback. The
/// circular speaker button toggles mute on click; hover, keyboard focus or
/// VoiceOver reveals an anchored compact panel with the volume slider and a
/// mute/unmute action. Party volume stays local to this viewer.
struct MacPlayerVolumeControl: View {
    static let buttonSize: CGFloat = 44

    @MarinerStrings private var strings
    let volumePercent: Double
    let effectiveVolumePercent: Double
    let isMuted: Bool
    let fill: Color
    let onSetVolumePercent: (Double) -> Void
    let onToggleMute: () -> Void
    var onInteraction: () -> Void = {}
    var onExpandedChange: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var showsPanel = false
    @State private var hideTask: Task<Void, Never>?

    private var isExpanded: Bool {
        showsPanel || voiceOver || switchControl
    }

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
        Button {
            reveal()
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
        .overlay(alignment: .bottomLeading) {
            if isExpanded {
                panel
                    .offset(y: -MacPlayerVolumeControl.buttonSize - 20)
                    .transition(.opacity)
            }
        }
        .onHover { hovering in
            if hovering {
                reveal()
            } else {
                scheduleHide()
            }
        }
        .onChange(of: isExpanded, initial: true) { _, expanded in
            onExpandedChange(expanded)
        }
        .onDisappear {
            hideTask?.cancel()
            hideTask = nil
        }
    }

    private var panel: some View {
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
            .frame(width: 140)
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
                reveal()
            } else {
                scheduleHide()
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func reveal() {
        hideTask?.cancel()
        hideTask = nil
        if !showsPanel {
            showsPanel = true
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(220))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            showsPanel = false
        }
    }
}
