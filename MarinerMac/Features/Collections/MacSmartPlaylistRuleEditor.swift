import MarinerKit
import SwiftUI

/// Lookup options shared by every clause editor in one smart playlist draft.
struct MacRuleEditorOptions: Sendable {
    let genres: [MacCollectionChoice]
    let libraries: [MacCollectionChoice]
    let personNames: [String: String]
    let peopleResults: [Person]
}

let macSmartPlaylistContentRatings = [
    "G", "PG", "PG-13", "R", "NC-17", "TV-Y", "TV-Y7", "TV-G", "TV-PG", "TV-14", "TV-MA",
]

/// Recursive AND/OR rule group editor. The root cannot be removed; nested
/// groups expose match mode, removal, clauses and deeper groups within the
/// server's depth budget.
struct MacRuleGroupEditorView: View {
    @MarinerStrings private var strings
    let group: SmartPlaylistRuleGroup
    let depth: Int
    let isRoot: Bool
    let groupNumber: Int?
    let options: MacRuleEditorOptions
    @Binding var draft: SmartPlaylistDraft
    @Binding var personQuery: String
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack(alignment: .center, spacing: MarinerSpacing.sm) {
                matchModeControl
                Spacer(minLength: 0)
                if !isRoot {
                    MacCollectionIconButton(
                        symbol: "trash",
                        label: strings.collections.removeGroup
                    ) {
                        draft.removeNode(id: group.id)
                    }
                }
            }
            ForEach(Array(group.children.enumerated()), id: \.element.id) { index, node in
                MacRuleNodeEditorView(
                    node: node,
                    index: index + 1,
                    depth: depth,
                    options: options,
                    draft: $draft,
                    personQuery: $personQuery
                )
            }
            MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
                addButton(title: strings.collections.addRule, symbol: "plus") {
                    draft.addClause(toGroup: group.id)
                }
                if depth < SmartPlaylistDraft.maximumGroupDepth {
                    addButton(title: strings.collections.addGroup, symbol: "folder.badge.plus") {
                        _ = draft.addGroup(toGroup: group.id)
                    }
                }
            }
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(isRoot ? MarinerPalette.surfaceContainer : MarinerPalette.surfaceContainerHigh)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.outlineVariant.opacity(0.35), lineWidth: layout.focus.borderWidth)
        )
    }

    private var matchModeControl: some View {
        let label = groupNumber.map(strings.groupToggleLabel) ?? strings.collections.ruleRootToggle
        return MacBrowseFlowLayout(spacing: 4) {
            matchButton(
                strings.collections.matchAll,
                selected: group.conjunction == .and,
                label: label
            ) {
                draft.setConjunction(groupID: group.id, conjunction: .and)
            }
            matchButton(
                strings.collections.matchAny,
                selected: group.conjunction == .or,
                label: label
            ) {
                draft.setConjunction(groupID: group.id, conjunction: .or)
            }
        }
    }

    private func matchButton(
        _ title: String,
        selected: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(selected ? MarinerPalette.onPrimary : MarinerPalette.textFoam)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, MarinerSpacing.md)
                .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                .background(
                    Capsule().fill(
                        selected ? MarinerPalette.accent : MarinerPalette.surfaceContainer
                    )
                )
                .overlay(
                    Capsule().stroke(
                        selected ? MarinerPalette.accent : MarinerPalette.outlineVariant.opacity(0.5),
                        lineWidth: layout.focus.borderWidth
                    )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel("\(label), \(title)")
    }

    private func addButton(
        title: String,
        symbol: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(MarinerTypography.footnoteSemibold)
                .foregroundStyle(MarinerPalette.accent)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, MarinerSpacing.sm)
                .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// One rule tree node rendered as a concrete clause, nested group or opaque
/// row instead of type-erased views.
struct MacRuleNodeEditorView: View {
    let node: SmartPlaylistRuleNode
    let index: Int
    let depth: Int
    let options: MacRuleEditorOptions
    @Binding var draft: SmartPlaylistDraft
    @Binding var personQuery: String

