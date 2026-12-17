import MarinerKit
import SwiftUI

/// Discovery hub appended to the tab bar. New viewer destinations live here
/// until the shell grows a richer overflow menu.
struct MoreView: View {
    @MarinerStrings private var strings
    let client: MarinerClient

    private struct Destination: Identifiable {
        let id: String
        let title: String
        let systemImage: String
        let route: AppRoute
    }

    private var destinations: [Destination] {
        [
            Destination(id: "search", title: strings.more.search, systemImage: "magnifyingglass", route: .search),
            Destination(id: "genres", title: strings.more.genres, systemImage: "tag.fill", route: .genres),
            Destination(id: "people", title: strings.more.people, systemImage: "person.2.fill", route: .people),
            Destination(id: "favorites", title: strings.more.favorites, systemImage: "heart.fill", route: .favorites),
            Destination(id: "collections", title: strings.more.collections, systemImage: "rectangle.stack.fill", route: .collections),
            Destination(id: "downloads", title: strings.more.downloads, systemImage: "arrow.down.circle.fill", route: .downloads),
            Destination(id: "parties", title: strings.more.parties, systemImage: "person.3.fill", route: .parties),
            Destination(id: "activity", title: strings.more.activity, systemImage: "bell.fill", route: .activity),
            Destination(id: "smart-playlists", title: strings.more.smartPlaylists, systemImage: "wand.and.stars", route: .smartPlaylists),
            Destination(id: "about", title: strings.more.about, systemImage: "info.circle.fill", route: .about),
            Destination(id: "roadmap", title: strings.more.roadmap, systemImage: "map.fill", route: .roadmap),
            Destination(id: "donate", title: strings.more.donate, systemImage: "heart.circle.fill", route: .donate),
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(strings.tabs.more)
                        .font(MarinerTypography.screenTitle)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .padding(.top, MarinerSpacing.xs)

                    LazyVStack(spacing: 10) {
                        ForEach(destinations) { destination in
                            NavigationLink(value: destination.route) {
                                HStack(spacing: 14) {
                                    Image(systemName: destination.systemImage)
                                        .font(MarinerTypography.heading)
                                        .foregroundStyle(MarinerPalette.accent)
                                        .frame(width: 42, height: 42)
                                        .background(
                                            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                                                .fill(MarinerPalette.accent.opacity(0.12))
                                        )
                                        .accessibilityHidden(true)
                                    Text(destination.title)
                                        .font(MarinerTypography.bodySemibold)
                                        .foregroundStyle(MarinerPalette.textFoam)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(MarinerPalette.textMuted)
                                        .accessibilityHidden(true)
                                }
                                .padding(MarinerSpacing.compact)
                                .background(
                                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                        .fill(MarinerPalette.surfaceContainer)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                                )
                                .accessibilityElement(children: .combine)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .marinerScreenBackground()
            .toolbar(.hidden, for: .navigationBar)
            .marinerDestinations(client: client)
        }
    }
}
