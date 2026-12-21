import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private func validValue(for field: SmartPlaylistRuleField) -> (text: String, list: [String], bool: Bool, provider: String, metric: String) {
    switch field.spec.control {
    case .text:
        let text: String
        switch field {
        case .title: text = "Dune"
        case .company: text = "A24"
        case .network: text = "HBO"
        case .originalLanguage: text = "en"
        case .country: text = "US"
        default: text = "value"
        }
        return (text, [], false, "tmdb", "user_rating")
    case .number:
        let text: String
        switch field {
        case .addedWithinDays: text = "7"
        case .runtime, .releaseDate: text = "120"
        case .marinerScore: text = "80"
        default: text = "2020"
        }
        return (text, [], false, "tmdb", "user_rating")
    case .float:
        return ("7.5", [], false, "tmdb", "user_rating")
    case .bool:
        return ("", [], field == .watched, "tmdb", "user_rating")
    case .list:
        let list: [String]
        switch field {
        case .kind: list = ["movie"]
        case .genre: list = ["g1"]
        case .contentRating: list = ["PG-13"]
        case .library: list = ["lib-1"]
        default: list = ["value"]
        }
        return ("", list, false, "tmdb", "user_rating")
    case .person:
        return ("", ["p1"], false, "tmdb", "user_rating")
    case .providerScore:
        return ("80", [], false, "tmdb", "user_rating")
    }
}

private func deepBoundaryDraft(
    nestedGroupCount: Int,
    multiChildRoot: Bool
) -> MacBrowseFilterDraft {
    var draft = MacBrowseFilterDraft()
    let rootID = draft.root.id
    if multiChildRoot, let extra = draft.addClause(toGroup: rootID, field: .title) {
        draft.updateClause(id: extra) { $0.text = "Boundary" }
    }
    var parent = rootID
    for _ in 0..<nestedGroupCount {
        guard let next = draft.addGroup(toGroup: parent) else { break }
        parent = next
    }
    for row in draft.displayRows() {
        guard case let .clause(clause, _, _) = row.kind else { continue }
        draft.updateClause(id: clause.id) { clause in
            if clause.field == .title { clause.text = "value" }
        }
    }
    return draft
}

private func filledDraft(
    field: SmartPlaylistRuleField,
    op: SmartPlaylistFilterOperator? = nil
) -> (draft: MacBrowseFilterDraft, clauseID: UUID) {
    var draft = MacBrowseFilterDraft()
    let id = draft.addClause(toGroup: draft.root.id, field: field)
    guard let clauseID = id else {
        return (draft, UUID())
    }
    let values = validValue(for: field)
    draft.updateClause(id: clauseID) { clause in
        clause.text = values.text
        clause.list = values.list
        clause.bool = values.bool
        clause.provider = values.provider
        clause.metric = values.metric
        if let op {
            clause.setOperator(op)
        }
    }
    return (draft, clauseID)
}

private func encodeObject<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite("Mac browse filter draft")
struct MacBrowseFilterDraftTests {
    @Test("empty draft compiles to no node and reset clears every field")
    func emptyAndReset() throws {
        var draft = MacBrowseFilterDraft()
        #expect(draft.isEmpty)
        #expect(draft.clauseCount == 0)
        #expect(draft.appliedCount == 0)
        #expect(draft.validationIssue() == nil)
        #expect(draft.appliedNode == nil)
        #expect(draft.chips(strings: .english).isEmpty)
        #expect(draft.displayRows().count == 1)

        let idCandidate = draft.addClause(toGroup: draft.root.id, field: .title)
        let id = try #require(idCandidate)
        #expect(draft.clauseCount == 1)
        #expect(draft.appliedCount == 0)
        #expect(draft.validationIssue() == .emptyValue(field: "title"))
        #expect(draft.appliedNode == nil)

        draft.updateClause(id: id) { $0.text = " Dune " }
        #expect(draft.validationIssue() == nil)
        #expect(draft.appliedCount == 1)
        let node = try #require(draft.appliedNode)
        let object = try encodeObject(node)
        #expect(object["kind"] as? String == "clause")
        #expect(object["field"] as? String == "title")
        #expect(object["operator"] as? String == "contains")
        let value = try #require(object["value"] as? [String: Any])
        #expect(value["type"] as? String == "text")
        #expect(value["value"] as? String == "Dune")

        draft.setConjunction(groupID: draft.root.id, conjunction: .or)
        draft.reset()
        #expect(draft.isEmpty)
        #expect(draft.root.conjunction == .and)
        #expect(draft.validationIssue() == nil)
        #expect(draft.appliedNode == nil)
    }

