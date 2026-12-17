import MarinerKit
import SwiftUI

/// Reusable entry grid backed by `POST /api/v1/browse`, with sort control and
/// cursor/offset pagination. Shared by libraries, genres and future scopes.
struct BrowseGridView: View {
    @MarinerStrings private var strings
    let scope: BrowseScope
    let title: String
    let client: MarinerClient
    let onRemoveEntry: ((LibraryEntry) async -> Void)?
    let onDelete: (() -> Void)?
    @Environment(SessionStore.self) private var session
    @Environment(\.marinerLayout) private var layout
    @State private var store: BrowseStore
    @State private var isListView = false
    @State private var showFilters = false

    init(
        scope: BrowseScope,
        title: String,
        initialSort: BrowseSort,
        client: MarinerClient,
        onRemoveEntry: ((LibraryEntry) async -> Void)? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.scope = scope
        self.title = title
        self.client = client
        self.onRemoveEntry = onRemoveEntry
        self.onDelete = onDelete
        _store = State(initialValue: BrowseStore(scope: scope, sort: initialSort))
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: layout.cards.gridMinimumWidth), spacing: layout.density.gridSpacing, alignment: .top)]
    }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.top, MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
        }
        .scrollIndicators(.hidden)
        .marinerScreenBackground()
        .marinerDetailChrome(title: title)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(strings.collections.delete)
                }
                Button {
                    showFilters = true
                } label: {
                    Image(systemName: store.filter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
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
        .task {
            await store.load(client: client)
        }
        .sheet(isPresented: $showFilters) {
            BrowseFilterSheet(filter: store.filter) { newFilter in
                Task { await store.setFilter(newFilter, client: client) }
            }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(BrowseSort.allCases) { option in
                Button {
                    Task { await store.setSort(option, client: client) }
                } label: {
                    if option == store.sort {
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
        .disabled(store.isLoading)
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoading && store.items.isEmpty {
            LoadingStateView(label: strings.loadingLibrary(title))
        } else if let errorMessage = store.errorMessage, store.items.isEmpty {
            MarinerMessageView(
                title: strings.browse.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
            .padding(.top, 32)
        } else if store.items.isEmpty {
            MarinerMessageView(
                title: strings.browse.nothingTitle,
                message: strings.browse.nothingMessage
            )
            .padding(.top, 32)
        } else {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                HStack {
                    Text(store.itemCountLabel)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                    Spacer()
                    if store.isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(MarinerPalette.accent)
                    }
                }

                if !store.filter.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(activeFilterChips, id: \.id) { chip in
                                Button {
                                    Task { await removeFilter(chip.kind) }
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(chip.label)
                                        Image(systemName: "xmark")
                                            .font(.caption2.weight(.bold))
                                    }
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(MarinerPalette.textFoam)
                                    .padding(.horizontal, MarinerSpacing.md)
                                    .frame(minHeight: 44)
                                    .background(
                                        Capsule().fill(MarinerPalette.accent.opacity(0.18))
                                    )
                                    .overlay(
                                        Capsule().stroke(
                                            MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                                            lineWidth: layout.focus.borderWidth
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(chip.label)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }

                if let errorMessage = store.errorMessage {
                    inlineError(errorMessage) {
                        Task { await store.load(client: client) }
                    }
                }

                if isListView {
                    LazyVStack(spacing: layout.density.rowSpacing) {
                        ForEach(store.items) { entry in
                            ZStack(alignment: .topTrailing) {
                                NavigationLink(value: AppRoute(entry: entry)) {
                                    BrowseListRow(data: entry.posterCardData(in: strings), client: client)
                                }
                                .buttonStyle(.plain)
                                if onRemoveEntry != nil {
                                    removeButton(entry)
                                }
                            }
                        }
                    }
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: layout.density.gridSpacing) {
                        ForEach(store.items) { entry in
                            ZStack(alignment: .topTrailing) {
                                NavigationLink(value: AppRoute(entry: entry)) {
                                    PosterCardView(data: entry.posterCardData(in: strings), client: client)
                                }
                                .buttonStyle(.plain)
                                if onRemoveEntry != nil {
                                    removeButton(entry)
                                }
                            }
                        }
                    }
                }

                if let loadMoreError = store.loadMoreError {
                    inlineError(loadMoreError) {
                        Task { await store.loadMore(client: client) }
                    }
                }

                if store.hasMore {
                    LoadMoreButton(isLoading: store.isLoadingMore) {
                        Task { await store.loadMore(client: client) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                }
            }
        }
    }

    private func removeButton(_ entry: LibraryEntry) -> some View {
        Button {
            Task {
                await onRemoveEntry?(entry)
                await store.load(client: client)
            }
        } label: {
            Image(systemName: "minus.circle.fill")
                .font(MarinerTypography.iconTitle2Regular)
                .foregroundStyle(MarinerPalette.error)
                .background(Circle().fill(MarinerPalette.background).padding(2))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.collections.remove)
    }

    private enum FilterChipKind {
        case kind, watched, added, rating, year
    }

    private var activeFilterChips: [(id: String, kind: FilterChipKind, label: String)] {
        var chips: [(id: String, kind: FilterChipKind, label: String)] = []
        if let kind = store.filter.kind {
            let label: String
            switch kind {
            case "movie": label = strings.libraryTypes.movie
            case "tv": label = strings.libraryTypes.tv
            case "music": label = strings.libraryTypes.music
            default: label = kind.capitalized
            }
            chips.append(("kind", .kind, label))
        }
        if let watched = store.filter.watched {
            chips.append(("watched", .watched, watched ? strings.browse.watched : strings.browse.unwatched))
        }
        if let days = store.filter.addedWithinDays {
            chips.append(("added", .added, String(format: strings.browse.daysFormat, days)))
        }
        if let rating = store.filter.minimumRating {
            chips.append(("rating", .rating, String(format: strings.browse.ratingFormat, rating)))
        }
        if let year = store.filter.minimumYear {
            chips.append(("year", .year, String(format: strings.browse.decadeFormat, year)))
        }
        return chips
    }

    private func removeFilter(_ kind: FilterChipKind) async {
        var updated = store.filter
        switch kind {
        case .kind: updated.kind = nil
        case .watched: updated.watched = nil
        case .added: updated.addedWithinDays = nil
        case .rating: updated.minimumRating = nil
        case .year: updated.minimumYear = nil
        }
        await store.setFilter(updated, client: client)
    }

    private func inlineError(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(MarinerPalette.error)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings.common.tryAgain, action: retry)
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(MarinerSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.error.opacity(0.1))
        )
    }
}

private struct BrowseListRow: View {
    let data: PosterCardData
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(path: data.artPath, client: client)
                .frame(width: 56, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(data.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .lineLimit(2)
                if let subtitle = data.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(layout.chrome.usesSolidChrome ? 0.65 : 0.35),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .combine)
    }
}
