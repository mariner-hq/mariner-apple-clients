import MarinerKit
import SwiftUI

struct RoadmapView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(strings.meta.roadmapBody)
                    .font(.body)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                Link(
                    "mariner-docs / roadmap",
                    destination: URL(string: "https://github.com/mariner-hq/mariner-docs/blob/main/docs/roadmap.md")!
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MarinerPalette.accent)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.meta.roadmapTitle)
    }
}