    @Test("recursive AND/OR groups compile into one deterministic server tree")
    func recursiveGroups() throws {
        var draft = MacBrowseFilterDraft()
        let rootID = draft.root.id
        let genreIDCandidate = draft.addClause(toGroup: rootID, field: .genre)
        let genreID = try #require(genreIDCandidate)
        draft.updateClause(id: genreID) { $0.list = ["drama"] }
        let nestedIDCandidate = draft.addGroup(toGroup: rootID)
        let nestedID = try #require(nestedIDCandidate)
        draft.setConjunction(groupID: nestedID, conjunction: .or)
        let titleID = try #require(draft.group(id: nestedID)?.children.first?.id)
        draft.updateClause(id: titleID) { $0.text = "Harbor" }
        let yearIDCandidate = draft.addClause(toGroup: nestedID, field: .year)
        let yearID = try #require(yearIDCandidate)
        draft.updateClause(id: yearID) { $0.text = "2020"; $0.setOperator(.lte) }

        let node = try #require(draft.appliedNode)
        let object = try encodeObject(node)
        #expect(object["kind"] as? String == "group")
        #expect(object["conjunction"] as? String == "and")
        let children = try #require(object["children"] as? [[String: Any]])
        #expect(children.count == 2)
        #expect(children[0]["field"] as? String == "genre")
        #expect(children[0]["operator"] as? String == "in")
        #expect(children[1]["kind"] as? String == "group")
        #expect(children[1]["conjunction"] as? String == "or")
        let nestedChildren = try #require(children[1]["children"] as? [[String: Any]])
        #expect(nestedChildren.count == 2)
        #expect(nestedChildren[0]["field"] as? String == "title")
        #expect(nestedChildren[0]["operator"] as? String == "contains")
        #expect(nestedChildren[1]["field"] as? String == "year")
        #expect(nestedChildren[1]["operator"] as? String == "lte")
        let yearValue = try #require(nestedChildren[1]["value"] as? [String: Any])
        #expect(yearValue["type"] as? String == "number")
        #expect(yearValue["value"] as? Int == 2020)

        #expect(node.validationIssue() == nil)
        let deterministic = JSONEncoder()
        deterministic.outputFormatting = [.sortedKeys]
        let firstEncoding = try deterministic.encode(node)
        let secondEncoding = try deterministic.encode(try #require(draft.appliedNode))
        #expect(firstEncoding == secondEncoding)

        draft.setConjunction(groupID: rootID, conjunction: .or)
        let rootObject = try encodeObject(try #require(draft.appliedNode))
        #expect(rootObject["conjunction"] as? String == "or")
    }

    @Test("composed validation includes the pinned kind filter without penalizing nonpinned or flattened trees")
    func composedBaseFilterDepthBoundary() throws {
        let base = LibrarySection.movie.filterNode
        let maxDepth = SmartPlaylistDraft.maximumGroupDepth

        let maxMultiChild = deepBoundaryDraft(
            nestedGroupCount: maxDepth,
            multiChildRoot: true
        )
        #expect(maxMultiChild.validationIssue() == nil)
        #expect(maxMultiChild.validationIssue(including: nil) == nil)
        #expect(maxMultiChild.composedNode(with: nil) == maxMultiChild.appliedNode)
        #expect(maxMultiChild.validationIssue(including: base) == .groupTooDeep)
        let viewer = try #require(maxMultiChild.appliedNode)
        #expect(
            maxMultiChild.composedNode(with: base)
                == .group(conjunction: "and", children: [base, viewer])
        )

        let justBelow = deepBoundaryDraft(
            nestedGroupCount: maxDepth - 1,
            multiChildRoot: true
        )
        #expect(justBelow.validationIssue() == nil)
        #expect(justBelow.validationIssue(including: base) == nil)

        let maxSingletonRoot = deepBoundaryDraft(
            nestedGroupCount: maxDepth,
            multiChildRoot: false
        )
        #expect(maxSingletonRoot.validationIssue() == nil)
        #expect(maxSingletonRoot.validationIssue(including: base) == nil)
        if case let .group(conjunction, children) = maxSingletonRoot.composedNode(with: base) {
            #expect(conjunction == "and")
            #expect(children.count == 2)
            #expect(children[0] == base)
            #expect(children[1] == maxSingletonRoot.appliedNode)
        } else {
            Issue.record("Expected wrapper group around pinned and viewer filters")
        }

        var invalid = maxMultiChild
        let firstClause = try #require(
            invalid.displayRows().compactMap { row -> UUID? in
                if case let .clause(clause, _, _) = row.kind { return clause.id }
                return nil
            }.first
        )
        invalid.updateClause(id: firstClause) { $0.text = "" }
        #expect(invalid.validationIssue() == .emptyValue(field: "title"))
        #expect(invalid.validationIssue(including: base) == .emptyValue(field: "title"))

        for locale in AppLocale.allCases {
            let message = BrowseFilterValidationIssue.groupTooDeep.localizedMessage(
                in: AppStrings.forLocale(locale)
            )
            #expect(
                !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(locale.rawValue)"
            )
        }
    }

    @Test("every verified field and supported operator compiles to a valid clause")
    func allFieldsAndOperators() throws {
        for field in SmartPlaylistRuleField.allCases {
            let base = filledDraft(field: field)
            #expect(
                base.draft.validationIssue() == nil,
                "base \(field.rawValue): \(String(describing: base.draft.validationIssue()))"
            )
            let node = try #require(base.draft.appliedNode, "\(field.rawValue)")
            #expect(node.validationIssue() == nil, "\(field.rawValue)")
            let clause = try #require(base.draft.clause(id: base.clauseID))
            #expect(
                MacBrowseFilterClauseDraft.supportedOperators(for: field)
                    .contains(clause.op),
                "\(field.rawValue)"
            )
            for op in MacBrowseFilterClauseDraft.supportedOperators(for: field) {
                let candidate = filledDraft(field: field, op: op)
                let candidateClause = try #require(candidate.draft.clause(id: candidate.clauseID))
                #expect(candidateClause.op == op, "\(field.rawValue) \(op.rawValue)")
                #expect(
                    candidate.draft.validationIssue() == nil,
                    "\(field.rawValue) \(op.rawValue): \(String(describing: candidate.draft.validationIssue()))"
                )
                let compiled = try #require(candidate.draft.appliedNode)
                #expect(compiled.validationIssue() == nil)
                let object = try encodeObject(compiled)
                #expect(object["field"] as? String == field.rawValue)
                #expect(object["operator"] as? String == op.rawValue)
            }
        }
    }

    @Test("validation reports malformed, out of range, empty and unsupported clauses")
    func validationIssues() throws {
        var emptyTitle = MacBrowseFilterDraft()
        let titleIDCandidate = emptyTitle.addClause(toGroup: emptyTitle.root.id, field: .title)
        let titleID = try #require(titleIDCandidate)
        #expect(emptyTitle.validationIssue() == .emptyValue(field: "title"))
        emptyTitle.updateClause(id: titleID) { $0.text = "   " }
        #expect(emptyTitle.validationIssue() == .emptyValue(field: "title"))

        var emptyGenre = MacBrowseFilterDraft()
        _ = emptyGenre.addClause(toGroup: emptyGenre.root.id, field: .genre)
        #expect(emptyGenre.validationIssue() == .emptyValue(field: "genre"))

        var badYear = MacBrowseFilterDraft()
        let yearIDCandidate = badYear.addClause(toGroup: badYear.root.id, field: .year)
        let yearID = try #require(yearIDCandidate)
        badYear.updateClause(id: yearID) { $0.text = "abc" }
        #expect(badYear.validationIssue() == .notANumber(field: "year"))
        badYear.updateClause(id: yearID) { $0.text = "2020.5" }
        #expect(badYear.validationIssue() == .notAWholeNumber(field: "year"))

        var negativeRuntime = MacBrowseFilterDraft()
        let runtimeIDCandidate = negativeRuntime.addClause(toGroup: negativeRuntime.root.id, field: .runtime)
        let runtimeID = try #require(runtimeIDCandidate)
        negativeRuntime.updateClause(id: runtimeID) { $0.text = "-5" }
        #expect(negativeRuntime.validationIssue() == .outOfRange(field: "runtime"))

        var zeroDays = MacBrowseFilterDraft()
        let daysIDCandidate = zeroDays.addClause(toGroup: zeroDays.root.id, field: .addedWithinDays)
        let daysID = try #require(daysIDCandidate)
        zeroDays.updateClause(id: daysID) { $0.text = "0" }
        #expect(zeroDays.validationIssue() == .outOfRange(field: "added_within_days"))

        var highScore = MacBrowseFilterDraft()
        let scoreIDCandidate = highScore.addClause(toGroup: highScore.root.id, field: .marinerScore)
        let scoreID = try #require(scoreIDCandidate)
        highScore.updateClause(id: scoreID) { $0.text = "101" }
        #expect(highScore.validationIssue() == .outOfRange(field: "mariner_score"))

        var badProvider = MacBrowseFilterDraft()
        let providerIDCandidate = badProvider.addClause(toGroup: badProvider.root.id, field: .providerScore)
        let providerID = try #require(providerIDCandidate)
        badProvider.updateClause(id: providerID) { $0.text = "150" }
        #expect(badProvider.validationIssue() == .outOfRange(field: "provider_score"))
        badProvider.updateClause(id: providerID) { $0.text = "80"; $0.metric = "bogus" }
        #expect(badProvider.validationIssue() == .invalidProviderScore)
        badProvider.updateClause(id: providerID) { $0.metric = "user_rating"; $0.provider = "  " }
        #expect(badProvider.validationIssue() == .invalidProviderScore)
        badProvider.updateClause(id: providerID) { $0.provider = "tmdb"; $0.text = "abc" }
        #expect(badProvider.validationIssue() == .notANumber(field: "provider_score"))

        var unsupported = MacBrowseFilterDraft()
        let kindIDCandidate = unsupported.addClause(toGroup: unsupported.root.id, field: .kind)
        let kindID = try #require(kindIDCandidate)
        unsupported.updateClause(id: kindID) {
            $0.op = .eq
            $0.list = ["movie"]
        }
        #expect(unsupported.validationIssue() == .unsupportedOperator(field: "kind", operator: "eq"))
        #expect(unsupported.appliedNode == nil)
        unsupported.setOperator(clauseID: kindID, op: .eq)
        #expect(unsupported.clause(id: kindID)?.op == .eq)
        unsupported.setOperator(clauseID: kindID, op: .inList)
        #expect(unsupported.clause(id: kindID)?.op == .inList)
        #expect(unsupported.validationIssue() == nil)

        var emptyGroup = MacBrowseFilterDraft()
        emptyGroup.root.children = [
            .group(MacBrowseFilterGroupDraft(conjunction: .and, children: [])),
        ]
        #expect(emptyGroup.validationIssue() == .emptyGroup)
        #expect(emptyGroup.appliedNode == nil)

        var deep = MacBrowseFilterDraft()
        let base = MacBrowseFilterClauseDraft(field: .title, text: "Dune")
        var node = MacBrowseFilterNodeDraft.clause(base)
        for _ in 0..<9 {
            node = .group(MacBrowseFilterGroupDraft(conjunction: .and, children: [node]))
        }
        deep.root.children = [node]
        #expect(deep.validationIssue() == .groupTooDeep)

        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let issue = BrowseFilterValidationIssue.notAWholeNumber(field: "year")
            #expect(!issue.localizedMessage(in: strings).trimmingCharacters(in: .whitespaces).isEmpty)
            #expect(!BrowseFilterValidationIssue.invalidProviderScore.localizedMessage(in: strings).isEmpty)
        }
    }

    @Test("remove prunes empty nested groups, enforces depth and flattens rows")
    func editOperationsAndRows() throws {
        var draft = MacBrowseFilterDraft()
        let rootID = draft.root.id
        let firstCandidate = draft.addClause(toGroup: rootID, field: .title)
        let first = try #require(firstCandidate)
        draft.updateClause(id: first) { $0.text = "One" }
        let nestedCandidate = draft.addGroup(toGroup: rootID)
        let nested = try #require(nestedCandidate)
        let nestedClause = try #require(draft.group(id: nested)?.children.first?.id)
        draft.updateClause(id: nestedClause) { $0.text = "Two" }
        let secondRootCandidate = draft.addClause(toGroup: rootID, field: .year)
        let secondRoot = try #require(secondRootCandidate)
        draft.updateClause(id: secondRoot) { $0.text = "2021" }

        let rows = draft.displayRows()
        #expect(rows.count == 5)
        guard case let .group(rootGroup, rootDepth, rootIsRoot, rootNumber) = rows[0].kind else {
            Issue.record("Expected root group row")
            return
        }
        #expect(rootGroup.id == rootID)
        #expect(rootDepth == 0)
        #expect(rootIsRoot)
        #expect(rootNumber == nil)
        guard case let .clause(firstClause, firstDepth, firstOrdinal) = rows[1].kind else {
            Issue.record("Expected first clause row")
            return
        }
        #expect(firstClause.id == first)
        #expect(firstDepth == 1)
        #expect(firstOrdinal == 1)
        guard case let .group(nestedGroupRow, nestedDepth, nestedIsRoot, nestedNumber) = rows[2].kind else {
            Issue.record("Expected nested group row")
            return
        }
        #expect(nestedGroupRow.id == nested)
        #expect(nestedDepth == 1)
        #expect(!nestedIsRoot)
        #expect(nestedNumber == 2)
        guard case let .clause(nestedClauseRow, nestedClauseDepth, nestedOrdinal) = rows[3].kind else {
            Issue.record("Expected nested clause row")
            return
        }
        #expect(nestedClauseRow.id == nestedClause)
        #expect(nestedClauseDepth == 2)
        #expect(nestedOrdinal == 2)
        guard case let .clause(secondClause, secondDepth, secondOrdinal) = rows[4].kind else {
            Issue.record("Expected second root clause row")
            return
        }
        #expect(secondClause.id == secondRoot)
        #expect(secondDepth == 1)
        #expect(secondOrdinal == 3)
        #expect(draft.ordinal(ofClause: nestedClause) == 2)

        let rootRemoval = draft.removeNode(id: rootID)
        #expect(!rootRemoval)
        let nestedRemoval = draft.removeNode(id: nestedClause)
        #expect(nestedRemoval)
        #expect(draft.clauseCount == 2)
        #expect(draft.displayRows().count == 3)
        #expect(draft.group(id: nested) == nil)

        draft.removeAllClauses(field: .year)
        #expect(draft.clauseCount == 1)
        #expect(draft.clause(id: secondRoot) == nil)

        var depthDraft = MacBrowseFilterDraft()
        var parent = depthDraft.root.id
        for _ in 0..<SmartPlaylistDraft.maximumGroupDepth {
            let nextCandidate = depthDraft.addGroup(toGroup: parent)
            let next = try #require(nextCandidate)
            parent = next
        }
        let tooDeep = depthDraft.addGroup(toGroup: parent)
        #expect(tooDeep == nil)
        for row in depthDraft.displayRows() {
            if case let .clause(clause, _, _) = row.kind {
                depthDraft.updateClause(id: clause.id) { $0.text = "value" }
            }
        }
        #expect(depthDraft.validationIssue() == nil)
    }

    @Test("active chips localize names, hide locked kind and remove one clause")
    func activeChipsAndLookups() throws {
        var draft = MacBrowseFilterDraft()
        let root = draft.root.id
        let personCandidate = draft.addClause(toGroup: root, field: .person)
        let person = try #require(personCandidate)
        draft.updateClause(id: person) { $0.list = ["p1", "P2", "p1"] }
        let genreCandidate = draft.addClause(toGroup: root, field: .genre)
        let genre = try #require(genreCandidate)
        draft.updateClause(id: genre) { $0.list = ["g1"] }
        let libraryCandidate = draft.addClause(toGroup: root, field: .library)
        let library = try #require(libraryCandidate)
        draft.updateClause(id: library) { $0.list = ["lib-1"] }
        let titleCandidate = draft.addClause(toGroup: root, field: .title)
        let title = try #require(titleCandidate)
        draft.updateClause(id: title) { $0.text = "Dune" }
        let kindCandidate = draft.addClause(toGroup: root, field: .kind)
        let kind = try #require(kindCandidate)
        draft.updateClause(id: kind) { $0.list = ["movie"] }
        let nestedCandidate = draft.addGroup(toGroup: root)
        let nested = try #require(nestedCandidate)
        let nestedTitle = try #require(draft.group(id: nested)?.children.first?.id)
        draft.updateClause(id: nestedTitle) { $0.text = "Harbor" }

        #expect(draft.personIDs() == ["p1", "P2"])
        #expect(draft.genreIDs() == ["g1"])
        #expect(draft.libraryIDs() == ["lib-1"])
        #expect(draft.validationIssue() == nil)

        let lookups = SmartPlaylistLookupNames(
            genreNames: ["g1": "Drama"],
            libraryNames: ["lib-1": "Films"],
            personNames: ["p1": "Ada", "P2": "Grace"]
        )
        let chips = draft.chips(strings: .english, lookups: lookups, hidesKind: true)
        #expect(chips.count == 5)
        #expect(chips.allSatisfy { !$0.label.isEmpty })
        #expect(Set(chips.map(\.id)).count == chips.count)
        #expect(chips.contains { $0.id == title && $0.label.contains("Dune") })
        #expect(chips.contains { $0.label.contains("Ada") })
        #expect(chips.contains { $0.label.contains("Grace") })
        #expect(chips.contains { $0.label.contains("Drama") })
        #expect(chips.contains { $0.label.contains("Films") })
        #expect(!chips.contains { $0.field == "kind" })
        for locale in AppLocale.allCases {
            let localized = draft.chips(strings: AppStrings.forLocale(locale), lookups: lookups)
            #expect(localized.count == 6)
            #expect(localized.allSatisfy {
                !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            })
        }

        let removal = draft.removeNode(id: title)
        #expect(removal)
        let remaining = draft.chips(strings: .english, lookups: lookups)
        #expect(!remaining.contains { $0.id == title })
        #expect(remaining.contains { $0.id == nestedTitle })
        #expect(draft.clause(id: nestedTitle) != nil)
    }

    @Test("surface scopes stay pinned and all sort labels localize")
    func surfaceComposition() throws {
        let movie = MacBrowseSurface.section(.movie)
        #expect(movie.scope == .all)
        #expect(movie.section == .movie)
        #expect(movie.baseFilter == LibrarySection.movie.filterNode)
        let tv = MacBrowseSurface.section(.tv)
        #expect(tv.baseFilter == .clause(field: "kind", op: "in", value: .textList(["tv"])))

        let library = MacBrowseSurface.library(
            MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 2)
        )
        #expect(library.scope == .library(id: "films"))
        #expect(library.section == nil)
        #expect(library.baseFilter == nil)

        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            for sort in BrowseSort.allCases {
                #expect(!MacLibrarySortPresets.title(for: sort, in: strings).isEmpty)
            }
        }
    }
}

