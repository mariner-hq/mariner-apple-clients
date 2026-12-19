import MarinerKit
import SwiftUI

struct AboutView: View {
    @MarinerStrings private var strings
    private static let repositoryURL = URL(string: "https://github.com/mariner-hq/mariner")
    private static let tmdbURL = URL(string: "https://www.themoviedb.org")
    private static let tvdbURL = URL(string: "https://thetvdb.com")
    private static let tvmazeURL = URL(string: "https://www.tvmaze.com")
    private static let opensubtitlesURL = URL(string: "https://opensubtitles.com")
    private static let subdlURL = URL(string: "https://subdl.com")
    private static let musicbrainzURL = URL(string: "https://musicbrainz.org")
    private static let wikipediaURL = URL(string: "https://www.wikipedia.org")
    private static let itunesURL = URL(string: "https://www.apple.com/itunes/")
    private static let ccBySaURL = URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")

    private struct ProviderNotice: Identifiable {
        let id: String
        let title: String
        let logoAsset: String?
        let logoAlt: String?
        let notice: String
        let note: String?
        let linkLabel: String
        let url: URL?
        let showsLicenseLink: Bool
    }

    private var providers: [ProviderNotice] {
        [
            ProviderNotice(
                id: "tmdb",
                title: strings.meta.tmdbHeading,
                logoAsset: "ProviderTMDb",
                logoAlt: strings.meta.tmdbLogoAlt,
                notice: strings.meta.tmdbNotice,
                note: nil,
                linkLabel: strings.meta.tmdbLinkLabel,
                url: Self.tmdbURL,
                showsLicenseLink: false
            ),
            ProviderNotice(
                id: "tvdb",
                title: strings.meta.tvdbHeading,
                logoAsset: "ProviderTVDB",
                logoAlt: strings.meta.tvdbLogoAlt,
                notice: strings.meta.tvdbNotice,
                note: nil,
                linkLabel: strings.meta.tvdbLinkLabel,
                url: Self.tvdbURL,
                showsLicenseLink: false
            ),
            ProviderNotice(
                id: "tvmaze",
                title: strings.meta.tvmazeHeading,
                logoAsset: "ProviderTVmaze",
                logoAlt: strings.meta.tvmazeLogoAlt,
                notice: strings.meta.tvmazeNotice,
                note: nil,
                linkLabel: strings.meta.tvmazeLinkLabel,
                url: Self.tvmazeURL,
                showsLicenseLink: true
            ),
            ProviderNotice(
                id: "opensubtitles",
                title: strings.meta.opensubtitlesHeading,
                logoAsset: nil,
                logoAlt: nil,
                notice: strings.meta.opensubtitlesCreditPrefix,
                note: nil,
                linkLabel: strings.meta.opensubtitlesLinkLabel,
                url: Self.opensubtitlesURL,
                showsLicenseLink: false
            ),
            ProviderNotice(
                id: "subdl",
                title: strings.meta.subdlHeading,
                logoAsset: "ProviderSubDL",
                logoAlt: strings.meta.subdlLogoAlt,
                notice: strings.meta.subdlNotice,
                note: nil,
                linkLabel: strings.meta.subdlLinkLabel,
                url: Self.subdlURL,
                showsLicenseLink: false
            ),
            ProviderNotice(
                id: "musicbrainz",
                title: strings.meta.musicbrainzHeading,
                logoAsset: "ProviderMusicBrainz",
                logoAlt: strings.meta.musicbrainzLogoAlt,
                notice: strings.meta.musicbrainzNotice,
                note: strings.meta.musicbrainzLogoNote,
                linkLabel: strings.meta.musicbrainzLinkLabel,
                url: Self.musicbrainzURL,
                showsLicenseLink: true
            ),
            ProviderNotice(
                id: "wikipedia",
                title: strings.meta.wikipediaHeading,
                logoAsset: "ProviderWikipedia",
                logoAlt: strings.meta.wikipediaLogoAlt,
                notice: strings.meta.wikipediaNotice,
                note: strings.meta.wikipediaTrademark,
                linkLabel: strings.meta.wikipediaLinkLabel,
                url: Self.wikipediaURL,
                showsLicenseLink: false
            ),
            ProviderNotice(
                id: "itunes",
                title: strings.meta.itunesHeading,
                logoAsset: nil,
                logoAlt: nil,
                notice: strings.meta.itunesNotice,
                note: strings.meta.itunesTrademark,
                linkLabel: strings.meta.itunesLinkLabel,
                url: Self.itunesURL,
                showsLicenseLink: false
            ),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: MarinerSpacing.xl) {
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
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.meta.aboutBody)
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                licenseCard
                sourcesSection

                Text(strings.version(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            .padding(.horizontal, MarinerSpacing.xl)
            .padding(.vertical, MarinerSpacing.xl)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.meta.aboutTitle)
    }

    private var licenseCard: some View {
        DetailCardView {
            VStack(alignment: .leading, spacing: 8) {
                Text(strings.meta.licenseLabel)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.meta.licenseBody)
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = Self.repositoryURL {
                    Link(destination: url) {
                        Text("github.com/mariner-hq/mariner")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(MarinerPalette.accent)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: 44, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.md) {
            Text(strings.meta.sourcesHeading)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ForEach(providers) { provider in
                providerCard(provider)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func providerCard(_ provider: ProviderNotice) -> some View {
        DetailCardView {
            VStack(alignment: .leading, spacing: 8) {
                Text(provider.title)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                if let asset = provider.logoAsset {
                    ProviderLogoView(asset: asset, alt: provider.logoAlt ?? provider.title)
                }
                Text(provider.notice)
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = provider.note?.trimmedNonEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    if let url = provider.url {
                        externalLink(provider.linkLabel, url: url)
                    }
                    if provider.showsLicenseLink, let url = Self.ccBySaURL {
                        externalLink(strings.meta.licenseLabel, url: url)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func externalLink(_ label: String, url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MarinerPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "arrow.up.forward.square")
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.accent)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44, alignment: .leading)
        }
        .accessibilityLabel(label)
    }
}

/// Provider logo rendered from the bundled asset catalog with its localized
/// logo alt text exposed to assistive technologies.
private struct ProviderLogoView: View {
    let asset: String
    let alt: String

    var body: some View {
        Image(asset)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: 200, maxHeight: 44, alignment: .leading)
            .accessibilityLabel(alt)
            .padding(.vertical, 2)
    }
}
