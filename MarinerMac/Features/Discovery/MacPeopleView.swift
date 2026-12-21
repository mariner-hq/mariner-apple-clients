import MarinerKit
import SwiftUI

/// People destination in the full-navigation macOS shell. Uses the shared
/// paginated `PeopleStore` with multi-role filter chips, the three verified
/// person sorts, grid/list toggle, paging retry and session-fenced errors.
/// Rows push person detail through the homogeneous `MacMediaTarget` path.
struct MacPeopleView: View {
    @MarinerStrings private var strings
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var store = PeopleStore()
    @State private var isListView = false

    init(session: SessionStore.Session, refreshRevision: UInt64) {
        self.session = session
        self.refreshRevision = refreshRevision
    }

    private var presentation: MacLibraryListPresentation {
        MacLibraryListPresentation(
            hasItems: !store.people.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            roleFilterBar
            ScrollView {
                content
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.top, MarinerSpacing.xs)
                    .padding(.bottom, layout.density.rowSpacing)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .macLibraryContentWidth()
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(strings.people.title)
        .macPrimaryToolbar {
            if MacToolbarLayoutPolicy.reversesOrder(layoutDirection: layoutDirection) {
                viewToggleButton
                sortMenuButton
            } else {
                sortMenuButton
                viewToggleButton
            }
        }
        .task {
            await load()
        }
        .onChange(of: refreshRevision) { _, _ in
            reload()
        }
        .onChange(of: store.authExpired, initial: true) { _, expired in
            if expired {
                MacDiscoverySession.handleExpiry(for: session, in: sessionStore)
            }
        }
    }

    private var sortMenuButton: some View {
        MacPersonSortMenu(
            sort: store.sort,
            isDisabled: store.isLoading && !store.hasLoaded
        ) { option in
            applySort(option)
        }
    }

    private var viewToggleButton: some View {
        MacBrowseToolbarButton(
            icon: isListView ? "square.grid.2x2" : "list.bullet",
            label: isListView ? strings.browse.gridView : strings.browse.listView
        ) {
            isListView.toggle()
        }
    }

    /// Multi-select role chips stay mounted while the directory reloads so a
    /// filter can be toggled off without waiting for the current page.
    private var roleFilterBar: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.people.roleFilter)
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
                MacBrowseChoiceChip(
                    title: strings.people.allRoles,
                    selected: store.roles.isEmpty
                ) {
                    clearRoles()
                }
                ForEach(PersonRole.allCases) { role in
                    MacBrowseChoiceChip(
                        title: roleTitle(role),
                        selected: store.roles.contains(role)
                    ) {
                        toggleRole(role)
                    }
                }
            }
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, MarinerSpacing.md)
        .padding(.bottom, MarinerSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .macLibraryContentWidth()
    }

    private func roleTitle(_ role: PersonRole) -> String {
        switch role {
        case .actor: strings.people.actors
        case .director: strings.people.directors
        case .writer: strings.people.writers
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .loading:
            MacLibraryLoadingView(label: strings.common.loading)
        case let .failed(message):
            MacLibraryMessageView(
                title: strings.people.couldNotLoad,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: reload
            )
        case .empty:
            if store.isFiltered {
                MacLibraryMessageView(
                    title: strings.people.noMatchesTitle,
                    message: strings.people.noMatchesBody,
                    actionTitle: strings.browse.clearAll,
                    action: clearRoles
                )
            } else {
                MacLibraryMessageView(
                    title: strings.people.emptyTitle,
                    message: strings.people.emptyMessage
                )
            }
        case .populated:
            populatedContent
        }
    }

    @ViewBuilder
    private var populatedContent: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            HStack(spacing: MarinerSpacing.sm) {
                Text(strings.peopleCount(store.total))
                    .font(MarinerTypography.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if store.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                        .accessibilityLabel(strings.common.loading)
                }
            }

            if let errorMessage = store.errorMessage {
                MacLibraryInlineErrorView(message: errorMessage, retry: reload)
            }

            if isListView {
                LazyVStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    ForEach(store.people) { person in
                        personLink(person) {
                            MacPersonListRow(person: person, client: session.client)
                        }
                    }
                }
            } else {
                LazyVGrid(
                    columns: MacDiscoveryLayout.personColumns(layout: layout, typeSize: typeSize),
                    alignment: .leading,
                    spacing: layout.density.gridSpacing
                ) {
                    ForEach(store.people) { person in
                        personLink(person) {
                            MacPersonGridCard(person: person, client: session.client)
                        }
                        .frame(maxWidth: 360, alignment: .topLeading)
                    }
                }
            }

            if let loadMoreError = store.loadMoreError {
                MacLibraryInlineErrorView(message: loadMoreError, retry: loadMore)
            } else if store.hasMore {
                MacLibraryLoadMoreButton(isLoading: store.isLoadingMore, action: loadMore)
                    .frame(maxWidth: .infinity)
                    .padding(.top, MarinerSpacing.xs)
            }
        }
    }

    private func personLink<Label: View>(
        _ person: Person,
        @ViewBuilder label: @escaping () -> Label
    ) -> some View {
        MacLibraryFocusableNavigationLink(
            value: MacMediaTarget.person(id: person.id, name: person.name),
            accessibilityLabel: "\(person.name), \(strings.creditCount(person.creditCount))"
        ) {
            label()
        }
    }

    private func load() async {
        await MacDiscoverySession.ifCurrent(session, in: sessionStore) {
            await store.load(client: session.client)
        }
    }

    private func reload() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.load(client: session.client)
        }
    }

    private func loadMore() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.loadMore(client: session.client)
        }
    }

    private func applySort(_ option: PersonSortOption) {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.setSort(option, client: session.client)
        }
    }

    private func toggleRole(_ role: PersonRole) {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.toggleRole(role, client: session.client)
        }
    }

    private func clearRoles() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.setRoles([], client: session.client)
        }
    }
}