@Suite("Mac browse focus navigation")
struct MacBrowseFocusNavigatorTests {
    @Test("grid arrows move by row and column and stop at boundaries")
    func gridNavigation() {
        let ids = ["a", "b", "c", "d", "e"]
        #expect(MacBrowseFocusNavigator.destination(from: "a", direction: .right, ids: ids, columns: 2) == "b")
        #expect(MacBrowseFocusNavigator.destination(from: "a", direction: .down, ids: ids, columns: 2) == "c")
        #expect(MacBrowseFocusNavigator.destination(from: "a", direction: .left, ids: ids, columns: 2) == nil)
        #expect(MacBrowseFocusNavigator.destination(from: "a", direction: .up, ids: ids, columns: 2) == nil)
        #expect(MacBrowseFocusNavigator.destination(from: "c", direction: .right, ids: ids, columns: 2) == "d")
        #expect(MacBrowseFocusNavigator.destination(from: "c", direction: .left, ids: ids, columns: 2) == "b")
        #expect(MacBrowseFocusNavigator.destination(from: "c", direction: .up, ids: ids, columns: 2) == "a")
        #expect(MacBrowseFocusNavigator.destination(from: "c", direction: .down, ids: ids, columns: 2) == "e")
        #expect(MacBrowseFocusNavigator.destination(from: "e", direction: .down, ids: ids, columns: 2) == nil)
        #expect(MacBrowseFocusNavigator.destination(from: "e", direction: .right, ids: ids, columns: 2) == nil)
        #expect(MacBrowseFocusNavigator.destination(from: "missing", direction: .down, ids: ids, columns: 2) == nil)
    }

