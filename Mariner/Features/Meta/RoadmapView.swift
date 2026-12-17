import MarinerKit
import SwiftUI

struct RoadmapView: View {
    @MarinerStrings private var strings
    private static let roadmapURL = URL(string: "https://github.com/mariner-hq/mariner-docs/blob/main/docs/roadmap.md")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(strings.meta.roadmapBody)
                    .font(.body)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = Self.roadmapURL {
                    Link("mariner-docs / roadmap", destination: url)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.accent)
                }
            }
            .padding(MarinerSpacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.meta.roadmapTitle)
    }
}