    var body: some View {
        switch node.kind {
        case let .clause(clause):
            MacRuleClauseEditorView(
                nodeID: node.id,
                clause: clause,
                index: index,
                options: options,
                draft: $draft,
                personQuery: $personQuery
            )
        case let .group(nested):
            MacRuleGroupEditorView(
                group: nested,
                depth: depth + 1,
                isRoot: false,
                groupNumber: index,
                options: options,
                draft: $draft,
                personQuery: $personQuery
            )
        case .opaque:
            MacRuleOpaqueRow(index: index) {
                draft.removeNode(id: node.id)
            }
        }
    }
}

/// One editable clause: field menu, compatible operator menu and the value
/// control for the field's verified value kind.
struct MacRuleClauseEditorView: View {
    @MarinerStrings private var strings
    let nodeID: UUID
    let clause: SmartPlaylistRuleClause
    let index: Int
    let options: MacRuleEditorOptions
    @Binding var draft: SmartPlaylistDraft
    @Binding var personQuery: String
    @Environment(\.marinerLayout) private var layout

    private var spec: SmartPlaylistFieldSpec { clause.field.spec }

    private var operatorOptions: [SmartPlaylistFilterOperator] {
        let base = spec.operators
        guard !base.isEmpty else { return [] }
        var choices = base
        if !choices.contains(clause.filterOperator) {
            choices.insert(clause.filterOperator, at: 0)
        }
        return choices.count > 1 ? choices : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
                fieldMenu
                if !operatorOptions.isEmpty {
                    operatorMenu
                }
                MacCollectionIconButton(
                    symbol: "trash",
                    label: strings.removeRuleLabel(index)
                ) {
                    draft.removeNode(id: nodeID)
                }
            }
            MacRuleClauseValueView(
                clause: clause,
                index: index,
                options: options,
                personQuery: $personQuery
            ) { updated in
                draft.updateClause(id: nodeID, clause: updated)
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
                .stroke(MarinerPalette.outlineVariant.opacity(0.3), lineWidth: layout.focus.borderWidth)
        )
    }

    private var fieldMenu: some View {
        Menu {
            ForEach(SmartPlaylistRuleField.allCases) { field in
                Button {
                    draft.updateClause(id: nodeID, clause: field.makeClause())
                } label: {
                    let title = strings.smartPlaylistFieldLabel(field)
                    if field == clause.field {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            menuLabel(strings.smartPlaylistFieldLabel(clause.field))
        }
        .accessibilityLabel(strings.ruleFieldLabel(index))
    }

    private var operatorMenu: some View {
        Menu {
            ForEach(operatorOptions) { option in
                Button {
                    var updated = clause
                    updated.filterOperator = option
                    draft.updateClause(id: nodeID, clause: updated)
                } label: {
                    let title = strings.smartPlaylistOperatorLabel(option)
                    if option == clause.filterOperator {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            menuLabel(strings.smartPlaylistOperatorLabel(clause.filterOperator))
        }
        .accessibilityLabel(strings.ruleOperatorLabel(index))
    }

    private func menuLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.up.chevron.down")
                .font(MarinerTypography.caption)
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityHidden(true)
        }
        .font(MarinerTypography.subheadlineSemibold)
        .foregroundStyle(MarinerPalette.textFoam)
        .padding(.horizontal, MarinerSpacing.md)
        .frame(minHeight: max(44, layout.targets.minimumTargetHeight))
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.chip, style: .continuous)
                .fill(MarinerPalette.surfaceContainerHigh)
        )
    }
}

/// Stored rule shape the client does not model. It stays visible and is
/// written back verbatim unless the viewer explicitly removes it.
struct MacRuleOpaqueRow: View {
    @MarinerStrings private var strings
    let index: Int
    let onRemove: () -> Void
    @Environment(\.marinerLayout) private var layout

    var body: some View {
        HStack(alignment: .center, spacing: MarinerSpacing.sm) {
            Text(strings.collections.ruleUnsupported)
                .font(MarinerTypography.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            MacCollectionIconButton(
                symbol: "trash",
                label: strings.removeRuleLabel(index),
                action: onRemove
            )
        }
        .padding(layout.density.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.surfaceContainer)
        )
    }
}
