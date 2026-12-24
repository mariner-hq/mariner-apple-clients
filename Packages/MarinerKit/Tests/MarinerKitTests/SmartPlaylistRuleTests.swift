import Foundation
import Testing
@testable import MarinerKit

private let unauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#

private func jsonValue(_ json: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
}

@Suite("Smart playlist rules and overview models")
struct SmartPlaylistRuleModelTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("field vocabulary covers every server field with its verified operators and control")
    func fieldVocabulary() {
        #expect(Set(SmartPlaylistRuleField.allCases) == Set([
            .title, .kind, .genre, .year, .rating, .marinerScore, .runtime, .added,
            .releaseDate, .addedWithinDays, .contentRating, .library, .person, .watched,
            .unmatched, .company, .network, .originalLanguage, .country, .providerScore,
        ]))
        #expect(SmartPlaylistRuleField.year.spec.operators == [.gte, .lte])
        #expect(SmartPlaylistRuleField.year.spec.control == .number)
        #expect(SmartPlaylistRuleField.rating.spec.control == .float)
        #expect(SmartPlaylistRuleField.genre.spec.operators == [.inList, .notInList])
        #expect(SmartPlaylistRuleField.person.spec.control == .person)
        #expect(SmartPlaylistRuleField.providerScore.spec.control == .providerScore)
        #expect(SmartPlaylistRuleField.watched.spec.operators.isEmpty)
        #expect(SmartPlaylistRuleField.watched.defaultOperator == .eq)
        #expect(SmartPlaylistRuleField.unmatched.spec.control == .bool)
        #expect(SmartPlaylistRuleField.title.spec.operators == [.contains])
        #expect(SmartPlaylistRuleField.originalLanguage.spec.operators == [.eq])
        #expect(SmartPlaylistRuleField.originalLanguage.spec.valueKind == .text)
    }

    @Test("every field and operator resolves its editors and localized labels")
    func vocabularyLabels() {
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            for field in SmartPlaylistRuleField.allCases {
                #expect(!catalog.smartPlaylistFieldLabel(field).isEmpty)
                let clause = field.makeClause()
                #expect(clause.field == field)
                #expect(clause.filterOperator == field.defaultOperator)
                #expect(field.spec.field == field)
                _ = field.defaultValue(for: clause.filterOperator)
            }
            for filterOperator in SmartPlaylistFilterOperator.allCases {
                #expect(!catalog.smartPlaylistOperatorLabel(filterOperator).isEmpty)
            }
            for sortField in SmartPlaylistSortField.allCases {
                #expect(!catalog.smartPlaylistSortFieldLabel(sortField).isEmpty)
                _ = catalog.smartPlaylistSortHint(sortField)
            }
        }
    }

    @Test("every value type round-trips through the server clause shape")
    func clauseValueRoundTrip() throws {
        let clauses: [SmartPlaylistRuleClause] = [
            .init(field: .title, filterOperator: .contains, value: .text("Blue")),
            .init(field: .year, filterOperator: .gte, value: .number(2010)),
            .init(field: .rating, filterOperator: .gte, value: .float(8.5)),
            .init(field: .watched, filterOperator: .eq, value: .bool(false)),
            .init(field: .genre, filterOperator: .inList, value: .textList(["g1", "g2"])),
            .init(
                field: .providerScore,
                filterOperator: .gte,
                value: .providerScore(.init(provider: "rt", metric: "critic_rating", threshold: 80))
            ),
        ]
        for clause in clauses {
            let encoded = try #require(clause.jsonValue)
            #expect(encoded.objectValue?["kind"]?.stringValue == "clause")
            let decoded = try #require(SmartPlaylistRuleClause.parse(encoded))
            #expect(decoded == clause)
        }
        let number = try #require(clauses[1].jsonValue?.objectValue?["value"]?.objectValue)
        #expect(number["type"]?.stringValue == "number")
        #expect(number["value"]?.intValue == 2010)
        let provider = try #require(clauses[5].jsonValue?.objectValue?["value"]?.objectValue?["value"]?.objectValue)
        #expect(provider["provider"]?.stringValue == "rt")
        #expect(provider["metric"]?.stringValue == "critic_rating")
        #expect(provider["threshold"]?.doubleValue == 80)
    }

    @Test("server numeric bounds reject added-within <= 0 and Mariner score outside 0-100")
    func numericDomainBounds() {
        #expect(
            SmartPlaylistRuleClause(field: .addedWithinDays, filterOperator: .eq, value: .number(0)).jsonValue == nil
        )
        #expect(
            SmartPlaylistRuleClause(field: .addedWithinDays, filterOperator: .eq, value: .number(-3)).jsonValue == nil
        )
        #expect(
            SmartPlaylistRuleClause(field: .addedWithinDays, filterOperator: .eq, value: .number(30)).jsonValue != nil
        )
        #expect(
            SmartPlaylistRuleClause(field: .marinerScore, filterOperator: .gte, value: .float(100.5)).jsonValue == nil
        )
        #expect(
            SmartPlaylistRuleClause(field: .marinerScore, filterOperator: .gte, value: .float(-1)).jsonValue == nil
        )
        #expect(
            SmartPlaylistRuleClause(field: .marinerScore, filterOperator: .gte, value: .float(85)).jsonValue != nil
        )
        #expect(
            SmartPlaylistRuleClause(field: .marinerScore, filterOperator: .lte, value: .number(101)).jsonValue == nil
        )
        #expect(
            SmartPlaylistRuleClause(field: .marinerScore, filterOperator: .lte, value: .number(100)).jsonValue != nil
        )
    }

    @Test("invalid Mariner score 150 omits the preview filter and 90 compiles the exact valid filter")
    func previewFilterDropsOutOfRangeMarinerScore() throws {
        var draft = SmartPlaylistDraft(nil)
        // Match the editor journey: remove the starter group before adding the score.
        guard case let .group(root) = draft.root.kind else {
            Issue.record("Expected a root group in the new playlist")
            return
        }
        let starter = try #require(root.children.first?.id)
        draft.removeNode(id: starter)
        draft.addClause(toGroup: root.id, field: .marinerScore)
        let clauseID = try #require(lastClauseID(in: draft))
        draft.updateClause(
            id: clauseID,
            clause: SmartPlaylistRuleClause(
                field: .marinerScore,
                filterOperator: .gte,
                value: .float(150)
            )
        )
        #expect(draft.previewRules == nil)
        #expect(draft.compiledRules == nil)
        #expect(draft.rules == .null)

        draft.updateClause(
            id: clauseID,
            clause: SmartPlaylistRuleClause(
                field: .marinerScore,
                filterOperator: .gte,
                value: .float(90)
            )
        )
        let expected = JSONValue.object([
            "kind": .string("group"),
            "conjunction": .string("and"),
            "children": .array([
                .object([
                    "kind": .string("clause"),
                    "field": .string("mariner_score"),
                    "operator": .string("gte"),
                    "value": .object([
                        "type": .string("float"),
                        "value": .number(90),
                    ]),
                ]),
            ]),
        ])
        #expect(draft.previewRules == expected)
        #expect(draft.rules == expected)
    }

    @Test("group nesting stops exactly at the server depth boundary")
    func groupDepthBoundary() throws {
        var draft = SmartPlaylistDraft(nil)
        let inner = try #require(innerGroupIDs(in: draft).first)
        var parent = inner
        var additions = 0
        while draft.addGroup(toGroup: parent) {
            additions += 1
            parent = try #require(deepestGroupID(in: draft))
        }
        #expect(additions == 6)
        let exceeded = draft.addGroup(toGroup: parent)
        #expect(!exceeded)
        #expect(draft.canAddRootGroup)
        let clauseID = try #require(deepestClauseID(in: draft))
        draft.updateClause(
            id: clauseID,
            clause: .init(field: .year, filterOperator: .gte, value: .number(2020))
        )
        let compiled = draft.rules
        #expect(maxNodeDepth(compiled) == 8)
    }

    @Test("incomplete clauses never compile and each clause keeps its own value")
    func incompleteClauses() {
        #expect(SmartPlaylistRuleClause(field: .title, filterOperator: .contains, value: .text("  ")).jsonValue == nil)
        #expect(SmartPlaylistRuleClause(field: .genre, filterOperator: .inList, value: .textList([])).jsonValue == nil)
        #expect(
            SmartPlaylistRuleClause(
                field: .providerScore,
                filterOperator: .gte,
                value: .providerScore(.init(provider: "tmdb", metric: "user_rating", threshold: nil))
            ).jsonValue == nil
        )
        #expect(
            SmartPlaylistRuleClause(
                field: .providerScore,
                filterOperator: .gte,
                value: .providerScore(.init(provider: "tmdb", metric: "user_rating", threshold: 120))
            ).jsonValue == nil
        )
        #expect(SmartPlaylistRuleClause(field: .year, filterOperator: .gte, value: .empty(.number)).jsonValue == nil)
    }

    @Test("nested AND/OR groups compile while empty groups and clauses drop out")
    func nestedGroupsCompile() throws {
        let initial = SmartPlaylistDraft(nil)
        #expect(initial.rules == .null)
        let rootID = initial.rootGroupID

        var draft = SmartPlaylistDraft(nil)
        let innerGroups = try innerGroupIDs(in: draft)
        #expect(innerGroups.count == 1)
        draft.addClause(toGroup: innerGroups[0], field: .genre)
        let genreID = try #require(firstClauseID(in: draft))
        draft.updateClause(
            id: genreID,
            clause: .init(field: .genre, filterOperator: .inList, value: .textList(["g1"]))
        )
        let addedGroup = draft.addGroup(toGroup: innerGroups[0])
        #expect(addedGroup)
        let nestedGroupID = try #require(lastGroupID(in: draft))
        draft.setConjunction(groupID: nestedGroupID, conjunction: .or)
        draft.setConjunction(groupID: innerGroups[0], conjunction: .and)
        let yearID = try #require(lastClauseID(in: draft))
        draft.updateClause(
            id: yearID,
            clause: .init(field: .year, filterOperator: .gte, value: .number(2020))
        )
        draft.setConjunction(groupID: rootID, conjunction: .and)

        let rules = draft.rules
        let root = try #require(rules.objectValue)
        #expect(root["kind"]?.stringValue == "group")
        #expect(root["conjunction"]?.stringValue == "and")
        let inner = try #require(root["children"]?.arrayValue?.first?.objectValue)
        #expect(inner["children"]?.arrayValue?.count == 2)
        let nested = try #require(inner["children"]?.arrayValue?.last?.objectValue)
        #expect(nested["conjunction"]?.stringValue == "or")
        #expect(nested["children"]?.arrayValue?.first?.objectValue?["field"]?.stringValue == "year")
    }

    @Test("removing a nested group by its group id drops that group and its clauses")
    func removesNestedGroup() throws {
        var draft = SmartPlaylistDraft(nil)
        let nested = try #require(innerGroupIDs(in: draft).first)
        draft.removeNode(id: nested)
        let remaining = try innerGroupIDs(in: draft)
        #expect(remaining.isEmpty)
        #expect(draft.compiledRules == nil)
    }

    @Test("unfamiliar stored rules survive an unrelated edit and untouched rules stay exact")
    func preservesUnfamiliarRules() throws {
        let stored = try jsonValue("""
        {"kind":"group","conjunction":"and","children":[
          {"kind":"clause","field":"future_field","operator":"eq","value":{"type":"text","value":"x"}},
          {"kind":"group","conjunction":"or","children":[
            {"kind":"clause","field":"year","operator":"gte","value":{"type":"number","value":2010}}
          ]}
        ]}
        """)
        let original = SmartPlaylist(id: "p", name: "Stored", rules: stored, sorts: nil)
        var draft = SmartPlaylistDraft(original)
        #expect(draft.rules == stored)

        let yearID = try #require(firstClauseID(in: draft))
        draft.updateClause(
            id: yearID,
            clause: .init(field: .year, filterOperator: .gte, value: .number(2022))
        )
        let compiled = try #require(draft.rules.objectValue)
        let children = try #require(compiled["children"]?.arrayValue)
        #expect(children.first?.objectValue?["field"]?.stringValue == "future_field")
        #expect(children.last?.objectValue?["children"]?.arrayValue?.first?.objectValue?["value"]?.objectValue?["value"]?.intValue == 2022)
    }

    @Test("a root clause survives an untouched draft and is editable through the tree")
    func rootClausePreservation() throws {
        let stored = try jsonValue(#"{"kind":"clause","field":"watched","operator":"eq","value":{"type":"bool","value":false}}"#)
        let original = SmartPlaylist(id: "p", name: "Root clause", rules: stored, sorts: nil)
        var draft = SmartPlaylistDraft(original)
        #expect(draft.rules == stored)
        #expect(draft.filter.watched == false)

        let clauseID = try #require(firstClauseID(in: draft))
        draft.updateClause(
            id: clauseID,
            clause: .init(field: .watched, filterOperator: .eq, value: .bool(true))
        )
        let compiled = try #require(draft.rules.objectValue)
        #expect(compiled["kind"]?.stringValue == "group")
        #expect(compiled["children"]?.arrayValue?.first?.objectValue?["value"]?.objectValue?["value"]?.boolValue == true)
    }

    @Test("removing a node drops only that node and malformed roots are preserved")
    func removeAndMalformedRoot() throws {
        let malformed = try jsonValue(#"["not","a","filter"]"#)
        let draft = SmartPlaylistDraft(SmartPlaylist(id: "p", name: "Bad", rules: malformed, sorts: nil))
        #expect(draft.rules == malformed)

        var editable = SmartPlaylistDraft(nil)
        let groups = try innerGroupIDs(in: editable)
        editable.addClause(toGroup: groups[0], field: .watched)
        let clauseID = try #require(lastClauseID(in: editable))
        editable.removeNode(id: clauseID)
        #expect(editable.compiledRules == nil)
    }

    @Test("multi-key sorts preserve unfamiliar tokens while known rows stay editable")
    func sortEditing() throws {
        let json = """
        {"id":"p","name":"Films","sorts":"rating_desc,future_custom_asc,release_desc",
         "rules":null}
        """
        let playlist = try decoder.decode(SmartPlaylist.self, from: Data(json.utf8))
        var draft = SmartPlaylistDraft(playlist)
        #expect(draft.sorts == ["rating_desc", "future_custom_asc", "release_desc"])
        #expect(draft.sortRows.count == 3)
        #expect(draft.sortRows[1].isUnfamiliar)
        #expect(draft.sortRows[2].field == .releaseDate)

        let firstID = try #require(draft.sortRows.first?.id)
        let unknownID = try #require(draft.sortRows.dropFirst().first?.id)
        let thirdID = try #require(draft.sortRows.last?.id)
        draft.updateSortField(id: unknownID, field: .title)
        #expect(draft.sortRows[1].isUnfamiliar)
        draft.toggleSortDirection(id: firstID)
        draft.updateSortField(id: thirdID, field: .added)
        #expect(draft.sorts == ["rating_asc", "future_custom_asc", "added_desc"])
        draft.addSort(field: .title, direction: .asc)
        #expect(draft.sorts.last == "title_asc")
        draft.removeSort(id: firstID)
        #expect(draft.sorts == ["future_custom_asc", "added_desc", "title_asc"])
    }

    @Test("sort rows accept documented aliases and leave unknown tokens intact")
    func sortAliases() {
        #expect(SmartPlaylistSortRow.parse("release_desc")?.field == .releaseDate)
        #expect(SmartPlaylistSortRow.parse("score_asc")?.field == .marinerScore)
        #expect(SmartPlaylistSortRow.parse("episodes_desc")?.field == .episodeCount)
        #expect(SmartPlaylistSortRow.parse("weird")?.isUnfamiliar == true)
        #expect(SmartPlaylistSortRow.parse("  ") == nil)
        let untouched = SmartPlaylistSortRow.parse("score_asc")
        #expect(untouched?.token == "score_asc")
    }

    @Test("summary resolves ids to names, joins conjunctions and labels all values")
    func summary() throws {
        let rules = try jsonValue("""
        {"kind":"group","conjunction":"and","children":[
          {"kind":"clause","field":"genre","operator":"in","value":{"type":"text_list","value":["g1","g2"]}},
          {"kind":"group","conjunction":"or","children":[
            {"kind":"clause","field":"watched","operator":"eq","value":{"type":"bool","value":false}},
            {"kind":"clause","field":"added_within_days","operator":"eq","value":{"type":"number","value":30}},
            {"kind":"clause","field":"provider_score","operator":"gte","value":{"type":"provider_score","value":{"provider":"tmdb","metric":"user_rating","threshold":80}}}
          ]}
        ]}
        """)
        let summary = SmartPlaylistRuleSummary.summary(
            rules: rules,
            strings: .english,
            lookups: .init(
                genreNames: ["g1": "Adventure", "g2": "Drama"],
                libraryNames: ["l1": "Movies"],
                personNames: ["p1": "Ada"]
            )
        )
        #expect(summary.contains("Adventure, Drama"))
        #expect(!summary.contains("g1"))
        #expect(summary.contains("Not watched"))
        #expect(summary.contains("Added within 30 days"))
        #expect(summary.contains("tmdb user_rating 80"))
        #expect(summary.contains(" or "))
        #expect(SmartPlaylistRuleSummary.summary(rules: nil, strings: .english) == AppStrings.english.collections.matchesEverything)
        #expect(SmartPlaylistRuleSummary.summary(rules: try jsonValue(#"{"kind":"group","conjunction":"and","children":[]}"#), strings: .french) == AppStrings.french.collections.matchesEverything)
        #expect(SmartPlaylistRuleSummary.summary(rules: try jsonValue(#"{"kind":"nonsense"}"#), strings: .english) == AppStrings.english.collections.ruleUnsupported)
        #expect(!AppStrings.french.smartPlaylistFieldLabel(.providerScore).isEmpty)
        #expect(!AppStrings.arabic.smartPlaylistOperatorLabel(.notInList).isEmpty)
        #expect(!AppStrings.spanish.smartPlaylistSortFieldLabel(.nextAirDate).isEmpty)
        #expect(AppStrings.portuguese.smartPlaylistSortHint(.rating) != nil)
    }

    @Test("summary covers list lookups, scalar values, unmatched and malformed nodes")
    func summaryVariants() throws {
        let rules = try jsonValue("""
        {"kind":"group","conjunction":"or","children":[
          {"kind":"clause","field":"kind","operator":"in","value":{"type":"text_list","value":["movie","tv","music","other","future"]}},
          {"kind":"clause","field":"library","operator":"in","value":{"type":"text_list","value":["l1"]}},
          {"kind":"clause","field":"person","operator":"in","value":{"type":"text_list","value":["p1"]}},
          {"kind":"clause","field":"rating","operator":"gte","value":{"type":"float","value":8.5}},
          {"kind":"clause","field":"title","operator":"contains","value":{"type":"text","value":"Blue"}},
          {"kind":"clause","field":"unmatched","operator":"eq","value":{"type":"bool","value":true}},
          {"kind":"clause","field":"original_language","operator":"eq","value":{"type":"text","value":"en"}}
        ]}
        """)
        let summary = SmartPlaylistRuleSummary.summary(
            rules: rules,
            strings: .english,
            lookups: .init(
                genreNames: [:],
                libraryNames: ["l1": "Movies"],
                personNames: ["p1": "Ada"]
            )
        )
        let kindValues = [
            AppStrings.english.libraryTypes.movie,
            AppStrings.english.libraryTypes.tv,
            AppStrings.english.libraryTypes.music,
            AppStrings.english.libraryTypes.other,
            "future",
        ].joined(separator: ", ")
        #expect(summary.contains(kindValues))
        #expect(summary.contains("Movies"))
        #expect(summary.contains("Ada"))
        #expect(summary.contains("8.5"))
        #expect(summary.contains("Blue"))
        #expect(summary.contains("Unmatched is Yes"))
        #expect(summary.contains("Language is en"))
        #expect(summary.contains(" or "))
        #expect(SmartPlaylistRuleSummary.summary(
            rules: try jsonValue(#"{"kind":"group","conjunction":"and"}"#),
            strings: .english
        ) == AppStrings.english.collections.ruleUnsupported)
        #expect(SmartPlaylistRuleSummary.summary(rules: .string("x"), strings: .german) == AppStrings.german.collections.ruleUnsupported)
    }

    @Test("deep and wide valid rule trees summarize without overflowing the stack")
    func deepAndWideSummary() throws {
        let clause = try #require(
            SmartPlaylistRuleClause(
                field: .title,
                filterOperator: .contains,
                value: .text("Blue")
            ).jsonValue
        )
        var deep = clause
        for _ in 0..<SmartPlaylistDraft.maximumFilterDepth {
            deep = .object([
                "kind": .string("group"),
                "conjunction": .string("and"),
                "children": .array([deep]),
            ])
        }
        #expect(SmartPlaylistRuleSummary.summary(rules: deep, strings: .english) == "Title contains Blue")

        let listClause = try #require(
            SmartPlaylistRuleClause(
                field: .genre,
                filterOperator: .inList,
                value: .textList(["g1", "g2"])
            ).jsonValue
        )
        let wide = JSONValue.object([
            "kind": .string("group"),
            "conjunction": .string("or"),
            "children": .array(Array(repeating: listClause, count: BrowseFilterLimits.maxChildren)),
        ])
        let expected = Array(
            repeating: "Genre is any of Adventure, Drama",
            count: BrowseFilterLimits.maxChildren
        ).joined(separator: " or ")
        #expect(
            SmartPlaylistRuleSummary.summary(
                rules: wide,
                strings: .english,
                lookups: .init(genreNames: ["g1": "Adventure", "g2": "Drama"])
            ) == expected
        )
    }

    @Test("person ids are collected from nested clauses once in order")
    func personIDs() throws {
        let rules = try jsonValue("""
        {"kind":"group","conjunction":"and","children":[
          {"kind":"clause","field":"person","operator":"in","value":{"type":"text_list","value":["p1","p2"]}},
          {"kind":"group","conjunction":"or","children":[
            {"kind":"clause","field":"person","operator":"not_in","value":{"type":"text_list","value":["p2","p3"]}}
          ]}
        ]}
        """)
        #expect(SmartPlaylistRuleSummary.personIDs(in: rules) == ["p1", "p2", "p3"])
    }

    @Test("overview merges collections and playlists and sorts name/count deterministically")
    func overviewSorting() {
        let collections = [
            CollectionSummary(id: "c1", name: "Beta", itemCount: 2),
            CollectionSummary(id: "c2", name: "Alpha", itemCount: 5),
        ]
        let playlists = [
            SmartPlaylist(id: "p1", name: "Gamma", rules: .null, sorts: nil),
        ]
        let items = CollectionOverview.items(collections: collections, playlists: playlists)
        #expect(items.count == 3)
        #expect(Set(items.map(\.id)).count == 3)
        #expect(items.last?.kind == .smartPlaylist)
        #expect(items.last?.itemCount == nil)

        let nameAsc = CollectionOverview.sorted(items, by: .init(field: .name, direction: .asc))
        #expect(nameAsc.map(\.name) == ["Alpha", "Beta", "Gamma"])
        let nameDesc = CollectionOverview.sorted(items, by: .init(field: .name, direction: .desc))
        #expect(nameDesc.map(\.name) == ["Gamma", "Beta", "Alpha"])
        let countAsc = CollectionOverview.sorted(items, by: .init(field: .count, direction: .asc))
        #expect(countAsc.map(\.name) == ["Gamma", "Beta", "Alpha"])
        let countDesc = CollectionOverview.sorted(items, by: .init(field: .count, direction: .desc))
        #expect(countDesc.map(\.name) == ["Alpha", "Beta", "Gamma"])
        #expect(CollectionOverviewSort.defaultSort.token == "name_asc")
        #expect(CollectionOverviewSortDirection.asc.flipped == .desc)

        let sameRawId = CollectionOverview.items(
            collections: [CollectionSummary(id: "same", name: "Same", itemCount: 1)],
            playlists: [SmartPlaylist(id: "same", name: "Same", rules: .null, sorts: nil)]
        )
        let deterministic = CollectionOverview.sorted(sameRawId, by: .defaultSort)
        #expect(deterministic.map(\.id) == ["collection:same", "smart:same"])
    }

    @Test("localized collection count and preview helpers interpolate")
    func localizedHelpers() {
        #expect(AppStrings.english.collectionCount(1) == "1 collection")
        #expect(AppStrings.english.collectionCount(4) == "4 collections")
        #expect(AppStrings.french.removeItemLabel("Film") == "Retirer Film")
        #expect(AppStrings.english.smartPlaylistPreviewCount(1) == "1 title matches")
        #expect(AppStrings.english.smartPlaylistPreviewCount(3) == "3 titles match")
        #expect(AppStrings.english.ruleFieldLabel(2).contains("2"))
        #expect(AppStrings.english.ruleOperatorLabel(3).contains("3"))
        #expect(AppStrings.english.ruleValueLabel(4).contains("4"))
        #expect(AppStrings.english.removeRuleLabel(5).contains("5"))
        #expect(AppStrings.english.groupToggleLabel(6).contains("6"))
        #expect(AppStrings.english.removePersonNamed("Ada").contains("Ada"))
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            #expect(!catalog.collectionCount(2).isEmpty)
            #expect(!catalog.smartPlaylistPreviewCount(2).isEmpty)
            #expect(!catalog.ruleFieldLabel(1).isEmpty)
        }
    }

    private func innerGroupIDs(in draft: SmartPlaylistDraft) throws -> [UUID] {
        guard case let .group(root) = draft.root.kind else { return [] }
        return root.children.compactMap { node in
            if case let .group(group) = node.kind { return group.id }
            return nil
        }
    }

    private func firstClauseID(in draft: SmartPlaylistDraft) -> UUID? {
        guard case let .group(root) = draft.root.kind else { return nil }
        return root.children.compactMap(clauseID).first
    }

    private func lastClauseID(in draft: SmartPlaylistDraft) -> UUID? {
        collectClauseIDs(draft.root).last
    }

    private func collectClauseIDs(_ node: SmartPlaylistRuleNode) -> [UUID] {
        if case .clause = node.kind { return [node.id] }
        guard case let .group(group) = node.kind else { return [] }
        return group.children.flatMap(collectClauseIDs)
    }

    private func lastGroupID(in draft: SmartPlaylistDraft) -> UUID? {
        guard case let .group(root) = draft.root.kind,
              case let .group(outer)? = root.children.first?.kind else { return nil }
        for child in outer.children.reversed() {
            if case let .group(group) = child.kind { return group.id }
        }
        return nil
    }

    private func deepestGroupID(in draft: SmartPlaylistDraft) -> UUID? {
        func walk(_ node: SmartPlaylistRuleNode, depth: Int, best: (UUID, Int)?) -> (UUID, Int)? {
            guard case let .group(group) = node.kind else { return best }
            var current = best
            if current == nil || depth > (current?.1 ?? -1) { current = (group.id, depth) }
            for child in group.children {
                current = walk(child, depth: depth + 1, best: current)
            }
            return current
        }
        return walk(draft.root, depth: 0, best: nil)?.0
    }

    private func deepestClauseID(in draft: SmartPlaylistDraft) -> UUID? {
        func walk(_ node: SmartPlaylistRuleNode, depth: Int, best: (UUID, Int)?) -> (UUID, Int)? {
            switch node.kind {
            case .clause:
                if let current = best, current.1 >= depth { return current }
                return (node.id, depth)
            case let .group(group):
                var current = best
                for child in group.children {
                    current = walk(child, depth: depth + 1, best: current)
                }
                return current
            case .opaque:
                return best
            }
        }
        return walk(draft.root, depth: 0, best: nil)?.0
    }

    private func maxNodeDepth(_ json: JSONValue, depth: Int = 0) -> Int {
        guard case let .object(object) = json else { return depth }
        if object["kind"]?.stringValue == "clause" { return depth }
        guard case let .array(children)? = object["children"] else { return depth }
        return children.map { maxNodeDepth($0, depth: depth + 1) }.max() ?? depth
    }

    private func clauseID(_ node: SmartPlaylistRuleNode) -> UUID? {
        if case .clause = node.kind { return node.id }
        if case let .group(group) = node.kind {
            return group.children.compactMap(clauseID).first
        }
        return nil
    }
}