    @Test("list navigation uses previous and next and RTL mirrors horizontal arrows")
    func listNavigationAndRTL() {
        let ids = ["a", "b", "c"]
        #expect(MacBrowseFocusNavigator.destination(from: "b", direction: .up, ids: ids, columns: 1) == "a")
        #expect(MacBrowseFocusNavigator.destination(from: "b", direction: .down, ids: ids, columns: 1) == "c")
        #expect(MacBrowseFocusNavigator.destination(from: "b", direction: .left, ids: ids, columns: 1) == "a")
        #expect(MacBrowseFocusNavigator.destination(from: "b", direction: .right, ids: ids, columns: 1) == "c")
        #expect(MacBrowseFocusNavigator.adjusted(.left, isRightToLeft: false) == .left)
        #expect(MacBrowseFocusNavigator.adjusted(.left, isRightToLeft: true) == .right)
        #expect(MacBrowseFocusNavigator.adjusted(.right, isRightToLeft: true) == .left)
        #expect(MacBrowseFocusNavigator.adjusted(.up, isRightToLeft: true) == .up)
        #expect(MacBrowseFocusNavigator.adjusted(.down, isRightToLeft: true) == .down)
    }

    @Test("column estimate matches adaptive grids and stays single-column at accessible sizes")
    func columnEstimate() {
        let layout = MarinerThemeLayout.marinerDark
        #expect(
            MacBrowseLayoutMetrics.posterColumnCount(
                layout: layout,
                typeSize: .large,
                availableWidth: 0
            ) == 1
        )
        #expect(
            MacBrowseLayoutMetrics.posterColumnCount(
                layout: layout,
                typeSize: .accessibility3,
                availableWidth: 1200
            ) == 1
        )
        let narrow = MacBrowseLayoutMetrics.posterColumnCount(
            layout: layout,
            typeSize: .large,
            availableWidth: 320
        )
        let wide = MacBrowseLayoutMetrics.posterColumnCount(
            layout: layout,
            typeSize: .large,
            availableWidth: 1200
        )
        #expect(narrow >= 1)
        #expect(wide > narrow)
    }
}
