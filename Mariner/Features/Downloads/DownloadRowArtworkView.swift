import MarinerKit
import SwiftUI

struct DownloadRowEnrichmentRequest: Equatable {
    let itemID: String
    let namespace: UUID
    let active: Bool
    let refreshRevision: UInt64
}

/// Portrait row artwork for a server preparation or saved offline copy. Art
/// resolves through the shared authenticated artwork cache; preparation and
/// device status icons stay overlaid so status never depends on colour or art.
struct DownloadRowArtworkView: View {
    let state: DownloadRowState
    let artPath: String?
    let client: MarinerClient
    let compact: Bool

    var body: some View {
        let width: CGFloat = compact ? 52 : 72
        let height: CGFloat = compact ? 78 : 108
        ZStack(alignment: .bottomLeading) {
            Group {
                if let artPath {
                    RemoteImage(path: artPath, client: client)
                } else {
                    MissingArtworkView()
                }
            }
            .frame(width: width, height: height)
            Image(systemName: symbol)
                .font(MarinerTypography.iconHeadline)
                .foregroundStyle(tint)
                .padding(MarinerSpacing.sm)
                .background(
                    Circle()
                        .fill(MarinerPalette.surfaceContainerHigh.opacity(0.9))
                )
                .padding(MarinerSpacing.xs)
        }
        .frame(width: width, height: height)
        .modifier(ArtworkFrame())
        .accessibilityHidden(true)
    }

    private var tint: Color {
        switch state.device {
        case .saved:
            switch state.playbackValidation {
            case .playable:
                return MarinerPalette.accent
            case .unsupported:
                return MarinerPalette.warning
            case .failed:
                return MarinerPalette.error
            case .checking, .notChecked:
                return MarinerPalette.textMuted
            }
        case .failed, .cancelled:
            return MarinerPalette.error
        case .saving, .notOnDevice:
            switch state.server {
            case .failed, .cancelled:
                return MarinerPalette.error
            default:
                return MarinerPalette.textFoam
            }
        }
    }

    private var symbol: String {
        if state.canPlayOffline { return "checkmark.circle.fill" }
        switch state.device {
        case .saving: return "arrow.down.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle.fill"
        case .saved:
            switch state.playbackValidation {
            case .unsupported, .failed: return "exclamationmark.triangle.fill"
            case .checking: return "hourglass"
            case .playable, .notChecked: return "checkmark.circle.fill"
            }
        case .notOnDevice:
            return state.server.preparationSymbol
        }
    }
}
