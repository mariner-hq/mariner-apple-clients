import MarinerKit
import SwiftUI

/// Native macOS compound sort editor over every verified server sort field
/// and direction. The shared `BrowseSortDraft` owns duplicate-field
/// prevention, direction toggles, tiebreaker order and reset.
struct MacBrowseSortSheet: View {
    @MarinerStrings private var strings
    let onApply: ([BrowseSort]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: BrowseSortDraft

    init(
        sorts: [BrowseSort],
        defaultSort: BrowseSort,
        onApply: @escaping ([BrowseSort]) -> Void
    ) {
        self.onApply = onApply
        _draft = State(initialValue: BrowseSortDraft(sorts: sorts, defaultSort: defaultSort))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            ScrollView {
                VStack(alignment: .leading, spacing: layout.density.rowSpacing + 4) {
                    ForEach(Array(draft.sorts.enumerated()), id: \.element) { index, sort in
                        levelRow(sort, index: index)
                    }
                    actions
                }
                .padding(.horizontal, layout.density.screenMargin)
                .padding(.vertical, layout.density.rowSpacing)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            Divider()
                .overlay(MarinerPalette.outlineVariant.opacity(0.35))
            footer
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 520)
        .background(MarinerPalette.background)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.sm) {
            Text(strings.browse.sortTitles)
                .font(MarinerTypography.itemTitle)
                .foregroundStyle(MarinerPalette.textFoam)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            MacBrowseIconButton(
                icon: "xmark",
                label: strings.common.close,
                tint: MarinerPalette.textFoam
            ) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.vertical, MarinerSpacing.md)
    }

    private func levelRow(_ sort: BrowseSort, index: Int) -> some View {
        let levelLabel = index == 0 ? strings.browse.sortPrimary : strings.browse.sortThenBy
        let fieldLabel = sort.field.label(in: strings)
        let directionLabel = sort.direction.label(in: strings)
        let fields = draft.availableFields(at: index)
        return VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            Text(levelLabel)
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
                    fieldMenu(sort: sort, levelLabel: levelLabel, fields: fields, index: index)
                    directionButton(directionLabel: directionLabel, fieldLabel: fieldLabel, index: index)
                    removeButton(index: index)
                }
            } else {
                HStack(spacing: MarinerSpacing.sm) {
                    fieldMenu(sort: sort, levelLabel: levelLabel, fields: fields, index: index)
                    directionButton(directionLabel: directionLabel, fieldLabel: fieldLabel, index: index)
                    removeButton(index: index)
                }
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: layout.focus.borderWidth)
        )
    }

    private func fieldMenu(
        sort: BrowseSort,
        levelLabel: String,
        fields: [BrowseSortField],
        index: Int
    ) -> some View {
        Menu {
            ForEach(fields) { field in
                Button {
                    draft.setField(field, at: index)
                } label: {
                    if field == sort.field {
                        Label(field.label(in: strings), systemImage: "checkmark")
                    } else {
                        Text(field.label(in: strings))
                    }
                }
            }
        } label: {
            MacBrowseMenuLabel(title: sort.field.label(in: strings))
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(levelLabel)
        .accessibilityValue(sort.field.label(in: strings))
    }

    private func directionButton(
        directionLabel: String,
        fieldLabel: String,
        index: Int
    ) -> some View {
        let direction = draft.sorts[index].direction
        return Button {
            draft.toggleDirection(at: index)
        } label: {
            HStack(spacing: MarinerSpacing.sm) {
                Image(systemName: direction == .asc ? "arrow.up" : "arrow.down")
                    .font(MarinerTypography.captionSemibold)
                    .accessibilityHidden(true)
                Text(directionLabel)
                    .font(MarinerTypography.footnoteSemibold)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(MarinerPalette.textFoam)
            .padding(.horizontal, MarinerSpacing.md)
            .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .fill(MarinerPalette.surfaceContainerHigh)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                    .stroke(MarinerPalette.outlineVariant.opacity(0.5), lineWidth: layout.focus.borderWidth)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(directionLabel)
        .accessibilityHint(fieldLabel)
    }

    @ViewBuilder
    private func removeButton(index: Int) -> some View {
        if draft.canRemove(at: index) {
            MacBrowseIconButton(
                icon: "xmark",
                label: strings.browse.removeSort,
                tint: MarinerPalette.error
            ) {
                draft.remove(at: index)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Button {
                draft.addTiebreaker()
            } label: {
                Label(strings.browse.addTiebreaker, systemImage: "plus")
            }
            .buttonStyle(MacLibrarySecondaryButtonStyle())
            .disabled(!draft.canAddTiebreaker)
            .accessibilityLabel(strings.browse.addTiebreaker)

            Button {
                draft.reset()
            } label: {
                Text(strings.preferences.reset)
            }
            .buttonStyle(MacLibrarySecondaryButtonStyle())
            .disabled(draft.sorts == [draft.defaultSort])
            .accessibilityLabel(strings.preferences.reset)
            Spacer(minLength: 0)
        }
    }

    private var footer: some View {
        HStack(spacing: MarinerSpacing.sm) {
            Spacer(minLength: 0)
            Button(strings.collections.cancel) {
                dismiss()
            }
            .buttonStyle(MacLibrarySecondaryButtonStyle())
            .accessibilityLabel(strings.collections.cancel)
            .keyboardShortcut(.cancelAction)

            Button(strings.browse.apply) {
                onApply(draft.appliedSorts)
                dismiss()
            }
            .buttonStyle(MacBrowsePrimaryButtonStyle())
            .accessibilityLabel(strings.browse.apply)
        }
        .padding(.horizontal, layout.density.screenMargin)
        .padding(.vertical, MarinerSpacing.md)
    }
}
