import MarinerKit
import SwiftUI

/// View model for a portrait (or square music) card. Derived from API models,
/// never stored in server state.
struct PosterCardData: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String?
    let artPath: String?
    let aspect: CGFloat
    let progress: Double?
}

extension MediaItem {
    var posterCardData: PosterCardData {
        PosterCardData(
            id: id,
            title: displayTitle,
            subtitle: contextLabel,
            artPath: posterUrl,
            aspect: 2.0 / 3.0,
            progress: progressFraction
        )
    }
}

extension LibraryEntry {
    func posterCardData(in strings: AppStrings) -> PosterCardData {
        switch self {
        case let .movie(item):
            PosterCardData(
                id: item.id,
                title: item.displayTitle,
                subtitle: item.year.map(String.init),
                artPath: item.posterUrl,
                aspect: 2.0 / 3.0,
                progress: nil
            )
        case let .music(item):
            PosterCardData(
                id: item.id,
                title: item.displayTitle,
                subtitle: item.year.map(String.init) ?? strings.common.music,
                artPath: item.posterUrl,
                aspect: 1,
                progress: nil
            )
        case let .tv(show, _):
            PosterCardData(
                id: show.id,
                title: show.displayTitle,
                subtitle: [strings.common.tv, show.year.map(String.init)].compactMap { $0 }.joined(separator: " · "),
                artPath: show.posterUrl,
                aspect: 2.0 / 3.0,
                progress: nil
            )
        }
    }
}

/// Poster-shaped card sized by its container: rails constrain width, grids
/// let columns decide. Aspect ratios come from the entry kind unless the
/// theme's `cards` role forces landscape art.
struct PosterCardView: View {
    let data: PosterCardData
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            ZStack(alignment: .bottom) {
                RemoteImage(path: data.artPath, client: client)
                    .aspectRatio(layout.cards.aspectRatio(for: data.aspect), contentMode: .fit)
                if let progress = data.progress {
                    ProgressLine(value: progress)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
            )

            Text(data.title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MarinerPalette.textFoam)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let subtitle = data.subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        [data.title, data.subtitle].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Landscape 16:9 card for in-progress and up-next items.
struct WideCardView: View {
    let item: MediaItem
    let client: MarinerClient
    var width: CGFloat = 236
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(
                    path: item.backdropUrl ?? item.posterUrl,
                    client: client
                )
                .frame(width: width, height: width * 9.0 / 16.0)
                .clipped()

                LinearGradient(
                    colors: [.clear, MarinerPalette.surfaceContainerLowest.opacity(0.9)],
                    startPoint: .center,
                    endPoint: .bottom
                )

                Text(item.displayTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(2)
                    .padding(MarinerSpacing.ten)
            }
            .frame(width: width, height: width * 9.0 / 16.0)
            .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.small, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
            )

            if let progress = item.progressFraction {
                ProgressLine(value: progress)
                    .frame(width: width)
            }
            if let subtitle = item.contextLabel {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(1)
            }
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([item.displayTitle, item.contextLabel].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Full-width Hearth spotlight card. Cinema themes put the lead artwork
/// behind a scrim; simple themes use a solid surface with the same content.
struct SpotlightCardView: View {
    let label: String
    let title: String
    let subtitle: String?
    let overview: String?
    let artPath: String?
    let progress: Double?
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Group {
            switch layout.hero {
            case .none:
                EmptyView()
            case .simple:
                simpleCard
            case .cinema:
                cinemaCard
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var cinemaCard: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(path: artPath, client: client, contentMode: .fill)
                .frame(height: layout.hero.spotlightHeight ?? 340)
                .frame(maxWidth: .infinity)
                .clipped()

            LinearGradient(
                colors: [
                    .clear,
                    MarinerPalette.background.opacity(0.45),
                    MarinerPalette.background.opacity(0.96),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            spotlightText
                .padding(layout.density.screenMargin)
        }
        .frame(maxWidth: .infinity)
        .frame(height: layout.hero.spotlightHeight ?? 340)
        .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.45), lineWidth: 1)
        )
        .padding(.horizontal, layout.density.screenMargin)
    }

    private var simpleCard: some View {
        spotlightText
            .padding(layout.density.screenMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                    .stroke(
                        MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.65 : 0.45),
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .padding(.horizontal, layout.density.screenMargin)
    }

    private var spotlightText: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing + 2) {
            Text(label.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(1.2)
                .foregroundStyle(MarinerPalette.accent)
            Text(title)
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
            }
            if let overview = overview?.trimmedNonEmpty {
                Text(overview)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let progress {
                ProgressLine(value: progress)
                    .padding(.top, 6)
            }
        }
    }
}

/// Horizontal rail with a title. Ordering is preserved from the server feed.
struct MediaRowView<Item: Identifiable, Content: View>: View {
    let title: String
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            Text(title)
                .font(MarinerTypography.sectionTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.horizontal, layout.density.screenMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: layout.density.rowSpacing) {
                    ForEach(items) { item in
                        content(item)
                    }
                }
                .padding(.horizontal, layout.density.screenMargin)
            }
        }
    }
}
