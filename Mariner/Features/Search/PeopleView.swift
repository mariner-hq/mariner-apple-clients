import MarinerKit
import SwiftUI

struct PeopleView: View {
    @MarinerStrings private var strings
    let client: MarinerClient
    @Environment(SessionStore.self) private var session
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout
    @State private var store = PeopleStore()
    @State private var isListView = false

    private var presentation: ListStatePresentation {
        ListStatePresentation(
            hasItems: !store.people.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            roleFilterBar
            MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState) {
                content
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.top, MarinerSpacing.xs)
                    .padding(.bottom, 32)
                    .marinerContentWidth()
            }
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: strings.people.title)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                sortMenu
                viewToggle
            }
        }
        .task { await store.load(client: client) }
        .onChange(of: store.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    /// Multi-select role chips stay mounted while the directory reloads so a
    /// filter can be toggled off without waiting for the current page.
    private var roleFilterBar: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(strings.people.roleFilter)
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: MarinerSpacing.sm) {
                roleChip(strings.people.allRoles, selected: store.roles.isEmpty) {
                    Task { await store.setRoles([], client: client) }
                }
                ForEach(PersonRole.allCases) { role in
                    roleChip(roleTitle(role), selected: store.roles.contains(role)) {
                        Task { await store.toggleRole(role, client: client) }
                    }
                }
            }
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, MarinerSpacing.sm)
        .padding(.bottom, MarinerSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .marinerContentWidth()
    }

    private func roleChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, MarinerSpacing.md)
                .frame(minHeight: 44)
                .background(
                    Capsule().fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainer)
                )
                .overlay(
                    Capsule().stroke(
                        selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.6),
                        lineWidth: layout.focus.borderWidth
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var sortMenu: some View {
        Menu {
            ForEach(PersonSortOption.allCases) { option in
                Button {
                    Task { await store.setSort(option, client: client) }
                } label: {
                    label(for: sortTitle(option), selected: store.sort == option)
                }
            }
        } label: {
            Label(strings.browse.sort, systemImage: "arrow.up.arrow.down")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(strings.browse.sort)
        .disabled(store.isLoading)
    }

    private var viewToggle: some View {
        Button {
            isListView.toggle()
        } label: {
            Image(systemName: isListView ? "square.grid.2x2" : "list.bullet")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(isListView ? strings.browse.gridView : strings.browse.listView)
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
            LoadingStateView(label: strings.common.loading)
        case let .failed(error):
            MarinerMessageView(
                title: strings.people.couldNotLoad,
                message: error,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        case .empty:
            if store.isFiltered {
                MarinerMessageView(
                    title: strings.people.noMatchesTitle,
                    message: strings.people.noMatchesBody,
                    actionTitle: strings.browse.clearAll,
                    action: { Task { await store.setRoles([], client: client) } }
                )
            } else {
                MarinerMessageView(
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
            HStack {
                Text(strings.peopleCount(store.total))
                    .font(.caption)
                    .foregroundStyle(MarinerPalette.textMuted)
                Spacer()
                if store.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                }
            }

            if let error = store.errorMessage {
                MarinerInlineErrorView(message: error) {
                    Task { await store.load(client: client) }
                }
            }

            if isListView {
                LazyVStack(spacing: layout.density.rowSpacing) {
                    ForEach(store.people) { person in
                        NavigationLink(value: AppRoute.person(id: person.id, name: person.name)) {
                            PersonListRowView(person: person, client: client)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                LazyVGrid(
                    columns: layout.personColumns(at: typeSize),
                    alignment: .leading,
                    spacing: layout.density.gridSpacing
                ) {
                    ForEach(store.people) { person in
                        NavigationLink(value: AppRoute.person(id: person.id, name: person.name)) {
                            PersonGridCardView(person: person, client: client)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let error = store.loadMoreError {
                MarinerInlineErrorView(message: error) {
                    Task { await store.loadMore(client: client) }
                }
            } else if store.hasMore {
                LoadMoreButton(isLoading: store.isLoadingMore) {
                    Task { await store.loadMore(client: client) }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
            }
        }
    }
}
