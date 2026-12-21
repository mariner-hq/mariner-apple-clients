import MarinerKit
import SwiftUI

/// View model for a macOS poster card derived from API models, never stored
/// in server state.
struct MacLibraryPosterData: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let artPath: String?
    let aspect: CGFloat
    let progress: Double?

    var accessibilityLabel: String {
        if let subtitle = subtitle?.trimmedNonEmpty {
            return "\(title), \(subtitle)"
        }
        return title
    }
}

extension LibraryEntry {
    func macPosterData(in strings: AppStrings, locale: Locale) -> MacLibraryPosterData {
        switch self {
        case let .movie(item):
            return MacLibraryPosterData(
                id: item.id,
                title: item.displayTitle,
                subtitle: item.year.map { $0.formatted(.number.grouping(.never).locale(locale)) },
                artPath: item.posterUrl,
                aspect: 2.0 / 3.0,
                progress: item.progressFraction
            )
        case let .music(item):
            return MacLibraryPosterData(
                id: item.id,
                title: item.displayTitle,
                subtitle: item.year.map { $0.formatted(.number.grouping(.never).locale(locale)) }
                    ?? strings.common.music,
                artPath: item.posterUrl,
                aspect: 1,
                progress: item.progressFraction
            )
        case let .tv(show, _):
            let fields = [
                strings.common.tv,
                show.year.map { $0.formatted(.number.grouping(.never).locale(locale)) },
                show.listingEpisodeCount.map(strings.episodesCount),
            ].compactMap { $0 }
            let subtitle = MacMediaFormatting.metadataLine(fields, locale: locale).trimmedNonEmpty
            return MacLibraryPosterData(
                id: show.id,
                title: show.displayTitle,
                subtitle: subtitle,
                artPath: show.posterUrl,
                aspect: 2.0 / 3.0,
                progress: nil
            )
        }
    }
}

extension MediaItem {
    func macPosterData(locale: Locale) -> MacLibraryPosterData {
        MacLibraryPosterData(
            id: id,
            title: displayTitle,
            subtitle: contextLabel(locale: locale),
            artPath: posterUrl,
            aspect: 2.0 / 3.0,
            progress: progressFraction
        )
    }
}

/// Poster-shaped card sized by its grid column. Artwork fills the frame edge
/// to edge and falls back to the Port Light placeholder through MacArtwork.
struct MacLibraryPosterCard: View {
    let data: MacLibraryPosterData
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    private var artworkRendition: MacArtworkRendition {
        MacArtworkRendition.posterCard(
            isAccessibilitySize: typeSize.isAccessibilitySize,
            usesLandscapeCards: layout.cards.usesLandscapeAspect
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(MarinerPalette.surfaceContainer)
                    .aspectRatio(
                        layout.cards.aspectRatio(for: data.aspect),
                        contentMode: .fit
                    )
                    .overlay {
                        MacArtwork(
                            client: client,
                            path: data.artPath,
                            rendition: artworkRendition
                        )
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                            .stroke(
                                MarinerPalette.outlineVariant.opacity(0.35),
                                lineWidth: layout.focus.borderWidth
                            )
                    )
                if let progress = data.progress {
                    MacLibraryProgressLine(value: progress)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                }
            }
            .accessibilityHidden(true)

            Text(data.title)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
            if let subtitle = data.subtitle?.trimmedNonEmpty {
                Text(subtitle)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Accessible button wrapper so every poster card names its title when the
/// viewer reaches it with VoiceOver or Full Keyboard Access.
struct MacLibraryPosterButton: View {
    @MarinerStrings private var strings
    let data: MacLibraryPosterData
    let client: MarinerClient
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            MacLibraryPosterCard(data: data, client: client)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(data.accessibilityLabel)
        .contextMenu {
            Button(action: onOpen) {
                Label(strings.openDetails(data.title), systemImage: "info.circle")
            }
        }
    }
}

/// Adaptive poster grid shared by browse, favorites, discover rails and
/// search results.
struct MacLibraryAdaptivePosterGrid<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        LazyVGrid(
            columns: MacLibraryLayout.posterColumns(layout: layout, typeSize: typeSize),
            alignment: .leading,
            spacing: layout.density.gridSpacing
        ) {
            ForEach(items) { item in
                content(item)
                    .frame(maxWidth: 360, alignment: .topLeading)
            }
        }
    }
}
