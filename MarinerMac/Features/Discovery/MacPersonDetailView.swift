import MarinerKit
import SwiftUI

/// Content presentation for a person record. Populated credits keep the page
/// usable with the route-name fallback when the person lookup fails;
/// standalone loading and error states appear only when there is no usable
/// content.
enum MacPersonDetailPresentation: Equatable {
    case loading
    case failed(String)
    case content(Person?)

    init(person: Person?, personError: String?, creditsPopulated: Bool) {
        if let person {
            self = .content(person)
        } else if creditsPopulated {
            self = .content(nil)
        } else if let personError {
            self = .failed(personError)
        } else {
            self = .loading
        }
    }

    var isStandaloneState: Bool {
        switch self {
        case .loading, .failed: true
        case .content: false
        }
    }
}

/// Person detail in the full-navigation macOS shell. Uses the shared
/// `PersonDetailStore` for the person record and a shared `BrowseStore` for
/// paginated person-scoped credits with recursive filters and compound sorts.
/// Credits open items and shows through the shell callback so the person route
/// and earlier navigation history stay behind the back button.
struct MacPersonDetailView: View {
    @MarinerStrings private var strings
    let personId: String
    let name: String
    let session: SessionStore.Session
    let refreshRevision: UInt64
    let onOpen: (MacMediaTarget) -> Void
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.marinerLayout) private var layout
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.macBrowseLibraries) private var environmentLibraries
    @State private var store = PersonDetailStore()
    @State private var credits: BrowseStore
    @State private var filterState = MacBrowseFilterSortState(defaultSort: .titleAsc)
    @State private var isListView = false

    init(
        personId: String,
        name: String,
        session: SessionStore.Session,
        refreshRevision: UInt64,
        onOpen: @escaping (MacMediaTarget) -> Void
    ) {
        self.personId = personId
        self.name = name
        self.session = session
        self.refreshRevision = refreshRevision
        self.onOpen = onOpen
        _credits = State(initialValue: BrowseStore(
            scope: .person(id: personId),
            sort: .titleAsc
        ))
    }

    private var creditsPopulated: Bool {
        !credits.items.isEmpty
    }

    private var presentation: MacPersonDetailPresentation {
        MacPersonDetailPresentation(
            person: store.person,
            personError: store.errorMessage,
            creditsPopulated: creditsPopulated
        )
    }

    private var creditsPresentation: MacLibraryListPresentation {
        MacLibraryListPresentation(
            hasItems: creditsPopulated,
            hasLoaded: credits.hasLoaded,
            isLoading: credits.isLoading,
            errorMessage: credits.errorMessage
        )
    }

    private var rows: [MacBrowseRowModel] {
        credits.items.map { $0.macBrowseRow(in: strings, locale: locale) }
    }

    private var chipLookups: SmartPlaylistLookupNames {
        filterState.chipLookups(strings: strings, libraries: environmentLibraries)
    }

    private var avatarPerson: Person {
        store.person ?? Person(id: personId, name: name, creditCount: 0)
    }

    var body: some View {
        Group {
            switch presentation {
            case .loading:
                ScrollView {
                    MacLibraryLoadingView(label: strings.common.loading)
                }
            case let .failed(message):
                ScrollView {
                    MacLibraryMessageView(
                        title: strings.people.couldNotLoad,
                        message: message,
                        actionTitle: strings.common.tryAgain,
                        action: reloadPage
                    )
                }
            case .content:
                MacLibraryDetailScroll {
                    detailContent
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MarinerPalette.background)
        .navigationTitle(store.person?.name ?? name)
        .macBrowseFilterSort(
            state: filterState,
            store: credits,
            client: session.client,
            libraries: environmentLibraries
        )
        .task(id: personId) {
            await loadPage()
        }
        .onChange(of: refreshRevision) { _, _ in
            reloadPage()
        }
        .onChange(of: store.authExpired, initial: true) { _, expired in
            if expired {
                MacDiscoverySession.handleExpiry(for: session, in: sessionStore)
            }
        }
        .onChange(of: credits.authExpired, initial: true) { _, expired in
            if expired {
                MacDiscoverySession.handleExpiry(for: session, in: sessionStore)
            }
        }
    }

    private var detailContent: some View {
        VStack(alignment: .leading, spacing: layout.density.detailSpacing) {
            header
            if let errorMessage = store.errorMessage {
                MacLibraryInlineErrorView(message: errorMessage, retry: reloadPerson)
            } else if store.isLoading {
                ProgressView(strings.common.loading)
                    .tint(MarinerPalette.accent)
            }
            creditsSection
        }
    }

    private var header: some View {
        let stack = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.lg))
        return stack {
            MacPersonAvatar(person: avatarPerson, client: session.client, size: 88)
            VStack(alignment: .leading, spacing: 4) {
                Text(store.person?.name ?? name)
                    .font(MarinerTypography.itemTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let person = store.person {
                    Text(strings.creditCount(person.creditCount))
                        .font(MarinerTypography.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
        }
    }

    private var creditsSection: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: MarinerSpacing.sm) {
                Text(strings.people.creditsTitle)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            creditsToolbar
            creditsState
        }
    }

    private var creditsToolbar: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Spacer(minLength: 0)
            MacBrowseToolbarButton(
                icon: isListView ? "square.grid.2x2" : "list.bullet",
                label: isListView ? strings.browse.gridView : strings.browse.listView
            ) {
                isListView.toggle()
            }
            MacBrowseFilterSortToolbarButtons(state: filterState, store: credits)
        }
    }

    @ViewBuilder
    private var creditsState: some View {
        switch creditsPresentation {
        case .loading:
            MacLibraryLoadingView(label: strings.common.loading)
        case let .failed(message):
            MacLibraryMessageView(
                title: strings.people.couldNotLoad,
                message: message,
                actionTitle: strings.common.tryAgain,
                action: reloadCredits
            )
        case .empty:
            if filterState.hasActiveFilter {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    activeFilterChips
                    MacLibraryMessageView(
                        title: strings.browse.noMatchesTitle,
                        message: strings.browse.noMatchesBody
                    )
                }
            } else {
                MacLibraryMessageView(
                    title: strings.person.noCreditsTitle,
                    message: strings.person.noCreditsBody
                )
            }
        case .populated:
            populatedCredits
        }
    }

    private var activeFilterChips: some View {
        MacBrowseActiveFilterChips(
            draft: filterState.activeFilter,
            lookups: chipLookups,
            hidesKind: filterState.hidesKind,
            onRemove: { id in
                filterState.removeFilterChip(
                    id,
                    store: credits,
                    client: session.client,
                    sessionStore: sessionStore
                )
            },
            onClear: {
                filterState.clearFilter(
                    store: credits,
                    client: session.client,
                    sessionStore: sessionStore
                )
            }
        )
    }

    @ViewBuilder
    private var populatedCredits: some View {
        if filterState.hasActiveFilter {
            activeFilterChips
        }
        if let errorMessage = credits.errorMessage {
            MacLibraryInlineErrorView(message: errorMessage, retry: reloadCredits)
        }
        MacBrowseResultsView(
            rows: rows,
            isListView: isListView,
            client: session.client,
            onOpen: onOpen
        )
        if let loadMoreError = credits.loadMoreError {
            MacLibraryInlineErrorView(message: loadMoreError, retry: loadMoreCredits)
        } else if credits.hasMore {
            MacLibraryLoadMoreButton(isLoading: credits.isLoadingMore, action: loadMoreCredits)
                .frame(maxWidth: .infinity)
                .padding(.top, MarinerSpacing.xs)
        }
    }

    private func loadPage() async {
        await MacDiscoverySession.ifCurrent(session, in: sessionStore) {
            async let personLoad: Void = store.load(
                personId: personId,
                client: session.client
            )
            async let creditsLoad: Void = credits.load(client: session.client)
            _ = await (personLoad, creditsLoad)
        }
    }

    private func reloadPage() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            async let personLoad: Void = store.load(
                personId: personId,
                client: session.client
            )
            async let creditsLoad: Void = credits.load(client: session.client)
            _ = await (personLoad, creditsLoad)
        }
    }

    private func reloadPerson() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.load(personId: personId, client: session.client)
        }
    }

    private func reloadCredits() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await credits.load(client: session.client)
        }
    }

    private func loadMoreCredits() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await credits.loadMore(client: session.client)
        }
    }
}
