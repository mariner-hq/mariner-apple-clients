import MarinerKit
import SwiftUI

/// Content presentation for the person record. The page gates on the person
/// lookup so a failure is retryable instead of showing a silent fallback.
enum PersonDetailPresentation: Equatable {
    case loading
    case failed(String)
    case loaded(Person)

    init(person: Person?, errorMessage: String?) {
        if let person {
            self = .loaded(person)
        } else if let errorMessage {
            self = .failed(errorMessage)
        } else {
            self = .loading
        }
    }

    var isStandaloneState: Bool {
        if case .loaded = self { return false }
        return true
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
    @State private var credits: BrowseStore

    init(personId: String, name: String, client: MarinerClient) {
        self.personId = personId
        self.name = name
        self.client = client
        _credits = State(initialValue: BrowseStore(scope: .person(id: personId), sort: .titleAsc))
    }

    private var presentation: PersonDetailPresentation {
        PersonDetailPresentation(
            person: personStore.person,
            errorMessage: personStore.errorMessage
        )
    }

    private var creditsPresentation: ListStatePresentation {
        ListStatePresentation(
            hasItems: !credits.items.isEmpty,
            hasLoaded: credits.hasLoaded,
            isLoading: credits.isLoading,
            errorMessage: credits.errorMessage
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
        .task {
            await loadPage()
        }
        .onChange(of: personStore.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .onChange(of: credits.authExpired) { _, expired in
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
        case let .loaded(person):
            VStack(alignment: .leading, spacing: 20) {
                header(person)
                if let error = personStore.errorMessage {
                    MarinerInlineErrorView(message: error) {
                        Task { await personStore.load(personId: personId, client: client) }
                    }
                }
                creditsContent
            }
        }
    }

    private func header(_ person: Person) -> some View {
        HStack(alignment: .center, spacing: 16) {
            RemoteImage(
                path: person.headshotUrl,
                client: client,
                placeholder: .initials(MediaFormatting.initials(for: person.name))
            )
            .frame(width: 88, height: 88)
            .clipShape(Circle())
            .overlay(Circle().stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1))
            VStack(alignment: .leading, spacing: 4) {
                Text(person.name)
                    .font(MarinerTypography.itemTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                Text(strings.creditCount(person.creditCount))
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.textMuted)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var creditsContent: some View {
        Text(strings.people.creditsTitle)
            .font(MarinerTypography.sectionTitle)
            .foregroundStyle(MarinerPalette.textFoam)

        switch creditsPresentation {
        case .loading:
            LoadingStateView(label: strings.common.loading)
        case let .failed(error):
            MarinerMessageView(
                title: strings.people.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await credits.load(client: client) } }
            )
        case .empty:
            MarinerMessageView(
                title: strings.people.emptyTitle,
                message: strings.people.emptyMessage
            )
        case .populated:
            populatedCredits
        }
    }

    @ViewBuilder
    private var populatedCredits: some View {
        if let error = credits.errorMessage {
            MarinerInlineErrorView(message: error) {
                Task { await credits.load(client: client) }
            }
        }
        LazyVGrid(
            columns: layout.posterColumns(at: typeSize),
            alignment: .leading,
            spacing: layout.density.gridSpacing
        ) {
            ForEach(credits.items) { entry in
                ArtworkLink(value: AppRoute(entry: entry)) {
                    PosterCardView(data: entry.posterCardData(in: strings), client: client)
                }
                .buttonStyle(.plain)
            }
        }
        if let error = credits.loadMoreError {
            MarinerInlineErrorView(message: error) {
                Task { await credits.loadMore(client: client) }
            }
        } else if credits.hasMore {
            LoadMoreButton(isLoading: credits.isLoadingMore) {
                Task { await credits.loadMore(client: client) }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, MarinerSpacing.xs)
        }
    }

    private func loadPage() async {
        async let personTask = personStore.load(personId: personId, client: client)
        async let creditsTask = credits.load(client: client)
        _ = await (personTask, creditsTask)
    }
}
