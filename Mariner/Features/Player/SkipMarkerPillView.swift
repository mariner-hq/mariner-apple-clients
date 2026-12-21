import MarinerKit
import SwiftUI

/// Skip-intro/credits button shared by solo and party playback. The label
/// wraps and grows vertically at large Dynamic Type sizes while keeping a
/// 44pt minimum target.
struct SkipMarkerPillButton: View {
    @MarinerStrings private var strings
    let marker: MediaMarker
    let fill: Color
    let onSkip: () -> Void

    private var label: String {
        marker.kind == "intro" ? strings.player.skipIntro : strings.player.skipCredits
    }

    var body: some View {
        Button(action: onSkip) {
            HStack(spacing: 6) {
                Text(label)
                    .font(MarinerTypography.footnoteSemibold)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                PlayerSymbolView(systemName: "forward.end.fill", size: 14)
            }
            .foregroundStyle(MarinerPalette.onMedia)
            .padding(.horizontal, MarinerSpacing.compact)
            .padding(.vertical, MarinerSpacing.xs)
            .frame(minHeight: 44)
            .background(
                Capsule().fill(fill)
            )
            .overlay(
                Capsule().stroke(MarinerPalette.onMedia.opacity(0.35), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Floating intro/credits skip pill shared by solo and party playback. The
/// action seeks through the owning transport (local engine or party control).
struct SkipMarkerPillView: View {
    let marker: MediaMarker
    let fill: Color
    var bottomPadding: CGFloat = 150
    let onSkip: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer(minLength: 0)
                SkipMarkerPillButton(marker: marker, fill: fill, onSkip: onSkip)
            }
            .padding(.trailing, layout.density.screenMargin - 4)
            .padding(.bottom, bottomPadding)
        }
    }
}
