import MarinerKit
import SwiftUI

/// Discovery hub appended to the tab bar. New viewer destinations live here
/// until the shell grows a richer overflow menu.
struct MoreView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    private struct Destination: Identifiable {
        let id: String
        let title: String
        let systemImage: String
        let route: AppRoute
    }

    private var destinations: [Destination] {
        [
            Destination(id: "genres", title: strings.more.genres, systemImage: "tag.fill", route: .genres),
            Destination(id: "people", title: strings.more.people, systemImage: "person.2.fill", route: .people),
            Destination(id: "favorites", title: strings.more.favorites, systemImage: "heart.fill", route: .favorites),
            Destination(id: "collections", title: strings.more.collections, systemImage: "rectangle.stack.fill", route: .collections),
            Destination(id: "downloads", title: strings.more.downloads, systemImage: "arrow.down.circle.fill", route: .downloads),
            Destination(id: "parties", title: strings.more.parties, systemImage: "person.3.fill", route: .parties),
            Destination(id: "activity", title: strings.more.activity, systemImage: "bell.fill", route: .activity),
            Destination(id: "smart-playlists", title: strings.more.smartPlaylists, systemImage: "wand.and.stars", route: .smartPlaylists),
        ]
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
                    Text(strings.tabs.more)
                        .font(MarinerTypography.hero)
                        .accessibilityAddTraits(.isHeader)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .padding(.top, MarinerSpacing.xs)

                    NavigationLink(value: AppRoute.search) {
                        Label(strings.search.placeholder, systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            .padding(.horizontal, MarinerSpacing.lg)
                            .foregroundStyle(MarinerPalette.onSurfaceVariant)
                            .background(MarinerPalette.surfaceContainerHigh, in: Capsule())
                    }
                    .buttonStyle(.plain)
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
                                .background(LinearGradient(colors: [MarinerPalette.accent.opacity(0.1), .clear],
                                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                                .modifier(ArtworkFrame())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    VStack(spacing: 0) {
                        ForEach(information) { destination in
                            NavigationLink(value: destination.route) {
                                DestinationRow(title: destination.title, icon: destination.systemImage)
                            }
                            .buttonStyle(.plain)
                        }
                    }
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
}
