import MarinerKit
import SwiftUI

/// Library-scoped and all-library section browse surface. A library page keeps
/// an adaptive switcher over accessible video libraries; a section page lists
/// every accessible library of one media type through the verified browse
/// `all` scope plus a pinned kind membership filter.
struct LibraryBrowseView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(HomeStore.self) private var home
    @Environment(\.dismiss) private var dismiss
    @State private var target: Target

    enum Target: Hashable {
        case library(id: String, name: String, type: String)
        case section(LibrarySection)
    }

    init(libraryId: String, name: String, type: String, client: MarinerClient) {
        self.client = client
        _target = State(initialValue: .library(id: libraryId, name: name, type: type))
    }

    init(section: LibrarySection, client: MarinerClient) {
        self.client = client
        _target = State(initialValue: .section(section))
    }

    private var feed: HomeResponse? {
        if case let .loaded(feed) = home.state { return feed }
        return nil
    }

    var body: some View {
        switch target {
        case let .section(section):
            sectionView(section)
        case let .library(id, name, type):
            libraryView(id: id, name: name, type: type)
        }
    }

    @ViewBuilder
    private func sectionView(_ section: LibrarySection) -> some View {
        BrowseGridView(
            scope: .all,
            title: sectionTitle(section),
            initialSort: .addedDesc,
            client: client,
            section: section,
            countStyle: section == .tv ? .shows : .items,
            showsHeader: true
        ) {
            sectionHeader
        }
    }

    @ViewBuilder
    private func libraryView(id: String, name: String, type: String) -> some View {
        let libraries = feed?.libraries(in: nil) ?? []
        let active = feed?.resolvedLibrary(id: id) ?? MediaLibrary(id: id, name: name, type: type)
        if let feed, feed.libraries(in: nil).isEmpty {
            emptyLibrariesView
        } else {
            BrowseGridView(
                scope: .library(id: active.id),
                title: active.name,
                initialSort: Self.defaultSort(for: active.type),
                client: client,
                countStyle: active.type == "tv" ? .shows : .items,
                showsHeader: !libraries.isEmpty
            ) {
                LibrarySwitcherView(
                    libraries: libraries,
                    activeId: active.id,
                    onSelect: select
                )
            }
            .id(active.id)
        }
    }

    private var emptyLibrariesView: some View {
        MarinerStateScrollView(isStandaloneState: true) {
            MarinerMessageView(
                title: strings.libraries.noLibrariesTitle,
                message: strings.libraries.noLibrariesMessage
            )
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.libraries.title)
    }

    private var sectionHeader: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Button {
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.backward")
                        .font(MarinerTypography.captionSemibold)
                        .accessibilityHidden(true)
                    Text(strings.tabs.libraries)
                        .font(MarinerTypography.subheadlineSemibold)
                }
                .foregroundStyle(MarinerPalette.accent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.tabs.libraries)
            Spacer(minLength: 0)
        }
    }

    private func select(_ library: MediaLibrary) {
        target = .library(id: library.id, name: library.name, type: library.type)
    }

    private func sectionTitle(_ section: LibrarySection) -> String {
        switch section {
        case .movie: strings.libraryTypes.movie
        case .tv: strings.libraryTypes.tv
        }
    }

    private static func defaultSort(for type: String) -> BrowseSort {
        switch type {
        case "movie", "tv", "music": .addedDesc
        default: .titleAsc
        }
    }
}

/// Adaptive library switcher: a horizontal chip rail normally and a native
/// menu at accessibility text sizes so long translated names stay readable.
private struct LibrarySwitcherView: View {
    @MarinerStrings private var strings
    let libraries: [MediaLibrary]
    let activeId: String
    let onSelect: (MediaLibrary) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout

    private var activeLibrary: MediaLibrary? {
        libraries.first { $0.id == activeId } ?? libraries.first
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            menuPicker
        } else {
            chipRail
        }
    }

    private var menuPicker: some View {
        Menu {
            ForEach(libraries) { library in
                Button {
                    onSelect(library)
                } label: {
                    if library.id == activeId {
                        Label(library.name, systemImage: "checkmark")
                    } else {
                        Text(library.name)
                    }
                }
            }
        } label: {
            HStack(spacing: MarinerSpacing.sm) {
                Image(systemName: "rectangle.stack")
                    .accessibilityHidden(true)
                Text(activeLibrary?.name ?? "")
                    .font(MarinerTypography.bodySemibold)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(MarinerTypography.captionSemibold)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(MarinerPalette.textFoam)
            .padding(.horizontal, layout.density.cardPadding)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainerHigh)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.6), lineWidth: layout.focus.borderWidth)
            )
        }
        .accessibilityLabel(strings.libraries.switcherLabel)
        .accessibilityValue(activeLibrary?.name ?? "")
    }

    private var chipRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: MarinerSpacing.sm) {
                ForEach(libraries) { library in
                    let selected = library.id == activeId
                    Button {
                        onSelect(library)
                    } label: {
                        Text(library.name)
                            .font(MarinerTypography.subheadlineSemibold)
                            .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                            .lineLimit(1)
                            .padding(.horizontal, MarinerSpacing.lg)
                            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                            .background(
                                Capsule().fill(
                                    selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                                )
                            )
                            .overlay(
                                Capsule().stroke(
                                    selected
                                        ? MarinerPalette.accent
                                        : MarinerPalette.outlineVariant.opacity(0.6),
                                    lineWidth: selected ? layout.focus.ringWidth : layout.focus.borderWidth
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityLabel(strings.libraries.switcherLabel)
    }
}
