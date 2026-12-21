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
/// `PersonDetailStore` for the person record and paginated person-scoped
/// credits. Credits open items and shows through the shell callback so the
/// person route and earlier navigation history stay behind the back button.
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
    @State private var store = PersonDetailStore()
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
    }

    private var creditsPopulated: Bool {
        !store.credits.isEmpty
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
            hasLoaded: store.creditsHasLoaded,
            isLoading: store.creditsIsLoading,
            errorMessage: store.creditsErrorMessage
        )
    }

    private var rows: [MacBrowseRowModel] {
        store.credits.map { $0.macBrowseRow(in: strings, locale: locale) }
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
        .onChange(of: store.creditsAuthExpired, initial: true) { _, expired in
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
            MacDiscoverySortMenu(
                current: store.creditSort,
                options: BrowseSort.allCases,
                label: strings.browse.sortTitles,
                isDisabled: store.creditsIsLoading
            ) { option in
                applyCreditSort(option)
            }
            MacBrowseToolbarButton(
                icon: isListView ? "square.grid.2x2" : "list.bullet",
                label: isListView ? strings.browse.gridView : strings.browse.listView
            ) {
                isListView.toggle()
            }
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
            MacLibraryMessageView(
                title: strings.person.noCreditsTitle,
                message: strings.person.noCreditsBody
            )
        case .populated:
            populatedCredits
        }
    }

    @ViewBuilder
    private var populatedCredits: some View {
        if let errorMessage = store.creditsErrorMessage {
            MacLibraryInlineErrorView(message: errorMessage, retry: reloadCredits)
        }
        MacBrowseResultsView(
            rows: rows,
            isListView: isListView,
            client: session.client,
            onOpen: onOpen
        )
        if let loadMoreError = store.creditsLoadMoreError {
            MacLibraryInlineErrorView(message: loadMoreError, retry: loadMoreCredits)
        } else if store.creditsHasMore {
            MacLibraryLoadMoreButton(isLoading: store.creditsIsLoadingMore, action: loadMoreCredits)
                .frame(maxWidth: .infinity)
                .padding(.top, MarinerSpacing.xs)
        }
    }

    private func loadPage() async {
        await MacDiscoverySession.ifCurrent(session, in: sessionStore) {
            await store.loadPage(personId: personId, client: session.client)
        }
    }

    private func reloadPage() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.loadPage(personId: personId, client: session.client)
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
            await store.loadCredits(personId: personId, client: session.client)
        }
    }

    private func loadMoreCredits() {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.loadMoreCredits(personId: personId, client: session.client)
        }
    }

    private func applyCreditSort(_ option: BrowseSort) {
        guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
        Task {
            guard MacDiscoverySession.isCurrent(session, in: sessionStore) else { return }
            await store.setCreditSort(option, personId: personId, client: session.client)
        }
    }
}
