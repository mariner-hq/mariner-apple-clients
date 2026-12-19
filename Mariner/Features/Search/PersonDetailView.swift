import MarinerKit
import SwiftUI

/// Content presentation for the person record. Populated credits keep the page
/// usable with a route-name fallback when the person lookup fails; standalone
/// loading and error states appear only when there is no usable content.
enum PersonDetailPresentation: Equatable {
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

struct PersonDetailView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @MarinerStrings private var strings
    let personId: String
    let name: String
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerLayout) private var layout
    @State private var personStore = PersonDetailStore()
    @State private var isListView = false
    @State private var showFilters = false

    init(personId: String, name: String, client: MarinerClient) {
        self.personId = personId
        self.name = name
        self.client = client
    }

    private var creditsPopulated: Bool {
        !personStore.credits.isEmpty
    }

    private var presentation: PersonDetailPresentation {
        PersonDetailPresentation(
            person: personStore.person,
            personError: personStore.errorMessage,
            creditsPopulated: creditsPopulated
        )
    }

    private var creditsPresentation: ListStatePresentation {
        ListStatePresentation(
            hasItems: creditsPopulated,
            hasLoaded: personStore.creditsHasLoaded,
            isLoading: personStore.creditsIsLoading,
            errorMessage: personStore.creditsErrorMessage
        )
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState) {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: name)
        .task(id: personId) {
            await personStore.loadPage(personId: personId, client: client)
        }
        .sheet(isPresented: $showFilters) {
            BrowseFilterSheet(filter: personStore.creditFilter) { newFilter in
                Task {
                    await personStore.setCreditFilter(newFilter, personId: personId, client: client)
                }
            }
        }
        .onChange(of: personStore.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .onChange(of: personStore.creditsAuthExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .loading:
            LoadingStateView(label: strings.common.loading)
        case let .failed(error):
            MarinerMessageView(
                title: strings.people.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await loadPage() } }
            )
        case .content:
            VStack(alignment: .leading, spacing: 20) {
                header
                if let error = personStore.errorMessage {
                    MarinerInlineErrorView(message: error) {
                        Task { await personStore.load(personId: personId, client: client) }
                    }
                } else if personStore.isLoading {
                    ProgressView(strings.common.loading)
                        .tint(MarinerPalette.accent)
                }
                creditsContent
            }
        }
    }

    @ViewBuilder
    private var header: some View {
        let stack = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.md))
            : AnyLayout(HStackLayout(alignment: .center, spacing: MarinerSpacing.lg))
        stack {
            PersonAvatarView(person: avatarPerson, client: client, size: 88)
            VStack(alignment: .leading, spacing: 4) {
                Text(personStore.person?.name ?? name)
                    .font(MarinerTypography.itemTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                if let person = personStore.person {
                    Text(strings.creditCount(person.creditCount))
                        .font(.subheadline)
                        .foregroundStyle(MarinerPalette.textMuted)
                }
            }
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
        }
    }

    private var avatarPerson: Person {
        personStore.person ?? Person(id: personId, name: name, creditCount: 0)
    }

    @ViewBuilder
    private var creditsContent: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            HStack(alignment: .firstTextBaseline) {
                Text(strings.people.creditsTitle)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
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
            Button {
                showFilters = true
            } label: {
                Image(systemName: personStore.hasCreditFilters
                      ? "line.3.horizontal.decrease.circle.fill"
                      : "line.3.horizontal.decrease.circle")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(strings.browse.filters)
            Button {
                isListView.toggle()
            } label: {
                Image(systemName: isListView ? "square.grid.2x2" : "list.bullet")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(isListView ? strings.browse.gridView : strings.browse.listView)
            sortMenu
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(BrowseSort.allCases) { option in
                Button {
                    Task {
                        await personStore.setCreditSort(option, personId: personId, client: client)
                    }
                } label: {
                    if option == personStore.creditSort {
                        Label(option.displayLabel(in: strings), systemImage: "checkmark")
                    } else {
                        Text(option.displayLabel(in: strings))
                    }
                }
            }
        } label: {
            Label(strings.browse.sort, systemImage: "arrow.up.arrow.down")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(strings.browse.sortTitles)
        .disabled(personStore.creditsIsLoading)
    }

    @ViewBuilder
    private var creditsState: some View {
        switch creditsPresentation {
        case .loading:
            LoadingStateView(label: strings.common.loading)
        case let .failed(error):
            MarinerMessageView(
                title: strings.people.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await personStore.loadCredits(personId: personId, client: client) } }
            )
        case .empty:
            if personStore.hasCreditFilters {
                MarinerMessageView(
                    title: strings.person.noMatchesTitle,
                    message: strings.person.noMatchesBody,
                    actionTitle: strings.browse.clearAll,
                    action: {
                        Task {
                            await personStore.setCreditFilter(
                                BrowseFilter(),
                                personId: personId,
                                client: client
                            )
                        }
                    }
                )
            } else {
                MarinerMessageView(
                    title: strings.person.noCreditsTitle,
                    message: strings.person.noCreditsBody
                )
            }
        case .populated:
            populatedCredits
        }
    }

    @ViewBuilder
    private var populatedCredits: some View {
        if let error = personStore.creditsErrorMessage {
            MarinerInlineErrorView(message: error) {
                Task { await personStore.loadCredits(personId: personId, client: client) }
            }
        }
        if isListView {
            LazyVStack(spacing: layout.density.rowSpacing) {
                ForEach(personStore.credits) { entry in
                    ArtworkLink(value: AppRoute(entry: entry)) {
                        PosterListRowView(data: cardData(for: entry), client: client)
                    }
                    .buttonStyle(.plain)
                }
            }
        } else {
            LazyVGrid(
                columns: layout.posterColumns(at: typeSize),
                alignment: .leading,
                spacing: layout.density.gridSpacing
            ) {
                ForEach(personStore.credits) { entry in
                    ArtworkLink(value: AppRoute(entry: entry)) {
                        PosterCardView(data: cardData(for: entry), client: client)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        if let error = personStore.creditsLoadMoreError {
            MarinerInlineErrorView(message: error) {
                Task { await personStore.loadMoreCredits(personId: personId, client: client) }
            }
        } else if personStore.creditsHasMore {
            LoadMoreButton(isLoading: personStore.creditsIsLoadingMore) {
                Task { await personStore.loadMoreCredits(personId: personId, client: client) }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, MarinerSpacing.xs)
        }
    }

    private func cardData(for entry: LibraryEntry) -> PosterCardData {
        entry.posterCardData(
            in: strings,
            subtitleOverride: entry.creditRole(forPersonId: personId)
        )
    }

    private func loadPage() async {
        await personStore.loadPage(personId: personId, client: client)
    }
}
