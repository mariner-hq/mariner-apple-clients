import MarinerKit
import SwiftUI

/// How a browse listing names its matched rows.
enum BrowseCountStyle {
    case items
    case shows
}

/// Reusable entry grid backed by `POST /api/v1/browse`, with sort control and
/// cursor/offset pagination. Shared by libraries, sections, genres and future
/// scopes.
struct BrowseGridView<Header: View>: View {
    @MarinerStrings private var strings
    let scope: BrowseScope
    let title: String
    let client: MarinerClient
    let section: LibrarySection?
    let countStyle: BrowseCountStyle
    let onRemoveEntry: ((LibraryEntry) async -> Void)?
    let onDelete: (() -> Void)?
    let header: Header
    let showsHeader: Bool
    private let emptyTitleOverride: String?
    private let emptyMessageOverride: String?
    @Environment(SessionStore.self) private var session
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout
    @State private var store: BrowseStore
    @State private var isListView = false
    @State private var showFilters = false

    init(
        scope: BrowseScope,
        title: String,
        initialSort: BrowseSort,
        client: MarinerClient,
        section: LibrarySection? = nil,
        countStyle: BrowseCountStyle = .items,
        showsHeader: Bool = false,
        onRemoveEntry: ((LibraryEntry) async -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        emptyTitle: String? = nil,
        emptyMessage: String? = nil,
        @ViewBuilder header: () -> Header
    ) {
        self.scope = scope
        self.title = title
        self.client = client
        self.section = section
        self.countStyle = countStyle
        self.onRemoveEntry = onRemoveEntry
        self.onDelete = onDelete
        self.emptyTitleOverride = emptyTitle
        self.emptyMessageOverride = emptyMessage
        self.header = header()
        self.showsHeader = showsHeader
        _store = State(initialValue: BrowseStore(
            scope: scope,
            sort: initialSort,
            baseFilter: section?.filterNode
        ))
    }

    init(
        scope: BrowseScope,
        title: String,
        initialSort: BrowseSort,
        client: MarinerClient,
        section: LibrarySection? = nil,
        countStyle: BrowseCountStyle = .items,
        onRemoveEntry: ((LibraryEntry) async -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        emptyTitle: String? = nil,
        emptyMessage: String? = nil
    ) where Header == EmptyView {
        self.init(
            scope: scope,
            title: title,
            initialSort: initialSort,
            client: client,
            section: section,
            countStyle: countStyle,
            onRemoveEntry: onRemoveEntry,
            onDelete: onDelete,
            emptyTitle: emptyTitle,
            emptyMessage: emptyMessage,
            header: { EmptyView() }
        )
    }

    private var columns: [GridItem] {
        layout.posterColumns(at: typeSize)
    }

    private var presentation: ListStatePresentation {
        ListStatePresentation(
            hasItems: !store.items.isEmpty,
            hasLoaded: store.hasLoaded,
            isLoading: store.isLoading,
            errorMessage: store.errorMessage
        )
    }

    var body: some View {
        MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState && !showsHeader) {
            VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                if showsHeader {
                    header
                }
                content
            }
            .padding(.horizontal, layout.density.screenMargin)
            .padding(.top, MarinerSpacing.sm)
            .padding(.bottom, 32)
            .marinerContentWidth()
        }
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
            BrowseFilterSheet(filter: store.filter, section: section) { newFilter in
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
        switch presentation {
        case .loading:
            LoadingStateView(label: strings.loadingLibrary(title))
        case let .failed(errorMessage):
            MarinerMessageView(
                title: strings.browse.couldNotLoad,
                message: errorMessage,
                actionTitle: strings.common.tryAgain,
                action: { Task { await store.load(client: client) } }
            )
        case .empty:
            MarinerMessageView(
                title: emptyTitle,
                message: emptyMessage
            )
        case .populated:
            populatedContent
        }
    }

    private var emptyTitle: String {
        if let emptyTitleOverride { return emptyTitleOverride }
        if case .genre = scope {
            return store.filter.isEmpty ? strings.genres.noItemsTitle : strings.genres.noMatchesTitle
        }
        return strings.browse.nothingTitle
    }

    private var emptyMessage: String {
        if let emptyMessageOverride { return emptyMessageOverride }
        if case .genre = scope {
            return store.filter.isEmpty ? strings.genres.noItemsBody : strings.genres.noMatchesBody
        }
        return strings.browse.nothingMessage
    }

    @ViewBuilder
    private var populatedContent: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            HStack {
                Text(countStyle == .shows ? strings.showCount(store.total) : strings.itemCount(store.total))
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
                MarinerInlineErrorView(message: errorMessage) {
                    Task { await store.load(client: client) }
                }
            }

            if isListView {
                LazyVStack(spacing: layout.density.rowSpacing) {
                    ForEach(store.items) { entry in
                        ZStack(alignment: .topTrailing) {
                            ArtworkLink(value: AppRoute(entry: entry)) {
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
                            ArtworkLink(value: AppRoute(entry: entry)) {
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
                MarinerInlineErrorView(message: loadMoreError) {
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
        .accessibilityLabel(strings.removeItemLabel(entry.posterCardData(in: strings).title))
    }

    private enum FilterChipKind {
        case kind, watched, added, rating, year
    }

    private var activeFilterChips: [(id: String, kind: FilterChipKind, label: String)] {
        var chips: [(id: String, kind: FilterChipKind, label: String)] = []
        if let kind = store.filter.kind, section == nil {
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
}

struct BrowseListRow: View {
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
