import MarinerKit
import SwiftUI

/// Compact in-window mini-player shown at the bottom of the signed-in
/// library shell. It observes the same `MacPlayerSession` as the full player
/// so title, position, transport, Now Playing and the AVPlayer survive
/// minimizing without another session or restart.
///
/// Keyboard behavior while minimized is deliberately focus-scoped: the full
/// player's window key monitor is uninstalled on minimize, so typing in
/// search fields, editors and sheets is never intercepted. Space toggles
/// playback only while this bar itself has keyboard focus; focused native
/// buttons and the system Now Playing commands keep their own behavior.
struct MacMiniPlayerView: View {
    @MarinerStrings private var strings
    let playback: MacPlayerSession
    let onExpand: () -> Void
    let onClose: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @State private var availableWidth: CGFloat?
    @FocusState private var isKeyboardFocused: Bool

    private var model: MacPlayerModel { playback.model }

    private var isStacked: Bool {
        MacMiniPlayerLayout.usesStackedLayout(
            availableWidth: availableWidth,
            typeSize: typeSize
        )
    }

    private var showsSkips: Bool {
        MacMiniPlayerLayout.showsSkipControls(availableWidth: availableWidth)
    }

    private var currentText: String {
        MediaFormatting.clockText(seconds: model.position)
    }

    private var totalText: String {
        MediaFormatting.clockText(seconds: model.duration)
    }

    private var progressFraction: Double {
        MacMiniPlayerLayout.progressFraction(
            position: model.position,
            duration: model.duration
        )
    }

    private var titleText: String {
        if let title = playback.displayTitle {
            return title
        }
        switch model.presentationPhase {
        case .failed, .unavailable:
            return strings.player.couldNotPlay
        default:
            return strings.player.preparing
        }
    }

    private var contextText: String? {
        switch model.presentationPhase {
        case let .failed(message), let .unavailable(message):
            return message
        default:
            return playback.contextLabel(locale: locale)
        }
    }

    private var isReady: Bool {
        model.presentationPhase == .ready
    }

    private var canSkip: Bool {
        isReady && !model.authExpired
    }

