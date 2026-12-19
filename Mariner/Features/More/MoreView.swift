import MarinerKit
import SwiftUI

/// The collection and playback shortcuts stay within one thumb's reach.
struct MoreView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout
    @Environment(HomeStore.self) private var home
    @Environment(ActivityStore.self) private var activity
    @Environment(\.layoutDirection) private var direction
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Destination: Identifiable {
        let id: String
        let title: String
        let systemImage: String
        let route: AppRoute
    }

    private var destinations: [Destination] {
        [
            Destination(id: "favorites", title: strings.more.favorites, systemImage: "heart.fill", route: .favorites),
            Destination(id: "collections", title: strings.more.collections, systemImage: "rectangle.stack.fill", route: .collections),
            Destination(id: "downloads", title: strings.more.downloads, systemImage: "arrow.down.circle.fill", route: .downloads),
            Destination(id: "parties", title: strings.more.parties, systemImage: "person.3.fill", route: .parties),
        ]
    }

    private var discovery: [Destination] {
        [
            Destination(id: "genres", title: strings.more.genres, systemImage: "tag.fill", route: .genres),
            Destination(id: "people", title: strings.more.people, systemImage: "person.2.fill", route: .people),
            Destination(id: "activity", title: strings.more.activity, systemImage: "bell.fill", route: .activity),
            Destination(id: "smart-playlists", title: strings.more.smartPlaylists, systemImage: "wand.and.stars", route: .smartPlaylists),
        ]
    }

    private var posters: [String] {
        guard layout.chrome.showsBackdropArtwork, case let .loaded(feed) = home.state else { return [] }
        var seen = Set<String>()
        var paths: [String] = []
        for entries in [feed.featured] + feed.recentlyAdded.map(\.recentlyAdded) {
            for entry in entries {
                if let path = entry.posterUrl?.trimmedNonEmpty, seen.insert(path).inserted {
                    paths.append(path)
                    if paths.count == 4 { return paths }
                }
            }
        }
        return paths
    }

    private var header: some View {
        let paths = posters
        let sign: CGFloat = direction == .rightToLeft ? -1 : 1
        return VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
            HStack(spacing: MarinerSpacing.sm) {
                Spacer(minLength: 0)
                PartyIndicatorView(client: client, showsSurface: true)
                ShellMenuView(showsSurface: true)
            }
            Text(strings.tabs.more)
                .font(MarinerTypography.hero)
                .fontWidth(.expanded)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(maxWidth: .infinity, minHeight: paths.isEmpty || typeSize.isAccessibilitySize ? 52 : 128, alignment: .leading)
                .background(alignment: .trailing) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: -34) {
                            ForEach(Array(paths.enumerated()), id: \.element) { index, path in
                                RemoteImage(path: path, client: client)
                                    .frame(width: 68, height: 102)
                                    .modifier(ArtworkFrame())
                                    .rotationEffect(.degrees(sign * (Double(index) * 7 - 12)))
                                    .shadow(color: MarinerPalette.overlayScrim, radius: 8, x: -sign * 6, y: 3)
                                    .offset(y: CGFloat(abs(index - 2)) * 6)
                            }
                        }
                        .padding(.vertical, MarinerSpacing.xl)
                        .padding(.trailing, MarinerSpacing.md)
                        .mask(LinearGradient(colors: [.clear, MarinerPalette.background],
                                             startPoint: .leading, endPoint: .center))
                        .accessibilityHidden(true)
                    }
                }
        }
    }

    private var information: [Destination] {
        [
            Destination(id: "about", title: strings.more.about, systemImage: "info.circle.fill", route: .about),
            Destination(id: "roadmap", title: strings.more.roadmap, systemImage: "map.fill", route: .roadmap),
            Destination(id: "donate", title: strings.more.donate, systemImage: "heart.circle.fill", route: .donate),
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
                    header

                    NavigationLink(value: AppRoute.search) {
                        Label(strings.search.placeholder, systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            .padding(.horizontal, MarinerSpacing.lg)
                            .foregroundStyle(MarinerPalette.onSurfaceVariant)
                            .background(MarinerPalette.surfaceContainerHigh, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.more.search)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), spacing: layout.density.rowSpacing)],
                              spacing: layout.density.rowSpacing) {
                        ForEach(destinations) { destination in
                            NavigationLink(value: destination.route) {
                                VStack(alignment: .leading, spacing: MarinerSpacing.xl) {
                                    Image(systemName: destination.systemImage)
                                        .font(MarinerTypography.iconTitle2)
                                        .foregroundStyle(MarinerPalette.accent)
                                        .accessibilityHidden(true)
                                    Text(destination.title)
                                        .font(MarinerTypography.bodySemibold)
                                        .multilineTextAlignment(.leading)
                                        .foregroundStyle(MarinerPalette.textFoam)
                                }
                                .padding(layout.density.cardPadding)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(alignment: .topTrailing) {
                                    Image(systemName: destination.systemImage)
                                        .resizable().scaledToFit()
                                        .frame(width: 94, height: 94)
                                        .rotationEffect(.degrees(-14))
                                        .offset(x: signOffset, y: -26)
                                        .foregroundStyle(MarinerPalette.accent.opacity(0.12))
                                        .accessibilityHidden(true)
                                }
                                .background(LinearGradient(colors: [MarinerPalette.accent.opacity(0.15), .clear],
                                                           startPoint: .topTrailing, endPoint: .bottomLeading))
                                .modifier(ArtworkFrame())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    links(discovery)
                    links(information)
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.bottom, 32)
                .marinerContentWidth()
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .marinerDestinations(client: client)
        }
    }

    private var signOffset: CGFloat { direction == .rightToLeft ? -18 : 18 }

    private func links(_ destinations: [Destination]) -> some View {
        VStack(spacing: 0) {
            ForEach(destinations) { destination in
                NavigationLink(value: destination.route) {
                    DestinationRow(
                        title: destination.title,
                        icon: destination.systemImage,
                        badgeCount: destination.route == .activity ? activity.unreadCount : 0
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel(for: destination))
            }
        }
    }

    private func accessibilityLabel(for destination: Destination) -> String {
        guard destination.route == .activity, activity.unreadCount > 0 else {
            return destination.title
        }
        return strings.activityUnreadCount(activity.unreadCount)
    }
}
