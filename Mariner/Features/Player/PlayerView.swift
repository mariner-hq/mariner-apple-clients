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
    @Environment(\.dynamicTypeSize) private var typeSize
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
                playbackPanel {
                    if let resumePosition = model.resumePromptPosition {
                        resumePromptOverlay(position: resumePosition)
                    } else {
                        loadingOverlay
                    }
                }
            case let .failed(message):
                playbackPanel { errorOverlay(message: message) }
            case let .unavailable(message):
                playbackPanel { unavailableOverlay(message: message) }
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
        .onChange(of: model.finishShouldDismiss) { _, shouldDismiss in
            if shouldDismiss { close() }
        }
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if let text = model.activeSubtitleText {
            SubtitleOverlayView(text: text, style: model.subtitleStyle)
        }
    }

    @ViewBuilder
    private var skipMarkerOverlay: some View {
        if let marker = model.activeSkipMarker, let end = marker.endSeconds {
            SkipMarkerPillView(marker: marker, fill: panelFill) {
                Task { await model.skipMarker(marker) }
            }
            .id(end)
        }
    }

    @ViewBuilder
    private var nextUpOverlay: some View {
        if let offer = model.nextOffer, offer.remaining != 0 {
            ScrollView {
                NextUpCardView(
                    offer: offer,
                    client: client,
                    onAutoplay: { model.setAutoplay($0, for: offer) },
                    onPlay: { Task { await model.playNext(offer) } },
                    onDismiss: { model.dismissNextUp(offer) },
                    onClose: close
                )
                .frame(maxWidth: 480)
                .padding(layout.density.screenMargin)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .background(MarinerPalette.surfaceContainerLowest.opacity(reduceTransparency ? 1 : 0.72))
            .accessibilityAddTraits(.isModal)
            .transition(layout.motion.allowsMotion && !reduceMotion ? .opacity : .identity)
        }
    }

    private func playbackPanel<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        MarinerStateScrollView(isStandaloneState: true) {
            VStack(spacing: MarinerSpacing.md) {
                content()
                Button(strings.player.closePlayer, action: close)
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .multilineTextAlignment(.center)
            .padding(layout.density.detailSpacing)
            .frame(maxWidth: 380)
            .background(MarinerPalette.surfaceContainer, in: RoundedRectangle(
                cornerRadius: MarinerRadius.large, style: .continuous
            ))
            .padding(layout.density.detailSpacing)
        }
    }

    private func resumePromptOverlay(position: Double) -> some View {
        let actions = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(spacing: MarinerSpacing.sm))
        return VStack(spacing: 14) {
            Text(strings.common.play)
                .font(.headline)
                .foregroundStyle(MarinerPalette.textFoam)
            Text(MediaFormatting.clockText(seconds: position))
                .font(MarinerTypography.clock)
                .foregroundStyle(MarinerPalette.accent)
                .monospacedDigit()
            actions {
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
            Button(strings.common.tryAgain) {
                Task { await model.retry(client: client) }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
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
        }
        .accessibilityElement(children: .combine)
    }

    private var panelFill: Color {
        layout.chrome.usesSolidChrome || reduceTransparency
            ? MarinerPalette.mediaControlBacking : MarinerPalette.overlayScrim
    }

    private func close() {
        pip.stop()
        model.tearDown()
        dismiss()
    }
}
