import Foundation
import MarinerKit

extension MacBrowseFilterNodeDraft {
    var clauseCount: Int {
        switch self {
        case .clause:
            return 1
        case let .group(group):
            return group.clauseCount
        }
    }
}

extension MacBrowseFilterGroupDraft {
    var clauseCount: Int {
        children.reduce(0) { $0 + $1.clauseCount }
    }
}

/// Recursive mutation and traversal helpers for the macOS filter tree.
enum MacBrowseFilterTree {
    static func mutateGroup(
        groupID: UUID,
        in root: inout MacBrowseFilterGroupDraft,
        body: (inout MacBrowseFilterGroupDraft) -> Void
    ) {
        if root.id == groupID {
            body(&root)
            return
        }
        for index in root.children.indices {
            mutateGroup(groupID: groupID, in: &root.children[index], body: body)
        }
    }

    private static func mutateGroup(
        groupID: UUID,
        in node: inout MacBrowseFilterNodeDraft,
        body: (inout MacBrowseFilterGroupDraft) -> Void
    ) {
        guard case var .group(group) = node else { return }
        if group.id == groupID {
            body(&group)
            node = .group(group)
            return
        }
        for index in group.children.indices {
            mutateGroup(groupID: groupID, in: &group.children[index], body: body)
        }
        node = .group(group)
    }

    static func mutateClause(
        clauseID: UUID,
        in root: inout MacBrowseFilterGroupDraft,
        transform: (inout MacBrowseFilterClauseDraft) -> Void
    ) {
        for index in root.children.indices {
            mutateClause(clauseID: clauseID, in: &root.children[index], transform: transform)
        }
    }

    private static func mutateClause(
        clauseID: UUID,
        in node: inout MacBrowseFilterNodeDraft,
        transform: (inout MacBrowseFilterClauseDraft) -> Void
    ) {
        switch node {
        case var .clause(clause):
            guard clause.id == clauseID else { return }
            transform(&clause)
            node = .clause(clause)
        case var .group(group):
            for index in group.children.indices {
                mutateClause(clauseID: clauseID, in: &group.children[index], transform: transform)
            }
            node = .group(group)
        }
    }

    static func remove(
        id: UUID,
        from root: inout MacBrowseFilterGroupDraft
    ) -> Bool {
        var removed = false
        var kept: [MacBrowseFilterNodeDraft] = []
        for var child in root.children {
            if child.id == id {
                removed = true
                continue
            }
            if remove(id: id, from: &child) { removed = true }
            kept.append(child)
        }
        root.children = kept
        return removed
    }

    private static func remove(
        id: UUID,
        from node: inout MacBrowseFilterNodeDraft
    ) -> Bool {
        guard case var .group(group) = node else { return false }
        var removed = false
        var kept: [MacBrowseFilterNodeDraft] = []
        for var child in group.children {
            if child.id == id {
                removed = true
                continue
            }
            if remove(id: id, from: &child) { removed = true }
            kept.append(child)
        }
        group.children = kept
        node = .group(group)
        return removed
    }

    static func removeField(
        _ field: SmartPlaylistRuleField,
        from root: inout MacBrowseFilterGroupDraft
    ) {
        root.children.removeAll { child in
            if case let .clause(clause) = child { return clause.field == field }
            return false
        }
        for index in root.children.indices {
            removeField(field, from: &root.children[index])
        }
    }

    private static func removeField(
        _ field: SmartPlaylistRuleField,
        from node: inout MacBrowseFilterNodeDraft
    ) {
        guard case var .group(group) = node else { return }
        group.children.removeAll { child in
            if case let .clause(clause) = child { return clause.field == field }
            return false
        }
        for index in group.children.indices {
            removeField(field, from: &group.children[index])
        }
        node = .group(group)
    }

    static func pruneEmptyNestedGroups(_ root: inout MacBrowseFilterGroupDraft) {
        for index in root.children.indices {
            pruneEmptyNestedGroups(&root.children[index])
        }
        root.children.removeAll { child in
            if case let .group(nested) = child { return nested.children.isEmpty }
            return false
        }
    }

    private static func pruneEmptyNestedGroups(_ node: inout MacBrowseFilterNodeDraft) {
        guard case var .group(group) = node else { return }
        for index in group.children.indices {
            pruneEmptyNestedGroups(&group.children[index])
        }
        group.children.removeAll { child in
            if case let .group(nested) = child { return nested.children.isEmpty }
            return false
        }
        node = .group(group)
    }

