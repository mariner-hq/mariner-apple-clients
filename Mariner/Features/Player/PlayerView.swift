import MarinerKit
import SwiftUI

/// Full-bleed player pushed outside the tab chrome. Playback starts
/// automatically from the saved resume position when one exists.
struct PlayerView: View {
    @MarinerStrings private var strings
    let itemId: String
    let client: MarinerClient
    var downloadID: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @Environment(DownloadsStore.self) private var downloads
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var model = PlayerModel()
    @State private var pip = PictureInPictureController()
    @ScaledMetric(relativeTo: .body) private var subtitleLowClearance: CGFloat = 140

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerLowest
                .ignoresSafeArea()
            PlayerSurfaceView(player: model.avPlayer) { layer in
                pip.attach(layer: layer)
            }
            .ignoresSafeArea()

            switch model.phase {
            case .idle, .loading:
                if let resumePosition = model.resumePromptPosition {
                    resumePromptOverlay(position: resumePosition)
                } else {
                    loadingOverlay
                }
            case let .failed(message):
                errorOverlay(message: message)
                PlayerControlsView(
                    model: model,
                    client: client,
                    onClose: close,
                    onTogglePiP: pip.isSupported ? { pip.toggle() } : nil,
                    isPiPActive: pip.isActive
                )
            case let .unavailable(message):
                unavailableOverlay(message: message)
            case .ready:
                subtitleOverlay
                if model.isBuffering {
                    bufferingOverlay
                }
                PlayerControlsView(
                    model: model,
                    client: client,
                    onClose: close,
                    onTogglePiP: pip.isSupported ? { pip.toggle() } : nil,
                    isPiPActive: pip.isActive
                )
                skipMarkerOverlay
                nextUpOverlay
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden(true)
        .task(id: itemId) {
            await downloads.restoreLocalCopies()
            guard !Task.isCancelled, !downloads.isInvalidated else { return }
            if let downloadID {
                let localURL = downloads.localURL(for: itemId, downloadID: downloadID)
                await model.loadOffline(
                    itemId: itemId,
                    downloadID: downloadID,
                    localURL: localURL,
                    downloads: downloads
                )
            } else if let localURL = downloads.localURL(for: itemId, downloadID: nil),
                      let copy = downloads.localPlaybackCopy(for: itemId, downloadID: nil),
                      copy.url == localURL {
                let offlineItem = MediaItem(
                    id: itemId,
                    libraryId: "downloads",
                    title: copy.title,
                    favorited: false
                )
                await model.loadOffline(
                    item: offlineItem,
                    localURL: localURL,
                    copy: copy,
                    savedState: copy.resume,
                    resumeStore: downloads
                )
            } else {
                await model.load(itemId: itemId, client: client)
            }
        }
        .onDisappear {
            pip.stop()
            model.tearDown()
            NotificationCenter.default.post(name: .homeFeedDidChange, object: nil)
        }
        .onChange(of: model.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
            }
        }
        .onChange(of: model.didFinish) { _, finished in
            if finished, model.finishShouldDismiss {
                close()
            }
        }
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if let text = model.activeSubtitleText {
            let style = model.subtitleStyle
            GeometryReader { proxy in
                let geometry = SubtitleOverlayGeometry(
                    containerWidth: Double(proxy.size.width),
                    containerHeight: Double(proxy.size.height),
                    position: style.position,
                    preferredLowClearance: Double(subtitleLowClearance),
                    horizontalMargin: Double(layout.density.detailSpacing),
                    topMargin: Double(max(layout.density.rowSpacing, 12))
                )
                let maxWidth = CGFloat(geometry.maxTextWidth)
                let maxHeight = CGFloat(geometry.availableTextHeight)
                // Measure each candidate at its natural height before applying
                // the stage budget. Capping candidates makes every size "fit".
                ViewThatFits(in: .vertical) {
                    subtitleCueText(text, style: style, step: 0)
                    subtitleCueText(text, style: style, step: 1)
                    subtitleCueText(text, style: style, step: 2)
                }
                .frame(maxWidth: maxWidth, maxHeight: maxHeight, alignment: .bottom)
                .clipped()
                .padding(.bottom, CGFloat(geometry.bottomInset))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .allowsHitTesting(false)
        }
    }

