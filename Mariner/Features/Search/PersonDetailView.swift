import MarinerKit
import SwiftUI

struct PersonDetailView: View {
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                creditsContent
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.top, MarinerSpacing.sm)
            .padding(.bottom, 32)
            .marinerContentWidth()
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: name)
        .task {
            async let personTask = personStore.load(personId: personId, client: client)
            async let creditsTask = credits.load(client: client)
            _ = await (personTask, creditsTask)
        }
        .onChange(of: personStore.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
        .onChange(of: credits.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            RemoteImage(
                path: personStore.person?.headshotUrl,
                client: client,
                placeholder: .initials(MediaFormatting.initials(for: name))
            )
            .frame(width: 88, height: 88)
            .clipShape(Circle())
            .overlay(Circle().stroke(MarinerPalette.outlineVariant.opacity(0.4), lineWidth: 1))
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
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var creditsContent: some View {
        Text(strings.people.creditsTitle)
            .font(MarinerTypography.sectionTitle)
            .foregroundStyle(MarinerPalette.textFoam)

        if credits.isLoading && credits.items.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = credits.errorMessage, credits.items.isEmpty {
            MarinerMessageView(
                title: strings.people.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await credits.load(client: client) } }
            )
        } else if credits.items.isEmpty {
            MarinerMessageView(
                title: strings.people.emptyTitle,
                message: strings.people.emptyMessage
            )
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: layout.cards.gridMinimumWidth), spacing: layout.density.gridSpacing, alignment: .top)],
                alignment: .leading,
                spacing: layout.density.gridSpacing
            ) {
                ForEach(credits.items) { entry in
                    NavigationLink(value: AppRoute(entry: entry)) {
                        PosterCardView(data: entry.posterCardData(in: strings), client: client)
                    }
                    .buttonStyle(.plain)
                }
            }
            if let error = credits.loadMoreError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(MarinerPalette.error)
            }
            if credits.hasMore {
                LoadMoreButton(isLoading: credits.isLoadingMore) {
                    Task { await credits.loadMore(client: client) }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, MarinerSpacing.xs)
            }
        }
    }

}
