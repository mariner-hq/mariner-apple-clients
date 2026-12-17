import MarinerKit
import SwiftUI

/// Full-bleed player pushed outside the tab chrome. Playback starts
/// automatically from the saved resume position when one exists.
struct PlayerView: View {
    let itemId: String
    let client: MarinerClient
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var model = PlayerModel()

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerLowest
                .ignoresSafeArea()
            PlayerSurfaceView(player: model.avPlayer)
                .ignoresSafeArea()

            switch model.phase {
            case .idle, .loading:
                loadingOverlay
            case let .failed(message):
                errorOverlay(message: message)
                PlayerControlsView(model: model, client: client, onClose: close)
            case .ready:
                if model.isBuffering {
                    bufferingOverlay
                }
                PlayerControlsView(model: model, client: client, onClose: close)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden(true)
        .task(id: itemId) {
            await model.load(itemId: itemId, client: client)
        }
        .onDisappear {
            model.tearDown()
        }
        .onChange(of: model.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized()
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
        .padding(24)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MarinerPalette.overlayScrim)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strings.player.preparingAccessibility)
    }

    private var bufferingOverlay: some View {
        ProgressView()
            .tint(MarinerPalette.onMedia)
            .controlSize(.large)
            .padding(18)
            .background(Circle().fill(MarinerPalette.overlayScrim))
            .accessibilityLabel(strings.player.bufferingAccessibility)
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 28))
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
        .padding(24)
        .frame(maxWidth: 360)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(MarinerPalette.overlayScrim)
        )
        .padding(.horizontal, 24)
    }

    private func close() {
        model.tearDown()
        dismiss()
    }
}
