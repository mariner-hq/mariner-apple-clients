import MarinerKit
import SwiftUI

struct DonateView: View {
    @MarinerStrings private var strings
    private static let sponsorsURL = URL(string: "https://github.com/sponsors/mariner-hq")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(strings.meta.donateBody)
                    .font(.body)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = Self.sponsorsURL {
                    Link("github.com/sponsors/mariner-hq", destination: url)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MarinerPalette.accent)
                }
            }
            .padding(MarinerSpacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.meta.donateTitle)
    }
}
