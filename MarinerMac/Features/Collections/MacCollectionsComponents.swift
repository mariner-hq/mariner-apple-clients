import MarinerKit
import SwiftUI

/// Identifiable choice for localized menus and rule chips.
struct MacCollectionChoice: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
}

/// Wrapping layout for rule chips and action labels. Rows flow from the
/// leading edge and mirror naturally in right-to-left layouts. Children are
/// measured with the available width so long localized labels wrap instead of
/// clipping on narrow windows or at accessibility text sizes.
struct MacCollectionWrapLayout: Layout {
    var spacing: CGFloat = 8
    var mirrorForRightToLeft = false

    private struct Item {
        let size: CGSize
        let leading: CGFloat
    }

    private struct Row {
        let y: CGFloat
        let height: CGFloat
        let items: [Item]
    }

    private struct Metrics {
        let rows: [Row]
        let size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let limit = finiteWidth(proposal.width)
        return metrics(subviews: subviews, maxWidth: limit).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let limit = finiteWidth(proposal.width)
            ?? finiteWidth(bounds.width)
        let rows = metrics(subviews: subviews, maxWidth: limit).rows
        var index = 0
        for row in rows {
            for item in row.items {
                let x = mirrorForRightToLeft
                    ? bounds.maxX - item.leading - item.size.width
                    : bounds.minX + item.leading
                subviews[index].place(
                    at: CGPoint(x: x, y: bounds.minY + row.y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                index += 1
            }
        }
    }

    private func finiteWidth(_ width: CGFloat?) -> CGFloat? {
        guard let width, width.isFinite else { return nil }
        return max(0, width)
    }

    private func measuredSize(of subview: LayoutSubview, maxWidth: CGFloat?) -> CGSize {
        guard let maxWidth else {
            return subview.sizeThatFits(.unspecified)
        }
        var size = subview.sizeThatFits(
            ProposedViewSize(width: maxWidth, height: nil)
        )
        if size.width > maxWidth {
            size = subview.sizeThatFits(
                ProposedViewSize(width: maxWidth, height: nil)
            )
            size.width = maxWidth
        }
        return size
    }

    private func metrics(subviews: Subviews, maxWidth: CGFloat?) -> Metrics {
        var rows: [Row] = []
        var currentItems: [Item] = []
        var leading: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widestRow: CGFloat = 0

        func flushRow() {
            guard !currentItems.isEmpty else { return }
            rows.append(Row(y: y, height: rowHeight, items: currentItems))
            widestRow = max(widestRow, leading > 0 ? leading - spacing : 0)
            y += rowHeight + spacing
            currentItems = []
            leading = 0
            rowHeight = 0
        }

        for subview in subviews {
            let size = measuredSize(of: subview, maxWidth: maxWidth)
            if let maxWidth, !currentItems.isEmpty, leading + size.width > maxWidth {
                flushRow()
            }
            currentItems.append(Item(size: size, leading: leading))
            leading += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        flushRow()

        let height = rows.isEmpty ? 0 : max(0, y - spacing)
        let width = maxWidth.map { min($0, widestRow) } ?? widestRow
        return Metrics(rows: rows, size: CGSize(width: width, height: height))
    }
}

/// Direction-aware wrapper around `MacCollectionWrapLayout`.
struct MacCollectionFlow<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        MacCollectionWrapLayout(
            spacing: spacing,
            mirrorForRightToLeft: direction == .rightToLeft
        ) {
            content()
        }
    }
}

/// Primary or outline action used across the Collections destination. Wraps
/// the shared Home focusable button so keyboard focus rings, Reduce Motion
/// and theme target heights stay consistent with the rest of the shell.
struct MacCollectionActionButton: View {
    let title: String
    var symbol: String?
    var primary = true
    var expands = false
    var isBusy = false
    var isEnabled = true
    let accessibilityLabel: String
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        MacHomeFocusableButton(
            accessibilityLabel: accessibilityLabel,
            action: action
        ) {
            HStack(alignment: .center, spacing: MarinerSpacing.sm) {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(primary ? MarinerPalette.onPrimary : MarinerPalette.accent)
                        .accessibilityHidden(true)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(MarinerTypography.iconBody)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(MarinerTypography.bodySemibold)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }
            .foregroundStyle(primary ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
            .padding(.horizontal, layout.density.cardPadding + MarinerSpacing.xs)
            .frame(
                maxWidth: expands || typeSize.isAccessibilitySize ? .infinity : nil,
                minHeight: max(44, layout.targets.minimumTargetHeight)
            )
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(primary ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh)
            )
            .overlay {
                if !primary {
                    RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                        .stroke(
                            MarinerPalette.outlineVariant.opacity(0.8),
                            lineWidth: layout.focus.borderWidth
                        )
                }
            }
            .opacity(isEnabled ? 1 : 0.55)
        }
        .disabled(!isEnabled || isBusy)
    }
}