@Suite("Smart playlist preview and lookup stores")
@MainActor
struct SmartPlaylistStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
    }

    @Test("preview request uses the verified browse path and omits a null filter")
    func previewRequest() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(json: #"{"items":[],"total":7,"offset":0,"limit":1,"next_cursor":null}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let rules = try #require(
            SmartPlaylistRuleClause(
                field: .watched,
                filterOperator: .eq,
                value: .bool(true)
            ).jsonValue
        )
        let total = try await mariner.smartPlaylistPreview(rules: rules, sorts: ["rating_desc", "title_asc"])
        #expect(total == 7)
        let request = try #require(box.request)
        #expect(request.url?.path == "/api/v1/browse")
        #expect(request.httpMethod == "POST")
        let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
        #expect((body["scope"] as? [String: Any])?["kind"] as? String == "all")
        #expect(body["sorts"] as? [String] == ["rating_desc", "title_asc"])
        #expect(body["offset"] as? Int == 0)
        #expect(body["limit"] as? Int == 1)
        let filter = try #require(body["filter"] as? [String: Any])
        #expect(filter["field"] as? String == "watched")

        _ = try await mariner.smartPlaylistPreview(rules: .null, sorts: [])
        let plainRequest = try #require(box.request)
        let plainBody = try #require(JSONSerialization.jsonObject(with: requestBodyData(plainRequest)) as? [String: Any])
        #expect(plainBody["filter"] == nil)
        #expect(plainBody["sorts"] as? [String] == [])
    }

    @Test("preview store publishes latest count and fences stale responses")
    func previewStoreOwnership() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in
            barrier.hold(.init(json: #"{"items":[],"total":99,"offset":0,"limit":1,"next_cursor":null}"#))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistPreviewStore()
        let stale = Task { await store.load(rules: nil, sorts: [], client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { _ in
            .init(json: #"{"items":[],"total":3,"offset":0,"limit":1,"next_cursor":null}"#)
        }
        await store.load(rules: nil, sorts: ["title_asc"], client: mariner)
        #expect(store.total == 3 && !store.isLoading && store.errorMessage == nil)
        barrier.release()
        await stale.value
        #expect(store.total == 3 && !store.authExpired)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"bad rules"}"#)
        }
        await store.load(rules: nil, sorts: [], client: mariner)
        #expect(store.total == nil && store.errorMessage == AppLanguage.strings.errors.requestRejected)

        stub.setHandler { _ in .init(status: 401, json: unauthorizedJSON) }
        await store.load(rules: nil, sorts: [], client: mariner)
        #expect(store.authExpired && store.total == nil)
    }

    @Test("lookup store searches people, merges names and fences cleared queries")
    func lookupPeople() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/genres" {
                return .init(json: #"[{"id":"g1","name":"Drama","item_count":2}]"#)
            }
            return barrier.hold(.init(json: #"{"items":[],"people":[{"id":"p1","name":"Ada","credit_count":2}],"suggestion":null,"total":1,"offset":0,"limit":8}"#))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistLookupStore()
        await store.loadGenres(client: mariner)
        #expect(store.genres.map(\.name) == ["Drama"])

        let stale = Task { await store.searchPeople(query: "ad", client: mariner) }
        await barrier.waitForRequest()
        await store.searchPeople(query: "", client: mariner)
        #expect(store.peopleResults.isEmpty)
        barrier.release()
        await stale.value
        #expect(store.peopleResults.isEmpty)

        stub.setHandler { _ in
            .init(json: #"{"items":[],"people":[{"id":"p1","name":"Ada","credit_count":2}],"suggestion":null,"total":1,"offset":0,"limit":8}"#)
        }
        await store.searchPeople(query: "a", client: mariner)
        #expect(store.peopleResults.isEmpty)
        await store.searchPeople(query: "ada", client: mariner)
        #expect(store.peopleResults.map(\.id) == ["p1"])
        #expect(store.personNames["p1"] == "Ada")

        stub.setHandler { request in
            if request.url?.path == "/api/v1/people/p2" {
                return .init(json: #"{"id":"p2","name":"Grace","credit_count":1}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        await store.loadPersonNames(ids: ["p1", "p2", "p2"], client: mariner)
        #expect(store.personNames["p2"] == "Grace")
        #expect(store.personNames["p1"] == "Ada")

        stub.setHandler { _ in .init(status: 401, json: unauthorizedJSON) }
        await store.loadPersonNames(ids: ["p3"], client: mariner)
        #expect(store.authExpired)
    }

    @Test("lookup store ignores malformed or unauthorized search errors")
    func lookupSearchErrors() async {
        let stub = StubSession { _ in .init(status: 401, json: unauthorizedJSON) }
        defer { stub.invalidate() }
        let store = SmartPlaylistLookupStore()
        await store.searchPeople(query: "ada", client: client(stub))
        #expect(store.authExpired && store.peopleResults.isEmpty)

        let genresStore = SmartPlaylistLookupStore()
        await genresStore.loadGenres(client: client(stub))
        #expect(genresStore.genres.isEmpty && genresStore.authExpired)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"bad genres"}"#)
        }
        await genresStore.loadGenres(client: client(stub))
        #expect(genresStore.genresError == AppLanguage.strings.errors.requestRejected)

        stub.setHandler { _ in .init(json: #"[{"id":"g1","name":"Drama","item_count":1}]"#) }
        await genresStore.loadGenres(client: client(stub))
        #expect(genresStore.genres.map(\.id) == ["g1"])
        #expect(!genresStore.authExpired)
    }
}

@Suite("Collections and smart playlist detail state")
@MainActor
struct CollectionDetailStateTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
    }

    private let entriesPage = #"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"One","favorited":false}}],"total":2,"offset":0,"limit":40,"next_cursor":null}"#

    @Test("smart playlist detail keeps results and metadata across refresh and page failures")
    func detailRefreshPreservation() async {
        let page = entriesPage
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/items") == true {
                return .init(json: page)
            }
            return .init(json: #"[{"id":"sp1","name":"Recent","rules":null,"sorts":null}]"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SmartPlaylistDetailStore(playlistId: "sp1")
        await store.load(client: mariner)
        #expect(store.hasLoaded && store.items.map(\.id) == ["m1"])
        #expect(store.playlist?.name == "Recent")
        #expect(store.hasMore)

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"busy"}"#)
        }
        await store.load(client: mariner)
        #expect(store.hasLoaded)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.playlist?.name == "Recent")
        #expect(store.total == 2 && store.hasMore)
        #expect(store.loadError == AppLanguage.strings.errors.serviceUnavailable && store.loadMoreError == nil)

        await store.loadMore(client: mariner)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.loadMoreError == AppLanguage.strings.errors.serviceUnavailable)
        #expect(!store.isLoadingMore)

        stub.setHandler { request in
            if request.url?.path.hasSuffix("/items") == true {
                return .init(json: #"{"items":[{"kind":"movie","item":{"id":"m2","library_id":"lib","title":"Two","favorited":false}}],"total":2,"offset":1,"limit":40,"next_cursor":null}"#)
            }
            return .init(json: #"[{"id":"sp1","name":"Fresh","rules":null,"sorts":null}]"#)
        }
        await store.load(client: mariner)
        #expect(store.items.map(\.id) == ["m2"])
        #expect(store.playlist?.name == "Fresh")
        #expect(store.loadError == nil && store.loadMoreError == nil)
    }

    @Test("collections store keeps inline mutation errors while preserving populated data")
    func collectionMutationErrors() async throws {
        let list = #"[{"id":"c1","name":"Comfort","item_count":1}]"#
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/collections" && request.httpMethod == "GET" {
                return .init(json: list)
            }
            if request.url?.path == "/api/v1/collections/c1/items" {
                return .init(status: 422, json: #"{"code":"invalid","message":"toggle rejected"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = CollectionsStore()
        await store.load(client: mariner)
        let collection = try #require(store.collections.first)

        let toggled = await store.toggle(target: .item("m1"), collection: collection, client: mariner)
        #expect(!toggled)
        #expect(store.mutationError == AppLanguage.strings.errors.requestRejected)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(store.collections.map(\.id) == ["c1"])
        #expect(!store.isMutating && store.authExpired == false)

        stub.setHandler { _ in
            .init(status: 422, json: #"{"code":"invalid","message":"name taken"}"#)
        }
        let emptyStore = CollectionsStore()
        let duplicate = await emptyStore.create(name: "Duplicate", client: mariner)
        #expect(duplicate == nil)
        #expect(emptyStore.mutationError == AppLanguage.strings.errors.requestRejected)
        #expect(emptyStore.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(emptyStore.collections.isEmpty)

        stub.setHandler { _ in .init(status: 201, json: #"{"id":"c2","name":"Fresh","item_count":0}"#) }
        let created = await store.create(name: "Fresh", client: mariner)
        #expect(created?.id == "c2")
        #expect(store.mutationError == nil)

        stub.setHandler { request in
            if request.url?.path == "/api/v1/collections" && request.httpMethod == "POST" {
                return .init(status: 201, json: #"{"id":"c3","name":"Broken","item_count":0}"#)
            }
            if request.url?.path == "/api/v1/collections/c3/items" {
                return .init(status: 422, json: #"{"code":"invalid","message":"add rejected"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        let failedAdd = await store.createAndAdd(name: "Broken", target: .item("m9"), client: mariner)
        #expect(failedAdd == nil)
        #expect(store.mutationError == AppLanguage.strings.errors.requestRejected)
        #expect(store.errorMessage == AppLanguage.strings.errors.requestRejected)
        #expect(store.collections.contains { $0.id == "c3" })

        stub.setHandler { _ in .init(status: 401, json: unauthorizedJSON) }
        let removed = await store.removeItem(collectionId: "c1", itemId: "m1", client: mariner)
        #expect(!removed && store.authExpired)
        #expect(store.mutationError == nil)
        #expect(store.collections.map(\.id) == ["c1", "c2", "c3"])
    }
}