    private func subtitleCueText(
        _ text: String,
        style: SubtitleStyle,
        step: Int
    ) -> some View {
        let backing = style.background.backing(reduceTransparency: reduceTransparency)
        return Text(text)
            .font(subtitleFont(style.size, step: step))
            .foregroundStyle(subtitleTextColor(style.color))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: step < 2)
            .minimumScaleFactor(step == 2 ? 0.75 : 1)
            .padding(.horizontal, backing == nil ? 0 : layout.density.rowSpacing)
            .padding(.vertical, backing == nil ? 0 : 6)
            .background {
                if let backing {
                    RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                        .fill(subtitleBacking(backing))
                }
            }
            .shadow(
                color: MarinerPalette.mediaSubtitleBackingOpaque.opacity(0.85),
                radius: backing == nil ? 4 : 2,
                x: 0,
                y: 1
            )
    }

    private func subtitleFont(_ size: SubtitleStyle.Size, step: Int) -> Font {
        switch (size, step) {
        case (.large, 0): return MarinerTypography.sectionTitle
        case (.large, 1): return MarinerTypography.bodySemibold
        case (.large, _): return MarinerTypography.subheadlineSemibold
        case (.medium, 0): return MarinerTypography.bodySemibold
        case (.medium, 1): return MarinerTypography.subheadlineSemibold
        case (.medium, _): return MarinerTypography.footnoteSemibold
        case (.small, 0): return MarinerTypography.subheadlineSemibold
        case (.small, 1): return MarinerTypography.footnoteSemibold
        case (.small, _): return MarinerTypography.captionSemibold
        }
    }

    private func subtitleTextColor(_ color: SubtitleStyle.Color) -> Color {
        switch color {
        case .light:
            return MarinerPalette.mediaSubtitleLight
        case .yellow:
            return MarinerPalette.mediaSubtitleYellow
        }
    }

    private func subtitleBacking(_ backing: SubtitleStyle.Backing) -> Color {
        switch backing {
        case .translucent:
            return MarinerPalette.mediaSubtitleBackingTranslucent
        case .opaque:
            return MarinerPalette.mediaSubtitleBackingOpaque
        }
    }

    @ViewBuilder
    private var skipMarkerOverlay: some View {
        if let marker = model.activeSkipMarker, let end = marker.endSeconds {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button {
                        Task { await model.skipMarker(marker) }
                    } label: {
                        HStack(spacing: 6) {
                            Text(marker.kind == "intro" ? strings.player.skipIntro : strings.player.skipCredits)
                            Image(systemName: "forward.end.fill")
                                .font(.caption)
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(MarinerPalette.onMedia)
                        .padding(.horizontal, MarinerSpacing.compact)
                        .frame(minHeight: 44)
                        .background(
                            Capsule().fill(panelFill)
                        )
                        .overlay(
                            Capsule().stroke(MarinerPalette.onMedia.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(marker.kind == "intro" ? strings.player.skipIntro : strings.player.skipCredits)
                }
                .padding(.trailing, layout.density.screenMargin - 4)
                .padding(.bottom, 150)
            }
            .id(end)
        }
    }

    @ViewBuilder
    private var nextUpOverlay: some View {
        if model.showsNextUp, let next = model.nextUp {
            VStack {
                Spacer()
                NextUpCardView(
                    item: next,
                    client: client,
                    onPlay: { Task { await model.playNext(client: client) } },
                    onDismiss: { model.dismissNextUp() }
                )
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.bottom, 165)
            }
            .transition(layout.motion.allowsMotion && !reduceMotion ? .opacity : .identity)
            .animation(
                layout.motion.animation(.easeOut(duration: 0.2), reduceMotion: reduceMotion),
                value: model.showsNextUp
            )
        }
    }

    private func resumePromptOverlay(position: Double) -> some View {
        VStack(spacing: 14) {
            Text(strings.common.play)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(MediaFormatting.clockText(seconds: position))
                .font(MarinerTypography.clock)
                .foregroundStyle(MarinerPalette.accent)
                .monospacedDigit()
            HStack(spacing: 12) {
                Button(strings.player.startOver) {
                    Task { await model.restartFromPrompt() }
                }
                .buttonStyle(SecondaryButtonStyle())
                Button(strings.player.resume) {
                    Task { await model.resumeFromPrompt() }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(layout.density.detailSpacing)
        .frame(maxWidth: 340)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(panelFill)
        )
        .padding(.horizontal, layout.density.detailSpacing)
    }

    private var loadingOverlay: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(MarinerPalette.accent)
                .controlSize(.large)
            Text(model.plan == nil ? strings.player.preparing : strings.player.starting)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
        }
        .padding(layout.density.detailSpacing)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(panelFill)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strings.player.preparingAccessibility)
    }

    private var bufferingOverlay: some View {
        ProgressView()
            .tint(MarinerPalette.onMedia)
            .controlSize(.large)
            .padding(18)
            .background(Circle().fill(panelFill))
            .accessibilityLabel(strings.player.bufferingAccessibility)
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.warning)
            Text(strings.player.couldNotPlay)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button(strings.common.tryAgain) {
                    Task { await model.retry(client: client) }
                }
                .buttonStyle(SecondaryButtonStyle())
                Button(strings.common.close, action: close)
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(layout.density.detailSpacing)
        .frame(maxWidth: 360)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(panelFill)
        )
        .padding(.horizontal, layout.density.detailSpacing)
    }

    private func unavailableOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.warning)
            Text(strings.player.couldNotPlay)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.common.close, action: close)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(layout.density.detailSpacing)
        .frame(maxWidth: 360)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(panelFill)
        )
        .accessibilityElement(children: .contain)
    }

    private var panelFill: Color {
        layout.chrome.usesSolidChrome ? MarinerPalette.surfaceContainer : MarinerPalette.overlayScrim
    }

    private func close() {
        pip.stop()
        model.tearDown()
        dismiss()
    }
}