/// 44pt icon button with a localized accessible label and tooltip.
struct MacCollectionIconButton: View {
    let symbol: String
    let label: String
    var isDestructive = false
    var isEnabled = true
    let action: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Button(role: isDestructive ? .destructive : nil, action: action) {
            Image(systemName: symbol)
                .font(MarinerTypography.iconBody)
                .foregroundStyle(isDestructive ? MarinerPalette.error : MarinerPalette.textFoam)
                .frame(
                    minWidth: max(44, layout.targets.minimumTargetHeight),
                    minHeight: max(44, layout.targets.minimumTargetHeight)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Ellipsis menu trigger with a label naming the affected collection or
/// playlist.
struct MacCollectionMenu<Content: View>: View {
    let accessibilityLabel: String
    @ViewBuilder let content: () -> Content
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        Menu {
            content()
        } label: {
            Image(systemName: "ellipsis")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.textMuted)
                .frame(
                    minWidth: max(44, layout.targets.minimumTargetHeight),
                    minHeight: max(44, layout.targets.minimumTargetHeight)
                )
                .contentShape(Rectangle())
        }
        .accessibilityLabel(accessibilityLabel)
        .help(accessibilityLabel)
    }
}

/// Outline back control used by local collection and smart playlist detail
/// presentations.
struct MacCollectionBackButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "chevron.backward")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(MacLibrarySecondaryButtonStyle())
        .accessibilityLabel(title)
    }
}

/// Toolbar view-mode toggle sharing localized grid/list action labels.
struct MacCollectionViewToggleButton: View {
    @MarinerStrings private var strings
    @Binding var mode: MacCollectionViewMode

    var body: some View {
        MacCollectionIconButton(
            symbol: mode == .list ? "square.grid.2x2" : "list.bullet",
            label: mode == .list ? strings.browse.gridView : strings.browse.listView
        ) {
            mode = mode.toggled
        }
    }
}

/// Client-side overview sort menu: name or item count, ascending or
/// descending.
struct MacCollectionOverviewSortMenu: View {
    @MarinerStrings private var strings
    @Binding var sort: CollectionOverviewSort

