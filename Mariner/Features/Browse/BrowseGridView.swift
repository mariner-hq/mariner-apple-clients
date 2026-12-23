import MarinerKit
import SwiftUI

/// How a browse listing names its matched rows.
enum BrowseCountStyle {
    case items
    case shows
}

/// Reusable entry grid backed by `POST /api/v1/browse`, with compound sort,
/// filter sheet and cursor/offset pagination. Shared by libraries, sections,
/// genres and collections.
struct BrowseGridView<Header: View>: View {
    @MarinerStrings private var strings
    let scope: BrowseScope
    let title: String
    private let initialSort: BrowseSort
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
    @Environment(HomeStore.self) private var home: HomeStore?
    @Environment(DownloadsStore.self) private var downloads: DownloadsStore?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.marinerLayout) private var layout
    @State private var store: BrowseStore
    @State private var isListView = false
    @State private var showFilters = false
    @State private var showSort = false
    @State private var chipLookup = SmartPlaylistLookupStore()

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
        self.initialSort = initialSort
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

    private var loadedLibraries: [MediaLibrary] {
        guard case let .loaded(feed) = home?.state else { return [] }
        return feed.libraries
    }

    private var libraryNames: [String: String] {
        var names: [String: String] = [:]
        for library in loadedLibraries {
            names[library.id] = library.name
        }
        return names
    }

    private var genreNames: [String: String] {
        var names: [String: String] = [:]
        for genre in chipLookup.genres { names[genre.id] = strings.genreName(genre) }
        return names
    }

    private var chipLookupKey: String {
        (store.filter.genres + ["|"] + store.filter.people).joined(separator: ",")
    }

    private var offlineValidationKey: String? {
        guard let downloads else { return nil }
        let tokens = store.items.compactMap { entry -> String? in
            guard let item = entry.mediaItem, item.missingSince != nil,
                  let token = downloads.localCopyToken(for: item.id)
            else { return nil }
            return "\(item.id)|\(token)"
        }.sorted()
        return tokens.isEmpty ? nil : tokens.joined(separator: ";")
    }

    // Collection management adds a fourth toolbar action. Keep the name out
    // of the crowded navigation bar so it can wrap even at accessibility sizes.
    private var usesContentTitle: Bool {
        !showsHeader && (onDelete != nil || typeSize.isAccessibilitySize)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if usesContentTitle {
                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(MarinerPalette.textFoam)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, layout.density.screenMargin)
                    .padding(.top, MarinerSpacing.sm)
                    .padding(.bottom, MarinerSpacing.xs)
                    .marinerContentWidth()
                    .accessibilityAddTraits(.isHeader)
            }
            MarinerStateScrollView(isStandaloneState: presentation.isStandaloneState && !showsHeader) {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
                    if showsHeader {
                        header
                    }
                    content
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.top, usesContentTitle ? MarinerSpacing.xs : MarinerSpacing.sm)
                .padding(.bottom, 32)
                .marinerContentWidth()
            }
        }
        .marinerScreenBackground()
        .marinerDetailChrome(title: usesContentTitle ? "" : title)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(strings.collections.delete)
                }
                filterButton
                Button {
                    isListView.toggle()
                } label: {
                    Image(systemName: isListView ? "square.grid.2x2" : "list.bullet")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(isListView ? strings.browse.gridView : strings.browse.listView)
                sortButton
            }
        }
        .task {
            await store.loadIfNeeded(client: client)
        }
        .task {
            await downloads?.restoreLocalCopies()
        }
        .task(id: chipLookupKey) {
            guard !store.filter.genres.isEmpty || !store.filter.people.isEmpty else { return }
            if !store.filter.genres.isEmpty, chipLookup.genres.isEmpty {
                await chipLookup.loadGenres(client: client)
            }
            await chipLookup.loadPersonNames(ids: store.filter.people, client: client)
        }
        .task(id: offlineValidationKey) {
            guard offlineValidationKey != nil else { return }
            await validateMissingLocalCopies()
        }
        .sheet(isPresented: $showFilters) {
            BrowseFilterSheet(filter: store.filter, section: section, client: client) { newFilter in
                Task { await store.setFilter(newFilter, client: client) }
            }
        }
        .sheet(isPresented: $showSort) {
            BrowseSortSheet(sorts: store.sorts, defaultSort: initialSort) { newSorts in
                Task { await store.setSorts(newSorts, client: client) }
            }
        }
        .onChange(of: store.authExpired) { _, expired in
            if expired {
                session.handleUnauthorized(for: client)
            }
        }
        .onChange(of: chipLookup.authExpired) { _, expired in
            if expired { session.handleUnauthorized(for: client) }
        }
    }

    private var filterButton: some View {
        let count = store.appliedFilterCount
        let active = !store.filter.isEmpty
        return Button {
            showFilters = true
        } label: {
            Image(systemName: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .frame(minWidth: 44, minHeight: 44)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text("\(count)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(MarinerPalette.onPrimary)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Capsule().fill(MarinerPalette.accent))
                            .offset(x: 4, y: -3)
                            .accessibilityHidden(true)
                    }
                }
        }
        .accessibilityLabel(strings.browse.filters)
        .accessibilityValue(count > 0 ? strings.appliedFilterCount(count) : "")
    }

    private var sortButton: some View {
        Button {
            showSort = true
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(strings.browse.sortTitles)
        .accessibilityValue(store.sort.field.label(in: strings))
        .disabled(store.isLoading)
    }

    private func libraryType(for entry: LibraryEntry) -> String? {
        switch entry {
        case let .movie(item), let .music(item):
            if let type = loadedLibraries.first(where: { $0.id == item.libraryId })?.type {
                return type
            }
            if case .music = entry { return "music" }
            return nil
        case .tv:
            return nil
        }
    }

    private func localDownloadID(for entry: LibraryEntry) -> String? {
        guard let item = entry.mediaItem, item.missingSince != nil else { return nil }
        return downloads?.playableLocalDownloadID(for: item.id)
    }

    private func validateMissingLocalCopies() async {
        guard let downloads else { return }
        let ids = Set(store.items.compactMap { entry -> String? in
            guard let item = entry.mediaItem, item.missingSince != nil,
                  downloads.localCopyToken(for: item.id) != nil
            else { return nil }
            return item.id
        }).sorted()
        for id in ids {
            guard !Task.isCancelled else { return }
            await downloads.validatePlaybackIfNeeded(for: id)
        }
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
            if store.filter.isEmpty {
                MarinerMessageView(title: emptyTitle, message: emptyMessage)
            } else {
                MarinerMessageView(
                    title: noMatchesTitle,
                    message: noMatchesMessage,
                    actionTitle: strings.browse.clearAll,
                    action: { Task { await store.setFilter(BrowseFilter(), client: client) } }
                )
            }
        case .populated:
            populatedContent
        }
    }

    private var emptyTitle: String {
        if let emptyTitleOverride { return emptyTitleOverride }
        if case .genre = scope { return strings.genres.noItemsTitle }
        return strings.browse.nothingTitle
    }

    private var emptyMessage: String {
        if let emptyMessageOverride { return emptyMessageOverride }
        if case .genre = scope { return strings.genres.noItemsBody }
        return strings.browse.nothingMessage
    }

    private var noMatchesTitle: String {
        if case .genre = scope { return strings.genres.noMatchesTitle }
        return strings.browse.noMatchesTitle
    }

    private var noMatchesMessage: String {
        if case .genre = scope { return strings.genres.noMatchesBody }
        return strings.browse.noMatchesBody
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

            ActiveFilterChipRow(
                filter: store.filter,
                hidesKind: section != nil,
                libraryNames: libraryNames,
                genreNames: genreNames,
                personNames: chipLookup.personNames,
                onRemove: { field, op in
                    let updated = store.filter.removingClause(field: field, op: op)
                    Task { await store.setFilter(updated, client: client) }
                },
                onClear: {
                    Task { await store.setFilter(BrowseFilter(), client: client) }
                }
            )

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
                            cardOverlay(entry)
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
                            cardOverlay(entry)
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

    @ViewBuilder
    private func cardOverlay(_ entry: LibraryEntry) -> some View {
        let downloadID = localDownloadID(for: entry)
        let actionEligibility = entry.cardActionEligibility(
            libraryType: libraryType(for: entry),
            hasLocalCopy: downloadID != nil
        )
        HStack(alignment: .top, spacing: 4) {
            if onRemoveEntry != nil {
                removeButton(entry)
            }
            if actionEligibility.hasActions {
                ItemActionMenu(
                    subject: entry.actionMenuSubject,
                    eligibility: actionEligibility,
                    localDownloadID: downloadID,
                    client: client
                )
            }
        }
        .padding(.top, 4)
        .padding(.trailing, 4)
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
