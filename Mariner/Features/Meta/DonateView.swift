import MarinerKit
import SwiftUI

struct DonateView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(strings.meta.donateBody)
                    .font(.body)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                Link(
                    "github.com/sponsors/mariner-hq",
                    destination: URL(string: "https://github.com/sponsors/mariner-hq")!
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MarinerPalette.accent)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.meta.donateTitle)
    }
}
