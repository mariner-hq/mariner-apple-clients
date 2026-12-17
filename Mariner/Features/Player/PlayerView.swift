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
    @State private var model = PlayerModel()
    @State private var pip = PictureInPictureController()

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
            if let localURL = downloads.localURL(for: itemId, downloadID: downloadID) {
                let title = downloads.localTitle(for: itemId, downloadID: downloadID)
                let offlineItem = MediaItem(
                    id: itemId,
                    libraryId: "downloads",
                    title: title,
                    favorited: false
                )
                await model.loadOffline(item: offlineItem, localURL: localURL, client: client)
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
            Text(text)
                .font(MarinerTypography.bodySemibold)
                .foregroundStyle(MarinerPalette.onMedia)
                .multilineTextAlignment(.center)
                .padding(.horizontal, layout.density.rowSpacing)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                        .fill(subtitleFill)
                )
                .frame(maxWidth: 560)
                .padding(.horizontal, layout.density.detailSpacing)
                .padding(.bottom, 170)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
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

    private var panelFill: Color {
        layout.chrome.usesSolidChrome ? MarinerPalette.surfaceContainer : MarinerPalette.overlayScrim
    }

    private var subtitleFill: Color {
        layout.chrome.usesSolidChrome
            ? MarinerPalette.surfaceContainer.opacity(0.92)
            : MarinerPalette.overlayScrim.opacity(0.75)
    }

    private func close() {
        pip.stop()
        model.tearDown()
        dismiss()
    }
}
