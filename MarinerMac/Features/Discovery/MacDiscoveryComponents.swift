import MarinerKit
import SwiftUI

/// Adaptive grid metrics for the discovery directories. Accessibility text
/// sizes collapse to one flexible column so names and counts wrap without
/// clipping; the theme density controls the standard column width.
enum MacDiscoveryLayout {
    static func genreColumns(
        layout: MarinerThemeLayout,
        typeSize: DynamicTypeSize
    ) -> [GridItem] {
        if typeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: layout.density.gridSpacing, alignment: .top)]
        }
        let minimum: CGFloat = layout.density == .spacious ? 320 : 240
        return [
            GridItem(
                .adaptive(minimum: minimum),
                spacing: layout.density.gridSpacing,
                alignment: .top
            ),
        ]
    }

    static func personColumns(
        layout: MarinerThemeLayout,
        typeSize: DynamicTypeSize
    ) -> [GridItem] {
        if typeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: layout.density.gridSpacing, alignment: .top)]
        }
        let minimum: CGFloat = layout.density == .spacious ? 240 : 190
        return [
            GridItem(
                .adaptive(minimum: minimum),
                spacing: layout.density.gridSpacing,
                alignment: .top
            ),
        ]
    }
}

/// Landscape genre card with representative artwork, a bottom scrim and the
/// Port Light placeholder when the server has no image. Callers wrap it in a
/// focusable navigation link that pushes the genre route.
struct MacGenreCard: View {
    @MarinerStrings private var strings
    let genre: Genre
    let title: String
    let client: MarinerClient
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    private var aspect: CGFloat {
        typeSize.isAccessibilitySize ? 4.0 / 3.0 : 16.0 / 9.0
    }

    private var countLabel: String {
        strings.titlesCount(genre.itemCount)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle()
                .fill(MarinerPalette.surfaceContainer)
                .aspectRatio(aspect, contentMode: .fit)
                .overlay {
                    MacArtwork(client: client, path: genre.imageUrl)
                }
                .clipped()
            LinearGradient(
                colors: [.clear, MarinerPalette.overlayScrim.opacity(0.88)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(MarinerTypography.heading)
                    .foregroundStyle(MarinerPalette.onMedia)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(countLabel)
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.onMedia.opacity(0.78))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(layout.density.cardPadding)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(
                        layout.chrome.usesSolidChrome ? 0.65 : 0.35
                    ),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(countLabel)")
    }
}

/// Circular person portrait with the shipped initials fallback when the
/// server has no headshot. Missing or failed headshot bytes fall through
/// `MacArtwork` to the Port Light placeholder.
struct MacPersonAvatar: View {
    let person: Person
    let client: MarinerClient
    var size: CGFloat = 56

    private var headshotPath: String? {
        person.headshotUrl?.trimmedNonEmpty
    }

    var body: some View {
        Group {
            if headshotPath == nil {
                Text(MediaFormatting.initials(for: person.name))
                    .font(
                        size >= 72
                            ? MarinerTypography.itemTitleSemibold
                            : MarinerTypography.footnoteSemibold
                    )
                    .foregroundStyle(MarinerPalette.onPrimary)
                    .frame(width: size, height: size)
                    .background(Circle().fill(MarinerPalette.accent))
            } else {
                Circle()
                    .fill(MarinerPalette.surfaceContainerHigh)
                    .overlay {
                        MacArtwork(client: client, path: headshotPath)
                    }
                    .clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
        .overlay(
            Circle().stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1)
        )
        .accessibilityHidden(true)
    }
}

/// Adaptive directory card: vertical portrait card at standard sizes and a
/// leading horizontal row at accessibility text sizes.
struct MacPersonGridCard: View {
    @MarinerStrings private var strings
    let person: Person
    let client: MarinerClient
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    private var accessibilityLabel: String {
        "\(person.name), \(strings.creditCount(person.creditCount))"
    }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                horizontal
            } else {
                vertical
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.large, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(
                        layout.chrome.usesSolidChrome ? 0.65 : 0.35
                    ),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var vertical: some View {
        VStack(spacing: MarinerSpacing.md) {
            MacPersonAvatar(person: person, client: client, size: 88)
            Text(person.name)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(strings.creditCount(person.creditCount))
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var horizontal: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.md) {
            MacPersonAvatar(person: person, client: client, size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.creditCount(person.creditCount))
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Compact people directory row shared by list mode and accessibility layouts.
struct MacPersonListRow: View {
    @MarinerStrings private var strings
    let person: Person
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    private var accessibilityLabel: String {
        "\(person.name), \(strings.creditCount(person.creditCount))"
    }

    var body: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.md) {
            MacPersonAvatar(person: person, client: client, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.creditCount(person.creditCount))
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(layout.density.cardPadding)
        .frame(
            maxWidth: .infinity,
            minHeight: max(44, layout.targets.minimumTargetHeight),
            alignment: .leading
        )
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(
                        layout.chrome.usesSolidChrome ? 0.65 : 0.35
                    ),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Native sort menu for the people directory using the three verified person
/// sort options and their localized labels.
struct MacPersonSortMenu: View {
    @MarinerStrings private var strings
    let sort: PersonSortOption
    let isDisabled: Bool
    let onSelect: (PersonSortOption) -> Void
    @Environment(\.marinerLayout) private var layout

    nonisolated static func title(_ option: PersonSortOption, in strings: AppStrings) -> String {
        switch option {
        case .credits: strings.people.sortCredits
        case .name: strings.people.sortName
        case .recent: strings.people.sortRecent
        }
    }

    var body: some View {
        Menu {
            ForEach(PersonSortOption.allCases) { option in
                Button {
                    onSelect(option)
                } label: {
                    if option == sort {
                        Label(Self.title(option, in: strings), systemImage: "checkmark")
                    } else {
                        Text(Self.title(option, in: strings))
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(
                    minWidth: 44,
                    minHeight: max(44, layout.targets.minimumTargetHeight)
                )
                .contentShape(Rectangle())
        }
        .accessibilityLabel(strings.browse.sort)
        .accessibilityValue(Self.title(sort, in: strings))
        .help(strings.browse.sort)
        .disabled(isDisabled)
    }
}

/// Native sort menu for genre and person-credit listings. Every option uses
/// the shared localized sort preset labels with the same field/direction
/// fallback as the browse surfaces.
struct MacDiscoverySortMenu: View {
    @MarinerStrings private var strings
    let current: BrowseSort
    let options: [BrowseSort]
    let label: String
    let isDisabled: Bool
    let onSelect: (BrowseSort) -> Void
    @Environment(\.marinerLayout) private var layout

    private var currentTitle: String {
        MacLibrarySortPresets.title(for: current, in: strings)
    }

    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    onSelect(option)
                } label: {
                    let title = MacLibrarySortPresets.title(for: option, in: strings)
                    if option == current {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(
                    minWidth: 44,
                    minHeight: max(44, layout.targets.minimumTargetHeight)
                )
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityValue(currentTitle)
        .help(label)
        .disabled(isDisabled)
    }
}