    var body: some View {
        VStack(spacing: 0) {
            progressBar
            Group {
                if isStacked {
                    stackedContent
                } else {
                    regularContent
                }
            }
            .padding(.horizontal, layout.density.rowSpacing + 4)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity)
        .background(MarinerPalette.surfaceContainer)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(MarinerPalette.outlineVariant.opacity(0.55))
                .frame(height: 1)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            availableWidth = width
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MacMiniPlayerLayout.barIdentifier)
        .focusable()
        .focused($isKeyboardFocused)
        .focusEffectDisabled()
        .overlay {
            if isKeyboardFocused {
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .strokeBorder(
                        MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                        lineWidth: layout.focus.ringWidth
                    )
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(.space) {
            guard isKeyboardFocused, isReady, !model.authExpired else { return .ignored }
            model.togglePlayback()
            return .handled
        }
    }

    private var regularContent: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.sm) {
            transportControls
            titleBlock
            timeLabels
            expandButton
            closeButton
        }
    }

    private var stackedContent: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack(alignment: .top, spacing: MarinerSpacing.sm) {
                titleBlock
                expandButton
                closeButton
            }
            HStack(spacing: MarinerSpacing.sm) {
                transportControls
                Spacer(minLength: MarinerSpacing.sm)
                timeLabels
            }
        }
    }

    private var progressBar: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                Rectangle()
                    .fill(MarinerPalette.accent)
                    .frame(width: proxy.size.width * progressFraction)
                Spacer(minLength: 0)
            }
            .background(MarinerPalette.outlineVariant.opacity(0.35))
        }
        .frame(height: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.player.playbackProgress)
        .accessibilityValue("\(currentText) / \(totalText)")
        .accessibilityIdentifier(MacMiniPlayerLayout.progressIdentifier)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(titleText)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                if isReady, model.isBuffering {
                    Image("PortLight")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                        .accessibilityLabel(strings.player.bufferingAccessibility)
                }
            }
            if let contextText, !contextText.isEmpty {
                Text(contextText)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var timeLabels: some View {
        HStack(spacing: 4) {
            Text(currentText)
            Text("/")
                .accessibilityHidden(true)
            Text(totalText)
        }
        .font(MarinerTypography.caption.monospacedDigit())
        .foregroundStyle(MarinerPalette.textMuted)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var transportControls: some View {
        HStack(spacing: MarinerSpacing.sm) {
            if showsSkips {
                skipButton(
                    systemName: "gobackward.10",
                    label: strings.player.goBack10,
                    delta: -10
                )
            }
            playbackControl
            if showsSkips {
                skipButton(
                    systemName: "goforward.10",
                    label: strings.player.goForward10,
                    delta: 10
                )
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var playbackControl: some View {
        switch model.presentationPhase {
        case .ready:
            let label = model.isPlaying ? strings.common.pause : strings.common.play
            Button {
                model.togglePlayback()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(MarinerTypography.iconHeadline)
            }
            .buttonStyle(MacMiniPlayerButtonStyle(emphasis: .primary))
            .accessibilityLabel(label)
            .help(label)
        case .idle, .loading:
            statusSlot {
                Image("PortLight")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
            }
            .background {
                // A video minimized before the first frame still needs a
                // display layer to establish output. Never attach PiP here.
                if let player = model.avPlayer, model.resumePromptPosition == nil {
                    MacPlayerSurfaceView(player: player, pictureInPicture: nil) { layer in
                        model.observeDisplay(layer)
                    }
                    .clipShape(Circle())
                    .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(model.loadingPhase.accessibilityLabel(strings))
        case .failed, .unavailable:
            statusSlot {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(MarinerTypography.iconBody)
                    .foregroundStyle(MarinerPalette.warning)
            }
            .accessibilityLabel(strings.player.couldNotPlay)
        }
    }

    private func statusSlot<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(width: 44, height: 44)
            .background(Circle().fill(MarinerPalette.surfaceContainerHigh))
            .accessibilityElement(children: .ignore)
    }

    private func skipButton(
        systemName: String,
        label: String,
        delta: Double
    ) -> some View {
        Button {
            Task { await playback.model.skip(by: delta) }
        } label: {
            Image(systemName: systemName)
                .flipsForRightToLeftLayoutDirection(layoutDirection == .rightToLeft)
                .font(MarinerTypography.iconBody)
        }
        .buttonStyle(MacMiniPlayerButtonStyle(emphasis: .secondary))
        .disabled(!canSkip)
        .accessibilityLabel(label)
        .help(label)
    }

    private var expandButton: some View {
        Button(action: onExpand) {
            Image(systemName: "rectangle.expand.vertical")
                .font(MarinerTypography.iconBody)
        }
        .buttonStyle(MacMiniPlayerButtonStyle(emphasis: .secondary))
        .accessibilityLabel(strings.player.expandPlayer)
        .help(strings.player.expandPlayer)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(MarinerTypography.bodySemibold)
        }
        .buttonStyle(MacMiniPlayerButtonStyle(emphasis: .secondary))
        .accessibilityLabel(strings.player.closePlayer)
        .help(strings.player.closePlayer)
    }
}

/// Circular 44pt mini-player controls using semantic palette tokens and calm
/// press feedback that stays still under Reduce Motion.
private struct MacMiniPlayerButtonStyle: ButtonStyle {
    enum Emphasis {
        case primary
        case secondary
    }

    let emphasis: Emphasis
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    private var foreground: Color {
        guard isEnabled else { return MarinerPalette.textMuted }
        switch emphasis {
        case .primary: return MarinerPalette.onPrimary
        case .secondary: return MarinerPalette.textFoam
        }
    }

    private var fill: Color {
        guard isEnabled else { return MarinerPalette.surfaceContainerLow }
        switch emphasis {
        case .primary: return MarinerPalette.accent
        case .secondary: return MarinerPalette.surfaceContainerHigh
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let allowsMotion = !reduceMotion && layout.motion.allowsMotion
        configuration.label
            .foregroundStyle(foreground)
            .frame(width: 44, height: 44)
            .background(Circle().fill(fill))
            .contentShape(Circle())
            .scaleEffect(
                configuration.isPressed && isEnabled && allowsMotion ? 0.94 : 1
            )
            .animation(
                layout.motion.animation(.easeOut(duration: 0.12), reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}
