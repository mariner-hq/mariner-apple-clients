import CoreGraphics
import MarinerKit
import SwiftUI

/// Unified display row for macOS browse and favorites. Derived from server
/// models and never stored in server state; the array order is always the
/// server's order.
struct MacBrowseRowModel: Identifiable, Hashable, Sendable {
    let id: String
    let data: MacLibraryPosterData
    let target: MacMediaTarget
}

/// Source models that derive a formatted browse row when a grid or list cell
/// is realized.
protocol MacBrowseRowConvertible: Identifiable where ID == String {
    func macBrowseRow(in strings: AppStrings, locale: Locale) -> MacBrowseRowModel
}

extension LibraryEntry: MacBrowseRowConvertible {
    func macBrowseRow(in strings: AppStrings, locale: Locale) -> MacBrowseRowModel {
        let data = macPosterData(in: strings, locale: locale)
        return MacBrowseRowModel(id: data.id, data: data, target: MacMediaTarget(entry: self))
    }
}

extension MediaItem: MacBrowseRowConvertible {
    func macBrowseRow(in strings: AppStrings, locale: Locale) -> MacBrowseRowModel {
        let data = macPosterData(locale: locale)
        return MacBrowseRowModel(id: data.id, data: data, target: .item(id))
    }
}

extension MacBrowseRowModel: MacBrowseRowConvertible {
    func macBrowseRow(in strings: AppStrings, locale: Locale) -> MacBrowseRowModel {
        self
    }
}

enum MacBrowseFocusDirection: Equatable, Sendable {
    case previous
    case next
    case up
    case down
    case left
    case right
}

/// Pure keyboard navigation rules for grid and list result surfaces. RTL
/// mirrors horizontal arrows before the destination index is resolved.
enum MacBrowseFocusNavigator {
    static func adjusted(
        _ direction: MacBrowseFocusDirection,
        isRightToLeft: Bool
    ) -> MacBrowseFocusDirection {
        guard isRightToLeft else { return direction }
        switch direction {
        case .left: return .right
        case .right: return .left
        case .previous, .next, .up, .down: return direction
        }
    }

    static func destination(
        from id: String,
        direction: MacBrowseFocusDirection,
        ids: [String],
        columns: Int
    ) -> String? {
        guard let index = ids.firstIndex(of: id) else { return nil }
        let columnCount = max(1, columns)
        let target: Int
        switch direction {
        case .previous, .left:
            target = index - 1
        case .next, .right:
            target = index + 1
        case .up:
            target = index - columnCount
        case .down:
            target = index + columnCount
        }
        guard target >= 0, target < ids.count, target != index else { return nil }
        return ids[target]
    }
}

enum MacBrowseLayoutMetrics {
    /// Column estimate matching the adaptive poster grid for arrow-key row
    /// movement. Accessibility text sizes and unmeasured widths stay in one
    /// column.
    static func posterColumnCount(
        layout: MarinerThemeLayout,
        typeSize: DynamicTypeSize,
        availableWidth: CGFloat
    ) -> Int {
        guard let minimum = MacLibraryLayout.posterMinimumWidth(layout: layout, typeSize: typeSize),
              availableWidth.isFinite,
              availableWidth > 0
        else { return 1 }
        let spacing = max(0, layout.density.gridSpacing)
        let denominator = minimum + spacing
        guard denominator > 0 else { return 1 }
        let count = Int((availableWidth + spacing) / denominator)
        return max(1, count)
    }
}

extension EnvironmentValues {
    @Entry fileprivate var browseScrollProxy: ScrollViewProxy?
}

extension View {
    /// Arrow navigation may cross a lazy layout boundary. Reveal the target
    /// in its enclosing scroll view before handing focus to the new cell.
    func macBrowseKeyboardScrolling() -> some View {
        ScrollViewReader { proxy in
            environment(\.browseScrollProxy, proxy)
        }
    }
}

/// Focusable grid/list results with keyboard arrow navigation, Return to
/// open, visible theme focus rings and a context menu Open Details action.
struct MacBrowseResultsView<Item: MacBrowseRowConvertible>: View {
    struct Pagination {
        let state: PageFooter
        let load: () -> Void
    }