    static func depth(
        ofGroup groupID: UUID,
        in root: MacBrowseFilterGroupDraft
    ) -> Int? {
        if root.id == groupID { return 0 }
        for child in root.children {
            if let childDepth = depth(ofGroup: groupID, in: child) {
                return childDepth + 1
            }
        }
        return nil
    }

    private static func depth(
        ofGroup groupID: UUID,
        in node: MacBrowseFilterNodeDraft
    ) -> Int? {
        guard case let .group(group) = node else { return nil }
        if group.id == groupID { return 0 }
        for child in group.children {
            if let childDepth = depth(ofGroup: groupID, in: child) {
                return childDepth + 1
            }
        }
        return nil
    }

    static func findClause(
        id: UUID,
        in root: MacBrowseFilterGroupDraft
    ) -> MacBrowseFilterClauseDraft? {
        for child in root.children {
            if let found = findClause(id: id, in: child) { return found }
        }
        return nil
    }

    private static func findClause(
        id: UUID,
        in node: MacBrowseFilterNodeDraft
    ) -> MacBrowseFilterClauseDraft? {
        switch node {
        case let .clause(clause):
            return clause.id == id ? clause : nil
        case let .group(group):
            for child in group.children {
                if let found = findClause(id: id, in: child) { return found }
            }
            return nil
        }
    }

    static func findGroup(
        id: UUID,
        in root: MacBrowseFilterGroupDraft
    ) -> MacBrowseFilterGroupDraft? {
        if root.id == id { return root }
        for child in root.children {
            if let found = findGroup(id: id, in: child) { return found }
        }
        return nil
    }

    private static func findGroup(
        id: UUID,
        in node: MacBrowseFilterNodeDraft
    ) -> MacBrowseFilterGroupDraft? {
        guard case let .group(group) = node else { return nil }
        if group.id == id { return group }
        for child in group.children {
            if let found = findGroup(id: id, in: child) { return found }
        }
        return nil
    }

    static func ordinal(ofClause id: UUID, in root: MacBrowseFilterGroupDraft) -> Int? {
        var current = 0
        return ordinal(ofClause: id, in: root, current: &current)
    }

    private static func ordinal(
        ofClause id: UUID,
        in root: MacBrowseFilterGroupDraft,
        current: inout Int
    ) -> Int? {
        for child in root.children {
            if let found = ordinal(ofClause: id, in: child, current: &current) {
                return found
            }
        }
        return nil
    }

    private static func ordinal(
        ofClause id: UUID,
        in node: MacBrowseFilterNodeDraft,
        current: inout Int
    ) -> Int? {
        switch node {
        case let .clause(clause):
            current += 1
            return clause.id == id ? current : nil
        case let .group(group):
            for child in group.children {
                if let found = ordinal(ofClause: id, in: child, current: &current) {
                    return found
                }
            }
            return nil
        }
    }

    static func forEachClause(
        in root: MacBrowseFilterGroupDraft,
        _ body: (MacBrowseFilterClauseDraft) -> Void
    ) {
        for child in root.children {
            forEachClause(in: child, body)
        }
    }

    private static func forEachClause(
        in node: MacBrowseFilterNodeDraft,
        _ body: (MacBrowseFilterClauseDraft) -> Void
    ) {
        switch node {
        case let .clause(clause):
            body(clause)
        case let .group(group):
            for child in group.children {
                forEachClause(in: child, body)
            }
        }
    }

    static func displayRows(in root: MacBrowseFilterGroupDraft) -> [MacBrowseFilterRow] {
        var rows: [MacBrowseFilterRow] = []
        var ordinal = 0
        appendRows(
            group: root,
            depth: 0,
            isRoot: true,
            groupNumber: nil,
            ordinal: &ordinal,
            into: &rows
        )
        return rows
    }

    private static func appendRows(
        group: MacBrowseFilterGroupDraft,
        depth: Int,
        isRoot: Bool,
        groupNumber: Int?,
        ordinal: inout Int,
        into rows: inout [MacBrowseFilterRow]
    ) {
        rows.append(MacBrowseFilterRow(
            id: group.id,
            kind: .group(
                group: group,
                depth: depth,
                isRoot: isRoot,
                groupNumber: groupNumber
            )
        ))
        for (index, child) in group.children.enumerated() {
            switch child {
            case let .clause(clause):
                ordinal += 1
                rows.append(MacBrowseFilterRow(
                    id: clause.id,
                    kind: .clause(clause: clause, depth: depth + 1, ordinal: ordinal)
                ))
            case let .group(nested):
                appendRows(
                    group: nested,
                    depth: depth + 1,
                    isRoot: false,
                    groupNumber: index + 1,
                    ordinal: &ordinal,
                    into: &rows
                )
            }
        }
    }
}
