import MarinerKit
import SwiftUI

/// Library-scoped browse page. Resolves the requested accessible library from
/// the shared Home feed, exposes a switcher over every accessible video
/// library and delegates the listing to `MacBrowseStoreView`.
struct MacLibraryBrowseScreen: View {
    @MarinerStrings private var strings
    let libraryId: String
    let home: HomeStore
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    let onSwitchLibrary: (String) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout

    private var navigationTitle: String {
        guard case let .loaded(rawFeed) = home.state,
              let active = rawFeed.videoFeed.resolvedLibrary(id: libraryId)
        else {
            return strings.libraries.title
        }
        return active.name
    }

    var body: some View {
        Group {
            switch home.state {
            case .idle, .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.common.loading)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.libraries.couldNotLoad,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: retryHome
                    )
                }
            case let .loaded(rawFeed):
                loadedContent(rawFeed.videoFeed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(navigationTitle)
    }

    @ViewBuilder
    private func loadedContent(_ feed: HomeResponse) -> some View {
        let libraries = feed.libraries(in: nil)
        if libraries.isEmpty {
            ScrollView {
                MacLibraryMessageView(
                    title: strings.libraries.noLibrariesTitle,
                    message: strings.libraries.noLibrariesMessage
                )
            }
        } else if let active = feed.resolvedLibrary(id: libraryId) {
            VStack(alignment: .leading, spacing: 0) {
                if libraries.count > 1 {
                    MacLibrarySwitcherView(
                        libraries: libraries,
                        activeId: active.id,
                        onSelect: { library in onSwitchLibrary(library.id) }
                    )
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.top, layout.density.rowSpacing)
                    .padding(.bottom, MarinerSpacing.xs)
                    .macLibraryContentWidth()
                }
                MacBrowseStoreView(
                    surface: .library(active),
                    client: session.client,
                    session: session,
                    refreshRevision: refreshRevision,
                    onOpen: onOpen
                )
                .environment(\.macBrowseLibraries, libraries)
            }
            .id(active.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(MarinerPalette.background)
        } else {
            ScrollView {
                MacLibraryMessageView(
                    title: strings.libraries.noLibrariesTitle,
                    message: strings.libraries.noLibrariesMessage
                )
            }
        }
    }

    private func retryHome() {
        guard sessionStore.isCurrent(session.client) else { return }
        Task {
            await MacLibraryHomeFeed.refresh(
                home: home,
                sessionStore: sessionStore,
                client: session.client
            )
        }
    }
}

/// Adaptive switcher over the accessible video libraries: chips normally
/// and a native menu at accessibility text sizes so long translated names
/// stay readable.
private struct MacLibrarySwitcherView: View {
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
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(MarinerTypography.captionSemibold)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(MarinerPalette.textFoam)
            .padding(.horizontal, layout.density.cardPadding)
            .frame(
                maxWidth: .infinity,
                minHeight: max(44, layout.targets.minimumTargetHeight),
                alignment: .leading
            )
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(MarinerPalette.surfaceContainerHigh)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        MarinerPalette.outlineVariant.opacity(0.6),
                        lineWidth: layout.focus.borderWidth
                    )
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
                            .foregroundStyle(
                                selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam
                            )
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, MarinerSpacing.lg)
                            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                            .background(
                                Capsule().fill(
                                    selected
                                        ? MarinerPalette.accent
                                        : MarinerPalette.surfaceContainerHigh
                                )
                            )
                            .overlay(
                                Capsule().stroke(
                                    selected
                                        ? MarinerPalette.accent
                                        : MarinerPalette.outlineVariant.opacity(0.6),
                                    lineWidth: selected
                                        ? layout.focus.ringWidth
                                        : layout.focus.borderWidth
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
