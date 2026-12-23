import MarinerKit
import SwiftUI

/// Pure featured rail heading rule matching the WebUI: once a featured entry
/// is promoted to the spotlight, the remaining rail reads "More to discover".
enum HomeRailCopy {
    static func featuredTitle(hasPromotedFeatured: Bool, strings: AppStrings) -> String {
        hasPromotedFeatured ? strings.home.moreToDiscover : strings.home.featured
    }
}

/// Wide Home rail card with separate accessible detail and Play actions,
/// mirroring the WebUI hover Play affordance on touch screens.
struct HomeWideCard: View {
    @MarinerStrings private var strings
    let item: MediaItem
    let client: MarinerClient

    private var isPlayable: Bool {
        ItemActionEligibility(item: item).canPlay
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ArtworkLink(value: AppRoute(item: item)) {
                WideCardView(item: item, client: client)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.openDetails(item.displayTitle))
            if isPlayable {
                NavigationLink(value: AppRoute.player(item.id)) {
                    Image(systemName: "play.fill")
                        .font(MarinerTypography.iconBody)
                        .foregroundStyle(MarinerPalette.onPrimary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(MarinerPalette.accent))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(MarinerSpacing.sm)
                .accessibilityLabel(strings.playNamed(item.displayTitle))
            }
        }
        .frame(width: 212, alignment: .leading)
    }
}
