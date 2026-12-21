import MarinerKit
import Observation
import SwiftUI

extension EnvironmentValues {
    /// Accessible video libraries supplied by the hosting library screen so
    /// the filter editor can offer real names for the library clause.
    @Entry var macBrowseLibraries: [MediaLibrary] = []
}

/// Accent action button on Mariner surfaces, honoring Reduce Motion and the
/// active theme's target height role.
struct MacBrowsePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MarinerTypography.subheadlineSemibold)
            .foregroundStyle(isEnabled ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
            .padding(.horizontal, layout.density.rowSpacing + 6)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(
                        isEnabled
                            ? MarinerPalette.accent
                            : MarinerPalette.surfaceContainerHigh
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .stroke(
                        isEnabled
                            ? MarinerPalette.accent
                            : MarinerPalette.outlineVariant.opacity(0.5),
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .scaleEffect(
                configuration.isPressed && isEnabled && !reduceMotion && layout.motion.allowsMotion
                    ? 0.985
                    : 1
            )
            .animation(
                layout.motion.animation(.easeOut(duration: 0.12), reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

/// Compact toolbar icon button with an accessible label and optional value
/// and active-count badge.
struct MacBrowseToolbarButton: View {
    let icon: String
    let label: String
    var value: String = ""
    var badgeCount: Int = 0
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if badgeCount > 0 {
                        Text("\(badgeCount)")
                            .font(MarinerTypography.caption2.weight(.bold))
                            .foregroundStyle(MarinerPalette.onPrimary)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Capsule().fill(MarinerPalette.accent))
                            .offset(x: 2, y: -2)
                            .accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .macAccessibilityValue(value)
        .help(label)
    }
}

/// Icon-only action with a 44pt hit target and localized label.
struct MacBrowseIconButton: View {
    let icon: String
    let label: String
    var tint: Color = MarinerPalette.textMuted
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(MarinerTypography.iconBody)
                .foregroundStyle(tint)
                .frame(
                    minWidth: 44,
                    minHeight: max(44, layout.targets.minimumTargetHeight)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Styled selectable chip shared by filter choices and match-mode controls.
struct MacBrowseChoiceChip: View {
    let title: String
    let selected: Bool
    var accessibilityLabel: String? = nil
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(MarinerTypography.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(MarinerTypography.footnoteSemibold)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
            .padding(.horizontal, MarinerSpacing.md)
            .frame(
                minHeight: max(44, layout.targets.minimumTargetHeight),
                alignment: .leading
            )
            .frame(
                maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
                alignment: .leading
            )
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .stroke(
                        selected
                            ? MarinerPalette.accent
                            : MarinerPalette.outlineVariant.opacity(0.6),
                        lineWidth: layout.focus.borderWidth
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Capsule selection chip shared by search scope tabs and the library
/// switcher. The selected state adds a checkmark so selection never relies on
/// the accent fill alone, while keeping a 44pt target and the pill shape.
struct MacPillChoiceChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(MarinerTypography.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
            .padding(.horizontal, MarinerSpacing.lg)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                Capsule().fill(
                    selected ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh
                )
            )
            .overlay(
                Capsule().stroke(
                    selected
                        ? MarinerPalette.accent
                        : MarinerPalette.outlineVariant.opacity(0.6),
                    lineWidth: selected ? layout.focus.ringWidth : layout.focus.borderWidth
                )
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Shared recursive-filter and compound-sort state for macOS browse
/// surfaces. One model owns the active draft, lookup names, sheet flags and
/// session-fenced requests against a `BrowseStore`, so genre and person credit
/// listings reuse the same native controls as the browsable library surfaces.
@MainActor
@Observable
final class MacBrowseFilterSortState {
    var activeFilter = MacBrowseFilterDraft()
    var showFilters = false
    var showSort = false
    let defaultSort: BrowseSort
    let baseFilter: BrowseFilterNode?
    let hidesKind: Bool
    let lookup = SmartPlaylistLookupStore()

    init(
        defaultSort: BrowseSort = .titleAsc,
        baseFilter: BrowseFilterNode? = nil,
        hidesKind: Bool = false
    ) {
        self.defaultSort = defaultSort
        self.baseFilter = baseFilter
        self.hidesKind = hidesKind
    }

    var hasActiveFilter: Bool { !activeFilter.isEmpty }
    var appliedFilterCount: Int { activeFilter.appliedCount }

    var filterLookupKey: String {
        let genres = activeFilter.genreIDs().joined(separator: ",")
        let people = activeFilter.personIDs().joined(separator: ",")
        return "\(genres)|\(people)"
    }

    func chipLookups(
        strings: AppStrings,
        libraries: [MediaLibrary]
    ) -> SmartPlaylistLookupNames {
        var genreNames: [String: String] = [:]
        for genre in lookup.genres {
            genreNames[genre.id] = strings.genreName(genre)
        }
        var libraryNames: [String: String] = [:]
        for library in libraries {
            libraryNames[library.id] = library.name
        }
        return SmartPlaylistLookupNames(
            genreNames: genreNames,
            libraryNames: libraryNames,
            personNames: lookup.personNames
        )
    }

    func loadFilterLookups(
        client: MarinerClient,
        sessionStore: SessionStore
    ) async {
        guard sessionStore.isCurrent(client) else { return }
        let genreIDs = activeFilter.genreIDs()
        let personIDs = activeFilter.personIDs()
        if !genreIDs.isEmpty, lookup.genres.isEmpty {
            await lookup.loadGenres(client: client)
            guard sessionStore.isCurrent(client), !Task.isCancelled else { return }
        }
        if !personIDs.isEmpty {
            await lookup.loadPersonNames(ids: personIDs, client: client)
        }
    }

    func applyFilter(
        _ updated: MacBrowseFilterDraft,
        to store: BrowseStore,
        client: MarinerClient,
        sessionStore: SessionStore
    ) {
        guard sessionStore.isCurrent(client) else { return }
        guard updated.validationIssue(including: baseFilter) == nil else { return }
        let node = updated.appliedNode
        let previousNode = activeFilter.appliedNode
        activeFilter = updated
        guard node != previousNode else { return }
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await store.setFilterNode(node, client: client)
        }
    }

    func removeFilterChip(
        _ id: UUID,
        store: BrowseStore,
        client: MarinerClient,
        sessionStore: SessionStore
    ) {
        var updated = activeFilter
        guard updated.removeNode(id: id) else { return }
        applyFilter(updated, to: store, client: client, sessionStore: sessionStore)
    }

    func clearFilter(
        store: BrowseStore,
        client: MarinerClient,
        sessionStore: SessionStore
    ) {
        applyFilter(
            MacBrowseFilterDraft(),
            to: store,
            client: client,
            sessionStore: sessionStore
        )
    }

    func applySorts(
        _ newSorts: [BrowseSort],
        to store: BrowseStore,
        client: MarinerClient,
        sessionStore: SessionStore
    ) {
        guard sessionStore.isCurrent(client) else { return }
        Task {
            guard sessionStore.isCurrent(client) else { return }
            await store.setSorts(newSorts, client: client)
        }
    }
}

/// Toolbar filter and compound-sort buttons driven by one shared state model.
struct MacBrowseFilterSortToolbarButtons: View {
    @MarinerStrings private var strings
    let state: MacBrowseFilterSortState
    let store: BrowseStore
    var reversesOrder = false

    @ViewBuilder
    var body: some View {
        if reversesOrder {
            sortButton
            filterButton
        } else {
            filterButton
            sortButton
        }
    }

    private var filterButton: some View {
        MacBrowseToolbarButton(
            icon: state.hasActiveFilter
                ? "line.3.horizontal.decrease.circle.fill"
                : "line.3.horizontal.decrease.circle",
            label: strings.browse.filters,
            value: state.appliedFilterCount > 0
                ? strings.appliedFilterCount(state.appliedFilterCount)
                : "",
            badgeCount: state.appliedFilterCount
        ) {
            state.showFilters = true
        }
    }

    private var sortButton: some View {
        MacBrowseToolbarButton(
            icon: "arrow.up.arrow.down",
            label: strings.browse.sortTitles,
            value: MacLibrarySortPresets.title(for: store.sort, in: strings)
        ) {
            state.showSort = true
        }
        .disabled(store.isLoading && !store.hasLoaded)
    }
}

private struct MacBrowseFilterSortModifier: ViewModifier {
    @Environment(SessionStore.self) private var sessionStore
    let state: MacBrowseFilterSortState
    let store: BrowseStore
    let client: MarinerClient
    let libraries: [MediaLibrary]

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: filterSheetBinding) {
                MacBrowseFilterSheet(
                    draft: state.activeFilter,
                    baseFilter: state.baseFilter,
                    client: client,
                    libraries: libraries
                ) { updated in
                    state.applyFilter(
                        updated,
                        to: store,
                        client: client,
                        sessionStore: sessionStore
                    )
                }
                .environment(sessionStore)
            }
            .sheet(isPresented: sortSheetBinding) {
                MacBrowseSortSheet(
                    sorts: store.sorts,
                    defaultSort: state.defaultSort
                ) { newSorts in
                    state.applySorts(
                        newSorts,
                        to: store,
                        client: client,
                        sessionStore: sessionStore
                    )
                }
            }
            .task(id: state.filterLookupKey) {
                await state.loadFilterLookups(client: client, sessionStore: sessionStore)
            }
            .onChange(of: state.lookup.authExpired) { _, expired in
                guard expired, sessionStore.isCurrent(client) else { return }
                sessionStore.handleUnauthorized(for: client)
            }
    }

    private var filterSheetBinding: Binding<Bool> {
        Binding(
            get: { state.showFilters },
            set: { state.showFilters = $0 }
        )
    }

    private var sortSheetBinding: Binding<Bool> {
        Binding(
            get: { state.showSort },
            set: { state.showSort = $0 }
        )
    }
}

extension View {
    /// Installs the shared recursive filter and compound sort sheets,
    /// active-filter lookup loading and auth-expiry routing for a `BrowseStore`.
    func macBrowseFilterSort(
        state: MacBrowseFilterSortState,
        store: BrowseStore,
        client: MarinerClient,
        libraries: [MediaLibrary]
    ) -> some View {
        modifier(
            MacBrowseFilterSortModifier(
                state: state,
                store: store,
                client: client,
                libraries: libraries
            )
        )
    }
}

/// Capsule menu label shared by field, operator, provider and metric pickers.
struct MacBrowseMenuLabel: View {
    let title: String
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(MarinerTypography.subheadlineSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, MarinerSpacing.md)
        .frame(
            minWidth: typeSize.isAccessibilitySize ? nil : 120,
            maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
            minHeight: max(44, layout.targets.minimumTargetHeight),
            alignment: .leading
        )
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.6), lineWidth: layout.focus.borderWidth)
        )
        .contentShape(Rectangle())
    }
}

/// Plain text field using theme surfaces and a visible focus ring.
struct MacBrowseTextField: View {
    let placeholder: String
    @Binding var text: String
    let accessibilityLabel: String
    @Environment(\.marinerLayout) private var layout
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(MarinerTypography.subheadline)
            .foregroundStyle(MarinerPalette.textFoam)
            .tint(MarinerPalette.accent)
            .autocorrectionDisabled()
            .focused($isFocused)
            .padding(.horizontal, MarinerSpacing.md)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(MarinerPalette.surfaceContainerHigh)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .stroke(
                        isFocused
                            ? MarinerPalette.accent.opacity(layout.focus.ringOpacity)
                            : MarinerPalette.outlineVariant.opacity(0.65),
                        lineWidth: isFocused ? layout.focus.ringWidth : layout.focus.borderWidth
                    )
            )
            .accessibilityLabel(accessibilityLabel)
    }
}

/// Removable active filter chips shared by Movies, TV, libraries and
/// Favorites. Chip labels resolve names through the same shared summary
/// formatter as smart playlists; tapping a chip removes that clause.
struct MacBrowseActiveFilterChips: View {
    @MarinerStrings private var strings
    let draft: MacBrowseFilterDraft
    var lookups: SmartPlaylistLookupNames = SmartPlaylistLookupNames()
    var hidesKind = false
    let onRemove: (UUID) -> Void
    let onClear: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    private var chips: [MacBrowseFilterChip] {
        draft.chips(strings: strings, lookups: lookups, hidesKind: hidesKind)
    }

    var body: some View {
        if !chips.isEmpty {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    ForEach(chips) { chip in
                        chipButton(chip)
                    }
                    clearButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: MarinerSpacing.sm) {
                        ForEach(chips) { chip in
                            chipButton(chip)
                        }
                        clearButton
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func chipButton(_ chip: MacBrowseFilterChip) -> some View {
        Button {
            onRemove(chip.id)
        } label: {
            HStack(spacing: 5) {
                Text(chip.label)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "xmark")
                    .font(MarinerTypography.caption2.weight(.bold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, MarinerSpacing.md)
            .frame(
                minHeight: max(44, layout.targets.minimumTargetHeight),
                alignment: .leading
            )
            .frame(
                maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
                alignment: .leading
            )
            .background(Capsule().fill(MarinerPalette.accent.opacity(0.18)))
            .overlay(
                Capsule().stroke(
                    MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                    lineWidth: layout.focus.borderWidth
                )
            )
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(format: strings.browse.removeFilterNamedFormat, chip.label))
    }

    private var clearButton: some View {
        Button(action: onClear) {
            Text(strings.browse.clearAll)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                .padding(.horizontal, MarinerSpacing.xs)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.browse.clearAll)
    }
}

/// Wrapping flow layout for chips and detail actions. Rows pack from leading
/// to trailing in the layout's coordinate space; SwiftUI mirrors custom layout
/// placement in right-to-left environments, so the first item sits at the
/// leading (right) edge and rows flow right-to-left without manual mirroring.
/// The intrinsic width shrinks to the widest row, and items clamp to the
/// proposed width and are measured again at that width so labels wrap instead
/// of clipping in narrow windows or at accessibility sizes.
struct MacBrowseFlowLayout: Layout {
    var spacing: CGFloat = MarinerSpacing.sm

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil }
        let metrics = layout(subviews: subviews, maxWidth: maxWidth)
        return CGSize(width: metrics.width, height: metrics.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let maxWidth = bounds.width.isFinite ? max(0, bounds.width) : nil
        let metrics = layout(subviews: subviews, maxWidth: maxWidth)
        var index = 0
        for row in metrics.rows {
            for item in row.items {
                let size = item.size
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                index += 1
            }
        }
    }

    private struct Item {
        let size: CGSize
        let x: CGFloat
    }

    private struct Row {
        let y: CGFloat
        let height: CGFloat
        let items: [Item]
    }

    private struct Metrics {
        let width: CGFloat
        let height: CGFloat
        let rows: [Row]
    }

    private func layout(subviews: Subviews, maxWidth: CGFloat?) -> Metrics {
        var rows: [Row] = []
        var currentItems: [Item] = []
        var currentX: CGFloat = 0
        var currentHeight: CGFloat = 0
        var rowWidth: CGFloat = 0
        var y: CGFloat = 0
        var widestRow: CGFloat = 0

        func flushRow() {
            guard !currentItems.isEmpty else { return }
            rows.append(Row(y: y, height: currentHeight, items: currentItems))
            y += currentHeight + spacing
            widestRow = max(widestRow, rowWidth)
            currentItems = []
            currentX = 0
            currentHeight = 0
            rowWidth = 0
        }

        for subview in subviews {
            let size = fittedSize(for: subview, maxWidth: maxWidth)
            if let maxWidth, maxWidth > 0, !currentItems.isEmpty,
               currentX + size.width > maxWidth {
                flushRow()
            }
            currentItems.append(Item(size: size, x: currentX))
            currentX += size.width + spacing
            rowWidth = max(rowWidth, currentItems.last.map { $0.x + $0.size.width } ?? 0)
            currentHeight = max(currentHeight, size.height)
        }
        flushRow()
        let height = rows.isEmpty ? 0 : max(0, y - spacing)
        let width = maxWidth.map { min($0, widestRow) } ?? widestRow
        return Metrics(width: width, height: height, rows: rows)
    }

    private func fittedSize(for subview: LayoutSubview, maxWidth: CGFloat?) -> CGSize {
        guard let maxWidth, maxWidth > 0 else {
            return subview.sizeThatFits(.unspecified)
        }
        var size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        if size.width > maxWidth {
            size.width = maxWidth
        }
        return size
    }
}