    @MarinerStrings private var strings
    let items: [Item]
    let isListView: Bool
    let client: MarinerClient
    let onOpen: (MacMediaTarget) -> Void
    var pagination: Pagination?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.browseScrollProxy) private var scrollProxy
    @FocusState private var focusedID: String?
    @FocusState private var retryFocused: Bool
    @State private var retryOrigin: String?
    @State private var gridWidth: CGFloat = 0

    private var ids: [String] { items.map(\.id) }

    private var columns: Int {
        guard !isListView else { return 1 }
        return MacBrowseLayoutMetrics.posterColumnCount(
            layout: layout,
            typeSize: typeSize,
            availableWidth: gridWidth
        )
    }

    var body: some View {
        if isListView {
            listContent
        } else {
            gridContent
        }
        if let pagination {
            MacLibraryPageFooter(state: pagination.state, retryFocus: $retryFocused) {
                if retryFocused, let retryOrigin, ids.contains(retryOrigin) {
                    focusedID = retryOrigin
                }
                retryOrigin = nil
                pagination.load()
            }
        }
    }

    private var gridContent: some View {
        let strings = strings
        let locale = locale
        return LazyVGrid(
            columns: MacLibraryLayout.posterColumns(layout: layout, typeSize: typeSize),
            alignment: .leading,
            spacing: layout.density.gridSpacing
        ) {
            ForEach(items) { item in
                gridButton(item.macBrowseRow(in: strings, locale: locale))
            }
        }
        .background(widthReader)
    }

    private var widthReader: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear {
                    gridWidth = proxy.size.width
                }
                .onChange(of: proxy.size.width) { _, width in
                    gridWidth = width
                }
        }
    }

    private func gridButton(_ row: MacBrowseRowModel) -> some View {
        Button {
            onOpen(row.target)
        } label: {
            MacLibraryPosterCard(data: row.data, client: client)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 360, alignment: .topLeading)
        .focusable(interactions: [.activate, .edit])
        .focused($focusedID, equals: row.id)
        .focusEffectDisabled()
        .overlay {
            focusRing(active: focusedID == row.id, cornerRadius: MarinerRadius.medium)
        }
        .contentShape(Rectangle())
        .contextMenu {
            openDetailsMenu(row)
        }
        .accessibilityLabel(row.data.accessibilityLabel)
        .accessibilityHint(strings.openDetails(row.data.title))
        .onKeyPress(.leftArrow) { handleMove(row.id, .left) }
        .onKeyPress(.rightArrow) { handleMove(row.id, .right) }
        .onKeyPress(.upArrow) { handleMove(row.id, .up) }
        .onKeyPress(.downArrow) { handleMove(row.id, .down) }
        .onKeyPress(keys: [.space, .return], phases: .down) { _ in
            onOpen(row.target)
            return .handled
        }
    }

    private var listContent: some View {
        let strings = strings
        let locale = locale
        return LazyVStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            ForEach(items) { item in
                listButton(item.macBrowseRow(in: strings, locale: locale))
            }
        }
    }

    private func listButton(_ row: MacBrowseRowModel) -> some View {
        Button {
            onOpen(row.target)
        } label: {
            MacBrowseResultListRow(data: row.data, client: client)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusable(interactions: [.activate, .edit])
        .focused($focusedID, equals: row.id)
        .focusEffectDisabled()
        .overlay {
            focusRing(active: focusedID == row.id, cornerRadius: MarinerRadius.medium)
        }
        .contentShape(Rectangle())
        .contextMenu {
            openDetailsMenu(row)
        }
        .accessibilityLabel(row.data.accessibilityLabel)
        .accessibilityHint(strings.openDetails(row.data.title))
        .onKeyPress(.leftArrow) { handleMove(row.id, .left) }
        .onKeyPress(.rightArrow) { handleMove(row.id, .right) }
        .onKeyPress(.upArrow) { handleMove(row.id, .up) }
        .onKeyPress(.downArrow) { handleMove(row.id, .down) }
        .onKeyPress(keys: [.space, .return], phases: .down) { _ in
            onOpen(row.target)
            return .handled
        }
    }

    private func openDetailsMenu(_ row: MacBrowseRowModel) -> some View {
        Button {
            onOpen(row.target)
        } label: {
            Label(strings.openDetails(row.data.title), systemImage: "info.circle")
        }
    }

    private func handleMove(
        _ currentID: String,
        _ direction: MacBrowseFocusDirection
    ) -> KeyPress.Result {
        let adjusted = MacBrowseFocusNavigator.adjusted(
            direction,
            isRightToLeft: layoutDirection == .rightToLeft
        )
        if let next = MacBrowseFocusNavigator.destination(
            from: currentID,
            direction: adjusted,
            ids: ids,
            columns: isListView ? 1 : columns
        ) {
            scrollProxy?.scrollTo(next)
            focusedID = next
            return .handled
        }
        // A focused final row can be fully visible with the scroll marker
        // still below the viewport. Only a forward key may request a page.
        guard adjusted == .down || adjusted == .right, let pagination else { return .ignored }
        switch pagination.state {
        case .hidden:
            return .ignored
        case let .automatic(_, isLoading):
            if !isLoading { pagination.load() }
        case .failed, .stalled:
            retryOrigin = currentID
            retryFocused = true
        }
        return .handled
    }

    @ViewBuilder
    private func focusRing(active: Bool, cornerRadius: CGFloat) -> some View {
        if active {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    MarinerPalette.accent.opacity(layout.focus.ringOpacity),
                    lineWidth: layout.focus.ringWidth
                )
                .allowsHitTesting(false)
        }
    }
}

/// List companion to the poster card for the macOS grid/list toolbar toggle.
private struct MacBrowseResultListRow: View {
    let data: MacLibraryPosterData
    let client: MarinerClient
    @Environment(\.marinerLayout) private var layout

    private var thumbnailHeight: CGFloat {
        guard data.aspect > 0 else { return 84 }
        return min(max(56 / data.aspect, 56), 96)
    }

    var body: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.md) {
            Rectangle()
                .fill(MarinerPalette.surfaceContainerHigh)
                .frame(width: 56, height: thumbnailHeight)
                .overlay {
                    MacArtwork(client: client, path: data.artPath, rendition: .thumbnail)
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MarinerRadius.tiny, style: .continuous)
                        .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: 1)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(data.title)
                    .font(MarinerTypography.subheadlineSemibold)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = data.subtitle?.trimmedNonEmpty {
                    Text(subtitle)
                        .font(MarinerTypography.caption)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let progress = data.progress {
                    MacLibraryProgressLine(value: progress)
                        .frame(maxWidth: 120)
                        .padding(.top, 3)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .padding(layout.density.cardPadding)
        .frame(
            maxWidth: .infinity,
            minHeight: max(44, layout.targets.minimumTargetHeight),
            alignment: .leading
        )
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(
                    MarinerPalette.outlineVariant.opacity(0.35),
                    lineWidth: layout.focus.borderWidth
                )
        )
        .accessibilityElement(children: .combine)
    }
}
