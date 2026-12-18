import MarinerKit
import SwiftUI

extension MarinerThemeLayout {
    var posterColumns: [GridItem] {
        let width: CGFloat = cards.usesLandscapeAspect || density == .spacious ? cards.gridMinimumWidth : 100
        return [GridItem(.adaptive(minimum: width), spacing: density.rowSpacing, alignment: .top)]
    }
}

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
                    .fixedSize(horizontal: false, vertical: true)
                if let progress = data.progress {
                    ProgressLine(value: progress)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                }
            }
            .modifier(ArtworkFrame())

            // Lazy rails measure their first cell. Reserve two lines so
            // later, longer titles keep their year on the same baseline.
            Text(data.title)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
            if let subtitle = data.subtitle {
                Text(subtitle)
                    .font(.caption)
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
    var width: CGFloat = 212
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.textSpacing) {
            RemoteImage(path: item.backdropUrl ?? item.posterUrl, client: client)
                .frame(width: width, height: width * 9.0 / 16.0)
                .overlay(alignment: .bottom) {
                    if let progress = item.progressFraction {
                        ProgressLine(value: progress)
                            .padding(MarinerSpacing.ten)
                            .background(LinearGradient(colors: [.clear, MarinerPalette.overlayScrim],
                                                        startPoint: .top, endPoint: .bottom))
                    }
                }
                .modifier(ArtworkFrame())
            Text(item.displayTitle)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
            if let subtitle = item.contextLabel {
                Text(subtitle)
                    .font(.caption)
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
    @MarinerStrings private var strings
    let label: String
    let title: String
    let subtitle: String?
    let overview: String?
    let artPath: String?
    let progress: Double?
    let client: MarinerClient
    let destination: AppRoute
    let playableID: String?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        switch layout.hero {
        case .none:
            EmptyView()
        case .simple:
            simpleCard
        case .cinema:
            CinemaStage(path: artPath, client: client) { spotlightText }
        }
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
            Label(label.uppercased(), systemImage: progress == nil ? "film" : "play.circle.fill")
                .font(.caption.weight(.semibold))
                .tracking(1.2)
                .foregroundStyle(MarinerPalette.accent)
            NavigationLink(value: destination) {
                Text(title)
                    .font(MarinerTypography.hero)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.onSurfaceVariant)
            }
            if progress == nil, let overview = overview?.trimmedNonEmpty {
                Text(overview)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let progress {
                ProgressLine(value: progress)
                    .frame(maxWidth: 460)
                    .accessibilityHidden(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(label)
                    .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
            }
            let actions = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: MarinerSpacing.sm))
                : AnyLayout(HStackLayout(spacing: MarinerSpacing.md))
            actions {
                if let playableID {
                    NavigationLink(value: AppRoute.player(playableID)) {
                        MediaActionLabel(title: strings.common.play, symbol: "play.fill")
                    }
                    .accessibilityLabel(strings.playNamed(title))
                }
                NavigationLink(value: destination) {
                    MediaActionLabel(title: strings.detail.details, symbol: "info.circle", primary: playableID == nil)
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 460)
            .padding(.top, MarinerSpacing.sm)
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
                .font(MarinerTypography.itemTitle)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(MarinerPalette.textFoam)
                .padding(.horizontal, layout.density.screenMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: layout.density.rowSpacing) {
                    ForEach(items) { item in
                        content(item)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, layout.density.screenMargin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}
