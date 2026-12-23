import MarinerKit
import SwiftUI

/// Compact native mini-player shown above the tab bar while a solo session is
/// minimized. It renders the live `PlayerModel` and forwards transport to the
/// same session; no second AVPlayer surface or audio session is created.
struct MiniPlayerView: View {
    @MarinerStrings private var strings
    let model: PlayerModel
    let onExpand: () -> Void
    let onClose: () -> Void

    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @State private var contentWidth: CGFloat = 360

    private var presentation: MiniPlayerPresentation {
        MiniPlayerPresentation(
            item: model.item,
            phase: model.presentationPhase,
            position: model.position,
            duration: model.duration,
            isPlaying: model.isPlaying,
            strings: strings,
            locale: locale
        )
    }

    private var controlSize: CGFloat {
        max(44, layout.targets.minimumTargetHeight)
    }

    private var cardFill: Color {
        reduceTransparency || layout.chrome.usesSolidChrome
            ? MarinerPalette.surfaceContainerHigh
            : MarinerPalette.surfaceContainerHigh.opacity(0.96)
    }

    var body: some View {
        let state = presentation
        Group {
            if typeSize.isAccessibilitySize {
                stackedLayout(state)
            } else {
                rowLayout(state)
            }
        }
        .padding(.horizontal, MiniPlayerMetrics.cardHorizontalPadding)
        .padding(.vertical, MiniPlayerMetrics.cardVerticalPadding)
        .background(
            cardFill,
            in: RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.55), lineWidth: layout.focus.borderWidth)
        )
        .shadow(
            color: MarinerPalette.overlayScrim.opacity(reduceTransparency ? 0 : 0.28),
            radius: reduceTransparency ? 0 : 10,
            y: reduceTransparency ? 0 : 4
        )
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            let available = max(0, width - MiniPlayerMetrics.cardHorizontalPadding * 2)
            if abs(contentWidth - available) > 0.5 {
                contentWidth = available
            }
        }
    }

    private func rowLayout(_ state: MiniPlayerPresentation) -> some View {
        let showsSkips = MiniPlayerMetrics.showsSkipControls(
            availableWidth: contentWidth,
            controlSize: controlSize,
            isAccessibilitySize: false
        )
        return HStack(alignment: .center, spacing: MiniPlayerMetrics.rowSpacing) {
            expandButton(state)
            HStack(spacing: MiniPlayerMetrics.controlSpacing) {
                if showsSkips {
                    skipButton(
                        systemName: "gobackward.10",
                        label: strings.player.goBack10,
                        delta: -10,
                        enabled: state.isPlayable
                    )
                }
                playPauseButton(state)
                if showsSkips {
                    skipButton(
                        systemName: "goforward.10",
                        label: strings.player.goForward10,
                        delta: 10,
                        enabled: state.isPlayable
                    )
                }
                closeButton()
            }
        }
    }

    private func stackedLayout(_ state: MiniPlayerPresentation) -> some View {
        VStack(alignment: .leading, spacing: MiniPlayerMetrics.rowSpacing) {
            expandButton(state)
            HStack(spacing: MiniPlayerMetrics.controlSpacing) {
                skipButton(
                    systemName: "gobackward.10",
                    label: strings.player.goBack10,
                    delta: -10,
                    enabled: state.isPlayable
                )
                playPauseButton(state)
                skipButton(
                    systemName: "goforward.10",
                    label: strings.player.goForward10,
                    delta: 10,
                    enabled: state.isPlayable
                )
                Spacer(minLength: MiniPlayerMetrics.rowSpacing)
                closeButton()
            }
        }
    }

    private func expandButton(_ state: MiniPlayerPresentation) -> some View {
        Button(action: onExpand) {
            VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title)
                        .font(typeSize.isAccessibilitySize
                            ? MarinerTypography.bodySemibold
                            : MarinerTypography.subheadlineSemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .multilineTextAlignment(.leading)
                    if let context = state.context {
                        Text(context)
                            .font(MarinerTypography.caption)
                            .foregroundStyle(MarinerPalette.textMuted)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: MarinerSpacing.sm) {
                    MiniPlayerProgressBar(fraction: state.progressFraction)
                    Text(state.timelineAccessibilityValue ?? state.currentTimeText)
                        .font(MarinerTypography.caption2)
                        .monospacedDigit()
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: controlSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(state.expandAccessibilityLabel)
        .accessibilityValue(state.expandAccessibilityValue)
    }

    private func playPauseButton(_ state: MiniPlayerPresentation) -> some View {
        Button {
            model.togglePlayback()
        } label: {
            PlayerSymbolView(systemName: state.isPlaying ? "pause.fill" : "play.fill", size: 20)
                .foregroundStyle(state.isPlayable ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
                .frame(width: controlSize, height: controlSize)
                .background(
                    Circle().fill(state.isPlayable ? MarinerPalette.accent : MarinerPalette.surfaceContainer)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!state.isPlayable)
        .accessibilityLabel(state.isPlaying ? strings.common.pause : strings.common.play)
    }

    private func skipButton(
        systemName: String,
        label: String,
        delta: Double,
        enabled: Bool
    ) -> some View {
        Button {
            Task { await model.skip(by: delta) }
        } label: {
            PlayerSymbolView(systemName: systemName, size: 20)
                .foregroundStyle(enabled ? MarinerPalette.textFoam : MarinerPalette.textMuted)
                .frame(width: controlSize, height: controlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private func closeButton() -> some View {
        Button(action: onClose) {
            PlayerSymbolView(systemName: "xmark", size: 18)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(width: controlSize, height: controlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.player.closePlayer)
    }
}

private struct MiniPlayerProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(MarinerPalette.outlineVariant.opacity(0.4))
                Capsule()
                    .fill(MarinerPalette.accent)
                    .frame(
                        width: MiniPlayerMetrics.progressFillWidth(
                            availableWidth: proxy.size.width,
                            fraction: fraction
                        )
                    )
            }
        }
        .frame(height: MiniPlayerMetrics.progressBarHeight)
        .accessibilityHidden(true)
    }
}