    var body: some View {
        Menu {
            ForEach(CollectionOverviewSortField.allCases) { field in
                Button {
                    sort.field = field
                } label: {
                    let title = MacCollectionsPresentation.sortFieldTitle(field, strings: strings)
                    if sort.field == field {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
            Divider()
            ForEach(CollectionOverviewSortDirection.allCases) { direction in
                Button {
                    sort.direction = direction
                } label: {
                    let title = MacCollectionsPresentation.sortDirectionTitle(direction, strings: strings)
                    if sort.direction == direction {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(MarinerTypography.iconBody)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(strings.browse.sort)
        .accessibilityValue(MacCollectionsPresentation.sortAccessibilityValue(sort, strings: strings))
    }
}

/// Sheet header with title, optional subtitle and a 44pt close control.
struct MacCollectionsSheetHeader: View {
    @MarinerStrings private var strings
    let title: String
    var subtitle: String?
    let onClose: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = subtitle?.trimmedNonEmpty {
                    Text(subtitle)
                        .font(MarinerTypography.footnote)
                        .foregroundStyle(MarinerPalette.textMuted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            MacCollectionIconButton(
                symbol: "xmark",
                label: strings.common.close,
                action: onClose
            )
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.top, layout.density.rowSpacing)
        .padding(.bottom, MarinerSpacing.xs)
    }
}

/// Plain text field with the shared surface, semantic type and focus ring.
struct MacCollectionTextField: View {
    let placeholder: String
    @Binding var text: String
    let accessibilityLabel: String
    var onSubmit: (() -> Void)?
    @Environment(\.marinerLayout) private var layout
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(MarinerTypography.body)
            .foregroundStyle(MarinerPalette.textFoam)
            .tint(MarinerPalette.accent)
            .autocorrectionDisabled()
            .focused($isFocused)
            .padding(.horizontal, MarinerSpacing.md)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(MarinerPalette.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .stroke(
                        isFocused
                            ? MarinerPalette.accent.opacity(layout.focus.ringOpacity)
                            : MarinerPalette.outlineVariant.opacity(0.7),
                        lineWidth: isFocused ? layout.focus.ringWidth : layout.focus.borderWidth
                    )
            )
            .accessibilityLabel(accessibilityLabel)
            .onSubmit { onSubmit?() }
    }
}

/// Small sheet for creating or renaming a manual collection.
struct MacCollectionNameSheet: View {
    @MarinerStrings private var strings
    let title: String
    let initialName: String
    let confirmTitle: String
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var name: String

    init(
        title: String,
        initialName: String,
        confirmTitle: String,
        onConfirm: @escaping (String) -> Void
    ) {
        self.title = title
        self.initialName = initialName
        self.confirmTitle = confirmTitle
        self.onConfirm = onConfirm
        _name = State(initialValue: initialName)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.density.rowSpacing) {
            MacCollectionsSheetHeader(title: title, onClose: { dismiss() })
            VStack(alignment: .leading, spacing: layout.density.textSpacing) {
                Text(strings.collections.nameLabel)
                    .font(MarinerTypography.captionSemibold)
                    .foregroundStyle(MarinerPalette.textMuted)
                MacCollectionTextField(
                    placeholder: strings.collections.namePlaceholder,
                    text: $name,
                    accessibilityLabel: strings.collections.nameLabel,
                    onSubmit: confirm
                )
            }
            .padding(.horizontal, layout.density.screenMargin)
            footerActions
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.bottom, layout.density.rowSpacing)
        }
        .frame(minWidth: 380, idealWidth: 440)
        .background(MarinerPalette.background)
    }

    @ViewBuilder
    private var footerActions: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                confirmButton(expands: true)
                cancelButton(expands: true)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: MarinerSpacing.sm) {
                    Spacer(minLength: 0)
                    cancelButton(expands: false)
                    confirmButton(expands: false)
                }
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    confirmButton(expands: true)
                    cancelButton(expands: true)
                }
            }
        }
    }

    private func cancelButton(expands: Bool) -> some View {
        MacCollectionActionButton(
            title: strings.collections.cancel,
            primary: false,
            expands: expands,
            accessibilityLabel: strings.collections.cancel,
            action: { dismiss() }
        )
    }

    private func confirmButton(expands: Bool) -> some View {
        MacCollectionActionButton(
            title: confirmTitle,
            primary: true,
            expands: expands,
            isEnabled: !trimmedName.isEmpty,
            accessibilityLabel: confirmTitle,
            action: confirm
        )
    }

    private func confirm() {
        let trimmed = trimmedName
        guard !trimmed.isEmpty else { return }
        onConfirm(trimmed)
        dismiss()
    }
}
