import MarinerKit
import SwiftUI

/// Floating intro/credits skip pill shared by solo and party playback. The
/// action seeks through the owning transport (local engine or party control).
struct SkipMarkerPillView: View {
    @MarinerStrings private var strings
    let marker: MediaMarker
    let fill: Color
    var bottomPadding: CGFloat = 150
    let onSkip: () -> Void
    @Environment(\.marinerLayout) private var layout

    private var label: String {
        marker.kind == "intro" ? strings.player.skipIntro : strings.player.skipCredits
    }

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Button(action: onSkip) {
                    HStack(spacing: 6) {
                        Text(label)
                        Image(systemName: "forward.end.fill")
                            .font(.caption)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MarinerPalette.onMedia)
                    .padding(.horizontal, MarinerSpacing.compact)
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
            .padding(.trailing, layout.density.screenMargin - 4)
            .padding(.bottom, bottomPadding)
        }
    }
}
