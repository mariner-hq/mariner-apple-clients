import MarinerKit
import SwiftUI

struct AboutView: View {
    @MarinerStrings private var strings
    private static let repositoryURL = URL(string: "https://github.com/mariner-hq/mariner")

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image("PortLight")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 84, height: 84)
                Text("Mariner")
                    .font(MarinerTypography.screenTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                Text(strings.login.tagline)
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.center)
                DetailCardView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(strings.meta.creditsTitle)
                            .font(.headline)
                            .foregroundStyle(MarinerPalette.textFoam)
                        Text(strings.meta.creditsBody)
                            .font(.subheadline)
                            .foregroundStyle(MarinerPalette.onSurfaceVariant)
                            .fixedSize(horizontal: false, vertical: true)
                        if let url = Self.repositoryURL {
                            Link("github.com/mariner-hq/mariner", destination: url)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(MarinerPalette.accent)
                        }
                    }
                }
                Text(strings.version(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .padding(MarinerSpacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.meta.aboutTitle)
    }
}
