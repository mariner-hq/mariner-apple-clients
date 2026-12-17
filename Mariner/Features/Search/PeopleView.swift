import MarinerKit
import SwiftUI

struct PeopleView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @State private var store = PeopleStore()

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, MarinerSpacing.xl)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.people.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                sortMenu
            }
        }
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    private var sortMenu: some View {
        Menu {
            Section(strings.people.title) {
                ForEach(PersonSortOption.allCases) { option in
                    Button {
                        Task { await store.setSort(option, client: client) }
                    } label: {
                        label(for: sortTitle(option), selected: store.sort == option)
                    }
                }
            }
            Section(strings.people.allRoles) {
                ForEach(PersonRoleFilter.allCases) { option in
                    Button {
                        Task { await store.setRole(option, client: client) }
                    } label: {
                        label(for: roleTitle(option), selected: store.role == option)
                    }
                }
            }
        } label: {
            Label(strings.browse.sort, systemImage: "line.3.horizontal.decrease.circle")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(strings.people.title)
        .disabled(store.isLoading)
    }

    @ViewBuilder
    private func label(for title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private func sortTitle(_ option: PersonSortOption) -> String {
        switch option {
        case .credits: strings.people.sortCredits
        case .name: strings.people.sortName
        case .recent: strings.people.sortRecent
        }
    }

    private func roleTitle(_ option: PersonRoleFilter) -> String {
        switch option {
        case .all: strings.people.allRoles
        case .actor: strings.people.actors
        case .director: strings.people.directors
        case .writer: strings.people.writers
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.people.isEmpty {
            LoadingStateView(label: strings.common.loading)
        } else if let error = store.errorMessage, store.people.isEmpty {
            MarinerMessageView(
                title: strings.people.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        } else if store.people.isEmpty {
            MarinerMessageView(
                title: strings.people.emptyTitle,
                message: strings.people.emptyMessage
            )
        } else {
            VStack(spacing: 8) {
                ForEach(store.people) { person in
                    NavigationLink(value: AppRoute.person(id: person.id, name: person.name)) {
                        PersonRowView(person: person, client: client)
                    }
                    .buttonStyle(.plain)
                }
                if let error = store.loadMoreError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(MarinerPalette.error)
                }
                if store.hasMore {
                    LoadMoreButton(isLoading: store.isLoadingMore) {
                        Task { await store.loadMore(client: client) }
                    }
                    .padding(.top, 6)
                }
            }
        }
    }
}

