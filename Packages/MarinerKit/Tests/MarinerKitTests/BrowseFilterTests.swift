import Foundation
import Testing
@testable import MarinerKit

@Suite("Browse filters")
struct BrowseFilterTests {
    private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("empty filter emits no node")
    func emptyFilter() {
        #expect(BrowseFilter().node == nil)
        #expect(BrowseFilter().isEmpty)
    }

    @Test("single clause encodes the server clause shape")
    func singleClause() throws {
        let node = try #require(BrowseFilter(kind: "movie").node)
        let json = try encode(node)
        #expect(json["kind"] as? String == "clause")
        #expect(json["field"] as? String == "kind")
        #expect(json["operator"] as? String == "eq")
        let value = try #require(json["value"] as? [String: Any])
        #expect(value["type"] as? String == "text")
        #expect(value["value"] as? String == "movie")
    }

    @Test("multiple clauses wrap in an AND group")
    func groupedClauses() throws {
        let filter = BrowseFilter(kind: "tv", watched: false, addedWithinDays: 30, minimumRating: 8, minimumYear: 2010)
        let node = try #require(filter.node)
        let json = try encode(node)
        #expect(json["kind"] as? String == "group")
        #expect(json["conjunction"] as? String == "and")
        let children = try #require(json["children"] as? [[String: Any]])
        #expect(children.count == 5)
        #expect(children[1]["field"] as? String == "watched")
        let watchedValue = try #require(children[1]["value"] as? [String: Any])
        #expect(watchedValue["type"] as? String == "bool")
        #expect(watchedValue["value"] as? Bool == false)
        #expect(children[2]["field"] as? String == "added_within_days")
        #expect(children[3]["field"] as? String == "rating")
        #expect(children[3]["operator"] as? String == "gte")
        #expect(children[4]["field"] as? String == "year")
    }

    @Test("browse request omits filter when nil and includes it when set")
    func requestEncoding() throws {
        let plain = try encode(BrowseRequest(scope: .library(id: "lib"), sorts: [.titleAsc]))
        #expect(plain["filter"] == nil)
        let filtered = try encode(BrowseRequest(
            scope: .library(id: "lib"),
            sorts: [.titleAsc],
            filter: BrowseFilter(watched: true).node
        ))
        let filter = try #require(filtered["filter"] as? [String: Any])
        #expect(filter["field"] as? String == "watched")
    }
}

@Suite("Browse sort, filter matrix and drafts")
struct BrowseQueryModelTests {
    private func jsonObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func children(of node: BrowseFilterNode) throws -> [[String: Any]] {
        let object = try jsonObject(node)
        let raw = try #require(object["children"] as? [[String: Any]])
        return raw
    }

    @Test("all 13 server sort fields round-trip in both directions")
    func sortVocabulary() throws {
        #expect(BrowseSortField.allCases.map(\.rawValue) == [
            "title", "added", "updated", "year", "release_date", "rating",
            "popularity", "mariner_score", "runtime", "size", "episode_count",
            "season_count", "next_air_date",
        ])
        #expect(BrowseSort.allCases.count == 26)
        for field in BrowseSortField.allCases {
            for direction in BrowseSortDirection.allCases {
                let sort = BrowseSort(field: field, direction: direction)
                let token = "\(field.rawValue)_\(direction.rawValue)"
                #expect(sort.rawValue == token)
                #expect(sort.token == token)
                #expect(BrowseSort(rawValue: token) == sort)
                let data = try JSONEncoder().encode(sort)
                #expect(String(data: data, encoding: .utf8) == "\"\(token)\"")
                #expect(try JSONDecoder().decode(BrowseSort.self, from: data) == sort)
            }
        }
        #expect(BrowseSort(rawValue: "nonsense_desc") == nil)
        #expect(BrowseSort(rawValue: "rating_sideways") == nil)
        #expect(BrowseSort(rawValue: "rating") == nil)
        #expect(BrowseSort(rawValue: "") == nil)
        #expect(BrowseSortField.size.supportsKeyset == false)
        #expect(BrowseSortField.episodeCount.supportsKeyset == false)
        #expect(BrowseSortField.seasonCount.supportsKeyset == false)
        #expect(BrowseSortField.nextAirDate.supportsKeyset)
        #expect(BrowseSortField.title.supportsKeyset)
    }

    @Test("compound sort requests keep order and remove duplicate fields")
    func compoundSortEncoding() throws {
        let request = BrowseRequest(
            scope: .all,
            sorts: [.ratingDesc, .yearAsc, .titleAsc]
        )
        let object = try jsonObject(request)
        #expect(object["sorts"] as? [String] == ["rating_desc", "year_asc", "title_asc"])

        let normalized = BrowseSort.normalized([.ratingDesc, .yearAsc, .ratingAsc, .titleDesc])
        #expect(normalized.map(\.rawValue) == ["rating_desc", "year_asc", "title_desc"])
        #expect(BrowseSort.normalized([], fallback: .addedDesc) == [.addedDesc])
    }

    @Test("every filter value type encodes its verified server shape")
    func filterValueEncoding() throws {
        #expect(try jsonObject(BrowseFilterNode.clause(
            field: "title", op: "contains", value: .text("Dune")
        ))["value"] as? [String: Any] != nil)
        let values: [(BrowseFilterValue, String)] = [
            (.text("A24"), "text"),
            (.number(2000), "number"),
            (.float(8.5), "float"),
            (.bool(true), "bool"),
            (.textList(["movie", "tv"]), "text_list"),
            (.providerScore(provider: "tmdb", metric: "user_rating", threshold: 80), "provider_score"),
        ]
        for (value, type) in values {
            let object = try jsonObject(BrowseFilterNode.clause(field: "kind", op: "eq", value: value))
            let payload = try #require(object["value"] as? [String: Any])
            #expect(payload["type"] as? String == type)
        }
        let providerObject = try jsonObject(BrowseFilterNode.clause(
            field: "provider_score",
            op: "gte",
            value: .providerScore(provider: "rottentomatoes", metric: "critic_rating", threshold: 80)
        ))
        let payload = try #require(providerObject["value"] as? [String: Any])
        let nested = try #require(payload["value"] as? [String: Any])
        #expect(nested["provider"] as? String == "rottentomatoes")
        #expect(nested["metric"] as? String == "critic_rating")
        #expect(nested["threshold"] as? Double == 80)
    }

    @Test("extended filters produce deterministic ordered clauses and AND/OR groups")
    func extendedFilterEncoding() throws {
        let provider = BrowseProviderScoreFilter(
            provider: "rottentomatoes",
            metric: "critic_rating",
            threshold: 80,
            op: .gte
        )
        let filter = BrowseFilter(
            conjunction: .and,
            titleContains: " Dune ",
            kinds: ["movie", "tv", "movie", " "],
            genres: ["g1", "g2"],
            contentRatings: ["PG-13"],
            libraries: ["lib"],
            people: ["p1"],
            yearFrom: 1990,
            yearTo: 2020,
            ratingMin: 7.5,
            ratingMax: 9,
            marinerScoreMin: 60,
            marinerScoreMax: 95,
            runtimeMin: 90,
            runtimeMax: 150,
            releaseDateFrom: 1,
            releaseDateTo: 2,
            unmatched: false,
            companyContains: "A24",
            networkContains: "HBO",
            originalLanguage: "en",
            country: "US",
            providerScore: provider
        )
        let node = try #require(filter.node)
        #expect(filter.validationIssue == nil)
        #expect(node.clauseCount == 22)
        #expect(filter.clauseCount == 22)
        #expect(!filter.isEmpty)
        let object = try jsonObject(node)
        #expect(object["kind"] as? String == "group")
        #expect(object["conjunction"] as? String == "and")
        let items = try children(of: node)
        #expect(items.map { $0["field"] as? String } == [
            "title", "kind", "genre", "content_rating", "library", "person",
            "year", "year", "rating", "rating", "mariner_score", "mariner_score",
            "runtime", "runtime", "release_date", "release_date", "unmatched",
            "company", "network", "original_language", "country", "provider_score",
        ])
        let kindValue = try #require(items[1]["value"] as? [String: Any])
        #expect(kindValue["type"] as? String == "text_list")
        #expect(kindValue["value"] as? [String] == ["movie", "tv"])
        let yearFrom = try #require(items[6]["value"] as? [String: Any])
        #expect(yearFrom["type"] as? String == "number")
        #expect(yearFrom["value"] as? Int == 1990)
        let yearTo = try #require(items[7]["value"] as? [String: Any])
        #expect(yearTo["operator"] == nil)
        #expect(items[7]["operator"] as? String == "lte")
        let ratingMin = try #require(items[8]["value"] as? [String: Any])
        #expect(ratingMin["type"] as? String == "float")
        #expect(ratingMin["value"] as? Double == 7.5)
        #expect(items[21]["operator"] as? String == "gte")

        var orFilter = filter
        orFilter.conjunction = .or
        let orObject = try jsonObject(try #require(orFilter.node))
        #expect(orObject["conjunction"] as? String == "or")

        let deterministic = JSONEncoder()
        deterministic.outputFormatting = [.sortedKeys]
        let firstEncoding = try deterministic.encode(node)
        let secondEncoding = try deterministic.encode(try #require(filter.node))
        #expect(firstEncoding == secondEncoding)
    }

    @Test("filter validation mirrors the server clause matrix and limits")
    func filterValidation() {
        let valid: [BrowseFilterNode] = [
            .clause(field: .title, op: .contains, value: .text("Dune")),
            .clause(field: .kind, op: .eq, value: .text("movie")),
            .clause(field: .kind, op: .notIn, value: .textList(["music"])),
            .clause(field: .genre, op: .inList, value: .textList(["g1"])),
            .clause(field: .year, op: .gte, value: .number(2000)),
            .clause(field: .rating, op: .gte, value: .float(7.5)),
            .clause(field: .rating, op: .lte, value: .number(9)),
            .clause(field: .runtime, op: .lt, value: .number(120)),
            .clause(field: .added, op: .gt, value: .number(1000)),
            .clause(field: .addedWithinDays, op: .eq, value: .number(30)),
            .clause(field: .releaseDate, op: .lte, value: .number(1_700_000_000)),
            .clause(field: .contentRating, op: .inList, value: .textList(["PG-13"])),
            .clause(field: .library, op: .notEq, value: .text("lib")),
            .clause(field: .person, op: .notIn, value: .textList(["p1"])),
            .clause(field: .watched, op: .eq, value: .bool(true)),
            .clause(field: .unmatched, op: .eq, value: .bool(false)),
            .clause(field: .company, op: .contains, value: .text("A24")),
            .clause(field: .network, op: .contains, value: .text("HBO")),
            .clause(field: .originalLanguage, op: .inList, value: .textList(["en", "fr"])),
            .clause(field: .country, op: .eq, value: .text("US")),
            .clause(field: .marinerScore, op: .gte, value: .float(80)),
            .clause(
                field: .providerScore,
                op: .gte,
                value: .providerScore(provider: "tmdb", metric: "user_rating", threshold: 80)
            ),
        ]
        for node in valid {
            #expect(node.validationIssue() == nil)
        }
        #expect(BrowseFilterNode.clause(field: "future", op: "eq", value: .text("x")).validationIssue()
            == .unknownField("future"))
        #expect(BrowseFilterNode.clause(field: "year", op: "sideways", value: .number(1)).validationIssue()
            == .unknownOperator("sideways"))
        #expect(BrowseFilterNode.clause(field: .genre, op: .eq, value: .text("g1")).validationIssue()
            == .unsupportedOperator(field: "genre", operator: "eq"))
        #expect(BrowseFilterNode.clause(field: .year, op: .gte, value: .float(2000)).validationIssue()
            == .invalidValue(field: "year"))
        #expect(BrowseFilterNode.clause(field: .title, op: .contains, value: .text("  ")).validationIssue()
            == .emptyValue(field: "title"))
        #expect(BrowseFilterNode.clause(field: .genre, op: .inList, value: .textList([])).validationIssue()
            == .emptyValue(field: "genre"))
        #expect(BrowseFilterNode.clause(field: .addedWithinDays, op: .eq, value: .number(0)).validationIssue()
            == .outOfRange(field: "added_within_days"))
        #expect(BrowseFilterNode.clause(field: .marinerScore, op: .gte, value: .float(101)).validationIssue()
            == .outOfRange(field: "mariner_score"))
        #expect(BrowseFilterNode.clause(field: .rating, op: .gte, value: .float(.infinity)).validationIssue()
            == .nonFiniteNumber(field: "rating"))
        #expect(BrowseFilterNode.clause(
            field: .providerScore,
            op: .gte,
            value: .providerScore(provider: "", metric: "user_rating", threshold: 80)
        ).validationIssue() == .invalidValue(field: "provider_score"))
        #expect(BrowseFilterNode.clause(
            field: .providerScore,
            op: .gte,
            value: .providerScore(provider: "tmdb", metric: "unknown", threshold: 80)
        ).validationIssue() == .invalidValue(field: "provider_score"))
        #expect(BrowseFilterNode.clause(
            field: .providerScore,
            op: .gte,
            value: .providerScore(provider: "tmdb", metric: "user_rating", threshold: 100.5)
        ).validationIssue() == .outOfRange(field: "provider_score"))
        #expect(BrowseFilterNode.clause(
            field: .genre,
            op: .inList,
            value: .textList((0..<(BrowseFilterLimits.maxListValues + 1)).map(String.init))
        ).validationIssue() == .listTooLong(field: "genre"))

        let low = BrowseFilterNode.clause(field: .year, op: .gte, value: .number(1990))
        #expect(BrowseFilterNode.group(conjunction: .and, children: []).validationIssue() == .emptyGroup)
        #expect(BrowseFilterNode.group(conjunction: "xor", children: [low]).validationIssue()
            == .unknownConjunction("xor"))
        let wide = BrowseFilterNode.group(
            conjunction: .or,
            children: Array(repeating: low, count: BrowseFilterLimits.maxChildren + 1)
        )
        #expect(wide.validationIssue() == .groupTooWide)
        var depthEight = low
        for _ in 0..<BrowseFilterLimits.maxDepth {
            depthEight = .group(conjunction: .and, children: [depthEight])
        }
        #expect(depthEight.validationIssue() == nil)
        let depthNine = BrowseFilterNode.group(conjunction: .and, children: [depthEight])
        #expect(depthNine.validationIssue() == .groupTooDeep)
    }

    @Test("persisted filter JSON decodes to a node and absorbs every supported clause")
    func persistedRules() throws {
        let json = """
        {"kind":"group","conjunction":"and","children":[
          {"kind":"clause","field":"kind","operator":"in","value":{"type":"text_list","value":["movie","tv"]}},
          {"kind":"clause","field":"genre","operator":"in","value":{"type":"text_list","value":["g1"]}},
          {"kind":"clause","field":"year","operator":"lte","value":{"type":"number","value":2020}},
          {"kind":"clause","field":"rating","operator":"gte","value":{"type":"float","value":7.5}},
          {"kind":"clause","field":"rating","operator":"lte","value":{"type":"number","value":9}},
          {"kind":"clause","field":"mariner_score","operator":"gte","value":{"type":"float","value":80}},
          {"kind":"clause","field":"runtime","operator":"gte","value":{"type":"number","value":90}},
          {"kind":"clause","field":"release_date","operator":"lte","value":{"type":"number","value":1700000000}},
          {"kind":"clause","field":"unmatched","operator":"eq","value":{"type":"bool","value":true}},
          {"kind":"clause","field":"company","operator":"contains","value":{"type":"text","value":"A24"}},
          {"kind":"clause","field":"network","operator":"contains","value":{"type":"text","value":"HBO"}},
          {"kind":"clause","field":"original_language","operator":"eq","value":{"type":"text","value":"en"}},
          {"kind":"clause","field":"country","operator":"eq","value":{"type":"text","value":"US"}},
          {"kind":"clause","field":"title","operator":"contains","value":{"type":"text","value":"Dune"}},
          {"kind":"clause","field":"provider_score","operator":"gte","value":{"type":"provider_score","value":{"provider":"rottentomatoes","metric":"critic_rating","threshold":80}}},
          {"kind":"clause","field":"future_field","operator":"eq","value":{"type":"text","value":"keep"}},
          {"kind":"group","conjunction":"or","children":[
            {"kind":"clause","field":"watched","operator":"eq","value":{"type":"bool","value":true}},
            {"kind":"clause","field":"rating","operator":"gte","value":{"type":"float","value":8.5}}
          ]},
          {"kind":"clause","field":"kind","operator":"eq","value":{"type":"text","value":"movie"}}
        ]}
        """
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        guard let parsed = BrowseFilterNode(json: value) else {
            Issue.record("expected a decodable filter node")
            return
        }
        #expect(parsed.clauseCount == 19)
        let split = BrowseFilter.splitRules(value)
        let filter = split.filter
        #expect(filter.kinds == ["movie", "tv"])
        #expect(filter.genres == ["g1"])
        #expect(filter.yearTo == 2020)
        #expect(filter.ratingMin == 7.5)
        #expect(filter.ratingMax == 9)
        #expect(filter.marinerScoreMin == 80)
        #expect(filter.runtimeMin == 90)
        #expect(filter.releaseDateTo == 1_700_000_000)
        #expect(filter.unmatched == true)
        #expect(filter.companyContains == "A24")
        #expect(filter.networkContains == "HBO")
        #expect(filter.originalLanguage == "en")
        #expect(filter.country == "US")
        #expect(filter.titleContains == "Dune")
        #expect(filter.providerScore == BrowseProviderScoreFilter(
            provider: "rottentomatoes",
            metric: "critic_rating",
            threshold: 80,
            op: .gte
        ))
        #expect(filter.minimumRating == nil)
        #expect(filter.minimumYear == nil)
        #expect(split.retained.count == 3)
        #expect(split.retained[0].objectValue?["field"] == .string("future_field"))
        #expect(split.retained[1].objectValue?["kind"] == .string("group"))
        #expect(split.retained[1].objectValue?["conjunction"] == .string("or"))
        #expect(split.retained[2].objectValue?["operator"] == .string("eq"))
        let unknownEncoded = try #require(filter.node)
        #expect(unknownEncoded.validationIssue() == nil)
        let object = try jsonObject(unknownEncoded)
        #expect(object["kind"] as? String == "group")
    }

    @Test("filter node decoding rejects malformed or extended unknown shapes")
    func malformedPersistedNodes() throws {
        let good = #"{"kind":"clause","field":"year","operator":"gte","value":{"type":"number","value":2000}}"#
        #expect(BrowseFilterNode(json: try JSONDecoder().decode(JSONValue.self, from: Data(good.utf8))) != nil)
        let wrongNumber = #"{"kind":"clause","field":"year","operator":"gte","value":{"type":"number","value":2000.5}}"#
        #expect(BrowseFilterNode(json: try JSONDecoder().decode(JSONValue.self, from: Data(wrongNumber.utf8))) == nil)
        let unknownType = #"{"kind":"clause","field":"future","operator":"eq","value":{"type":"future","value":1}}"#
        #expect(BrowseFilterNode(json: try JSONDecoder().decode(JSONValue.self, from: Data(unknownType.utf8))) == nil)
        let extraKey = #"{"kind":"clause","field":"year","operator":"gte","value":{"type":"number","value":2000},"extra":true}"#
        #expect(BrowseFilterNode(json: try JSONDecoder().decode(JSONValue.self, from: Data(extraKey.utf8))) == nil)
        let nested = #"{"kind":"group","conjunction":"or","children":[\#(good)]}"#
        #expect(BrowseFilterNode(json: try JSONDecoder().decode(JSONValue.self, from: Data(nested.utf8)))?.clauseCount == 1)
    }

    @Test("removing a filter clause clears only that clause")
    func removingClauses() {
        let provider = BrowseProviderScoreFilter(provider: "tmdb", threshold: 70)
        let filter = BrowseFilter(
            kind: "movie",
            watched: true,
            addedWithinDays: 14,
            titleContains: "Dune",
            kinds: ["tv"],
            genres: ["g1"],
            contentRatings: ["PG-13"],
            libraries: ["lib"],
            people: ["p1"],
            yearFrom: 1990,
            yearTo: 2020,
            ratingMin: 7.5,
            ratingMax: 9,
            marinerScoreMin: 60,
            marinerScoreMax: 95,
            runtimeMin: 90,
            runtimeMax: 150,
            releaseDateFrom: 1,
            releaseDateTo: 2,
            unmatched: true,
            companyContains: "A24",
            networkContains: "HBO",
            originalLanguage: "en",
            country: "US",
            providerScore: provider
        )
        var updated = filter
        updated = updated.removingClause(field: "genre", op: "in")
        #expect(updated.genres.isEmpty)
        #expect(updated.libraries == ["lib"])
        updated = updated.removingClause(field: "rating", op: "gte")
        #expect(updated.ratingMin == nil)
        #expect(updated.ratingMax == 9)
        updated = updated.removingClause(field: "rating", op: "lte")
        #expect(updated.ratingMax == nil)
        updated = updated.removingClause(field: "year", op: "lte")
        #expect(updated.yearTo == nil)
        #expect(updated.yearFrom == 1990)
        updated = updated.removingClause(field: "provider_score", op: "gte")
        #expect(updated.providerScore == nil)
        updated = updated.removingClause(field: "kind", op: "in")
        #expect(updated.kinds.isEmpty)
        #expect(updated.kind == "movie")
        updated = updated.removingClause(field: "kind", op: "eq")
        #expect(updated.kind == nil)
        updated = updated.removingClause(field: "watched", op: "eq")
        #expect(updated.watched == nil)
        updated = updated.removingClause(field: "added_within_days", op: "eq")
        #expect(updated.addedWithinDays == nil)
        updated = updated.removingClause(field: "unmatched", op: "eq")
        #expect(updated.unmatched == nil)
        updated = updated.removingClause(field: "title", op: "contains")
        updated = updated.removingClause(field: "content_rating", op: "in")
        updated = updated.removingClause(field: "library", op: "in")
        updated = updated.removingClause(field: "person", op: "in")
        updated = updated.removingClause(field: "mariner_score", op: "gte")
        updated = updated.removingClause(field: "mariner_score", op: "lte")
        updated = updated.removingClause(field: "runtime", op: "gte")
        updated = updated.removingClause(field: "runtime", op: "lte")
        updated = updated.removingClause(field: "release_date", op: "gte")
        updated = updated.removingClause(field: "release_date", op: "lte")
        updated = updated.removingClause(field: "company", op: "contains")
        updated = updated.removingClause(field: "network", op: "contains")
        updated = updated.removingClause(field: "original_language", op: "eq")
        updated = updated.removingClause(field: "country", op: "eq")
        updated = updated.removingClause(field: "year", op: "gte")
        #expect(updated.isEmpty)
    }

    @Test("filter drafts validate inputs, build deterministic filters and reset")
    func filterDraft() throws {
        var draft = BrowseFilterDraft()
        #expect(draft.isEmpty)
        #expect(draft.appliedCount == 0)
        #expect(draft.validationIssue == nil)
        #expect(draft.appliedFilter?.isEmpty == true)

        draft.toggleKind("tv")
        draft.toggleKind("movie")
        draft.toggleKind("tv")
        draft.toggleKind("tv")
        #expect(draft.kinds == ["movie", "tv"])
        draft.toggleGenre("g1")
        draft.toggleContentRating("PG-13")
        draft.toggleLibrary("lib")
        draft.togglePerson("p1")
        draft.watched = false
        draft.addedWithinDays = 30
        draft.titleText = " Dune "
        draft.yearFromText = "1990"
        draft.yearToText = "2020"
        draft.ratingMinText = "7.5"
        draft.ratingMaxText = "9"
        draft.marinerScoreMinText = "150"
        draft.unmatched = true
        draft.companyText = " A24 "
        draft.networkText = "HBO"
        draft.languageText = "en"
        draft.countryText = "US"
        draft.providerThresholdText = "80"
        draft.conjunction = .or
        #expect(draft.validationIssue == .outOfRange(field: "mariner_score"))
        #expect(draft.appliedFilter == nil)
        #expect(!draft.isEmpty)

        draft.marinerScoreMinText = "80"
        draft.runtimeMinText = "90"
        draft.releaseDateToText = "1700000000"
        #expect(draft.validationIssue == nil)
        let filter = try #require(draft.appliedFilter)
        #expect(draft.appliedCount == filter.clauseCount)
        #expect(filter.conjunction == .or)
        #expect(filter.kinds == ["movie", "tv"])
        #expect(filter.titleContains == "Dune")
        #expect(filter.companyContains == "A24")
        #expect(filter.yearFrom == 1990)
        #expect(filter.yearTo == 2020)
        #expect(filter.ratingMin == 7.5)
        #expect(filter.ratingMax == 9)
        #expect(filter.marinerScoreMin == 80)
        #expect(filter.runtimeMin == 90)
        #expect(filter.releaseDateTo == 1_700_000_000)
        #expect(filter.unmatched == true)
        #expect(filter.providerScore == BrowseProviderScoreFilter(
            provider: "tmdb",
            metric: "user_rating",
            threshold: 80,
            op: .gte
        ))
        #expect(filter.validationIssue == nil)
        let deterministic = JSONEncoder()
        deterministic.outputFormatting = [.sortedKeys]
        let first = try deterministic.encode(try #require(filter.node))
        let second = try deterministic.encode(try #require(draft.appliedFilter?.node))
        #expect(first == second)

        draft.reset()
        #expect(draft.isEmpty)
        #expect(draft.appliedCount == 0)
        #expect(draft.conjunction == .and)
        #expect(draft.kinds.isEmpty)
        #expect(draft.provider == BrowseFilterDraft.defaultProvider)
    }

    @Test("filter draft reports invalid numbers, ranges and provider inputs")
    func filterDraftValidation() {
        var draft = BrowseFilterDraft()
        draft.yearFromText = "2000.5"
        #expect(draft.validationIssue == .notAWholeNumber(field: "year"))
        draft.yearFromText = "abc"
        #expect(draft.validationIssue == .notANumber(field: "year"))
        draft.yearFromText = ""
        draft.runtimeMinText = "-1"
        #expect(draft.validationIssue == .outOfRange(field: "runtime"))
        draft.runtimeMinText = ""
        draft.releaseDateFromText = "-2"
        #expect(draft.validationIssue == .outOfRange(field: "release_date"))
        draft.releaseDateFromText = ""
        draft.ratingMinText = "seven"
        #expect(draft.validationIssue == .notANumber(field: "rating"))
        draft.ratingMinText = "7.5"
        #expect(draft.validationIssue == nil)
        draft.marinerScoreMaxText = "101"
        #expect(draft.validationIssue == .outOfRange(field: "mariner_score"))
        draft.marinerScoreMaxText = "nan"
        #expect(draft.validationIssue == .notANumber(field: "mariner_score"))
        draft.marinerScoreMaxText = ""
        draft.providerThresholdText = "101"
        #expect(draft.validationIssue == .outOfRange(field: "provider_score"))
        draft.providerThresholdText = "80"
        draft.provider = " "
        #expect(draft.validationIssue == .invalidProviderScore)
        draft.provider = "tvdb"
        draft.metric = "bogus"
        #expect(draft.validationIssue == .invalidProviderScore)
        draft.metric = BrowseScoreMetric.popularity.rawValue
        #expect(draft.validationIssue == nil)
        draft.providerThresholdText = "  "
        #expect(draft.validationIssue == nil)
        #expect(draft.appliedFilter?.providerScore == nil)
    }

    @Test("filter draft maps legacy values and preserves persisted provider operators")
    func filterDraftMapping() throws {
        let original = BrowseFilter(
            kind: "movie",
            watched: true,
            addedWithinDays: 14,
            minimumRating: 8,
            minimumYear: 2000,
            unmatched: false,
            providerScore: BrowseProviderScoreFilter(
                provider: "tvdb",
                metric: "critic_rating",
                threshold: 72,
                op: .lte
            )
        )
        var draft = BrowseFilterDraft(filter: original)
        #expect(draft.kinds == ["movie"])
        #expect(draft.watched == true)
        #expect(draft.addedWithinDays == 14)
        #expect(draft.yearFromText == "2000")
        #expect(draft.ratingMinText == "8")
        #expect(draft.unmatched == false)
        #expect(draft.provider == "tvdb")
        #expect(draft.metric == "critic_rating")
        #expect(draft.providerThresholdText == "72")
        #expect(draft.providerOperator == .lte)
        #expect(draft.validationIssue == nil)
        let applied = try #require(draft.appliedFilter)
        #expect(applied.kinds == ["movie"])
        #expect(applied.yearFrom == 2000)
        #expect(applied.ratingMin == 8)
        #expect(applied.unmatched == false)
        #expect(applied.providerScore?.op == .lte)
        #expect(applied.providerScore?.provider == "tvdb")
        #expect(applied.clauseCount == 7)
        #expect(draft.appliedCount == 7)

        draft.runtimeMinText = "0"
        draft.releaseDateFromText = "0"
        #expect(draft.validationIssue == nil)
    }

    @Test("sort drafts edit ordered levels without duplicate fields")
    func sortDraft() {
        var draft = BrowseSortDraft(sorts: [.ratingDesc, .ratingAsc], defaultSort: .titleAsc)
        #expect(draft.tokens == ["rating_desc"])
        #expect(draft.canAddTiebreaker)
        let addedYear = draft.addTiebreaker()
        #expect(addedYear)
        #expect(draft.tokens == ["rating_desc", "year_desc"])
        let addedTitle = draft.addTiebreaker()
        #expect(addedTitle)
        #expect(draft.tokens == ["rating_desc", "year_desc", "title_desc"])
        #expect(draft.availableFields(at: 0).contains(.rating))
        #expect(!draft.availableFields(at: 0).contains(.year))
        #expect(draft.availableFields(at: 0).contains(.updated))
        draft.setField(.year, at: 0)
        #expect(draft.tokens == ["rating_desc", "year_desc", "title_desc"])
        draft.setField(.updated, at: 0)
        #expect(draft.tokens == ["updated_desc", "year_desc", "title_desc"])
        draft.toggleDirection(at: 0)
        #expect(draft.tokens == ["updated_asc", "year_desc", "title_desc"])
        draft.setDirection(.desc, at: 2)
        #expect(draft.tokens == ["updated_asc", "year_desc", "title_desc"])
        #expect(draft.canRemove(at: 0))
        draft.remove(at: 0)
        #expect(draft.tokens == ["year_desc", "title_desc"])
        draft.remove(at: 0)
        #expect(draft.tokens == ["title_desc"])
        #expect(!draft.canRemove(at: 0))
        draft.remove(at: 0)
        #expect(draft.tokens == ["title_desc"])
        draft.reset()
        #expect(draft.tokens == ["title_asc"])
        #expect(draft.primary == .titleAsc)
        #expect(draft.appliedSorts == [.titleAsc])
    }

    @Test("new browse, favorites and item action strings exist in all six locales")
    func browseLocalization() {
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            #expect(!catalog.browse.sortPrimary.isEmpty)
            #expect(!catalog.browse.sortThenBy.isEmpty)
            #expect(!catalog.browse.sortAscending.isEmpty)
            #expect(!catalog.browse.sortDescending.isEmpty)
            #expect(!catalog.browse.addTiebreaker.isEmpty)
            #expect(!catalog.browse.removeSort.isEmpty)
            for field in BrowseSortField.allCases {
                #expect(!field.label(in: catalog).isEmpty, "\(locale.rawValue) \(field.rawValue)")
            }
            for field in BrowseFilterField.allCases {
                #expect(!field.label(in: catalog).isEmpty, "\(locale.rawValue) \(field.rawValue)")
            }
            #expect(!catalog.browse.filterPersonPlaceholder.isEmpty)
            #expect(!catalog.browse.filterProviderScore.isEmpty)
            #expect(!catalog.browse.scoreMetricCritic.isEmpty)
            #expect(!catalog.browse.validationProviderScore.isEmpty)
            #expect(catalog.appliedFilterCount(3).contains("3"))
            #expect(!catalog.favorites.emptyAction.isEmpty)
            #expect(!catalog.favorites.noMatchesTitle.isEmpty)
            #expect(!catalog.favorites.noMatchesBody.isEmpty)
            #expect(catalog.moreActions("Ada").contains("Ada"))
            #expect(catalog.downloadNamed("Ada").contains("Ada"))
            #expect(catalog.addToCollectionNamed("Ada").contains("Ada"))
            #expect(!catalog.itemActions.play.isEmpty)
            #expect(!catalog.itemActions.download.isEmpty)
            let message = BrowseFilterValidationIssue.notANumber(field: "year").localizedMessage(in: catalog)
            #expect(message.contains(catalog.browse.filterYear))
        }
    }
}

@Suite("People search store")
@MainActor
struct PeopleSearchStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
    }

    @Test("short queries stay local, results publish and stale searches are fenced")
    func peopleSearch() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: #"{"items":[],"people":[{"id":"p1","name":"Ada","credit_count":2}],"suggestion":null,"total":0,"offset":0,"limit":8}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PeopleSearchStore()

        await store.search(query: " a ", client: mariner)
        #expect(log.requests.isEmpty)
        #expect(store.people.isEmpty)
        #expect(!store.isLoading)

        await store.search(query: "ada", client: mariner)
        #expect(store.people.map(\.id) == ["p1"])
        #expect(!store.isLoading)
        #expect(log.requests.count == 1)
        let firstURL = try #require(log.requests[0].url)
        let components = try #require(URLComponents(url: firstURL, resolvingAgainstBaseURL: false))
        #expect(components.path == "/api/v1/search")
        #expect(components.queryItems?.first(where: { $0.name == "q" })?.value == "ada")
        #expect(components.queryItems?.first(where: { $0.name == "limit" })?.value == "8")

        let barrier = ResponseBarrier()
        stub.setHandler { _ in barrier.hold(.init(json: #"{"items":[],"people":[{"id":"old","name":"Old","credit_count":1}],"suggestion":null,"total":0,"offset":0,"limit":8}"#)) }
        let stale = Task { await store.search(query: "old", client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { _ in .init(json: #"{"items":[],"people":[{"id":"new","name":"New","credit_count":1}],"suggestion":null,"total":0,"offset":0,"limit":8}"#) }
        await store.search(query: "new", client: mariner)
        barrier.release()
        await stale.value
        #expect(store.people.map(\.id) == ["new"])
        #expect(!store.isLoading)

        await store.search(query: "x", client: mariner)
        #expect(store.people.isEmpty)
        #expect(!store.isLoading)
    }

    @Test("people search flags expired sessions and clears on demand")
    func peopleSearchFailure() async {
        let stub = StubSession { _ in .init(status: 401, json: #"{"code":"unauthorized","message":"authentication required"}"#) }
        defer { stub.invalidate() }
        let store = PeopleSearchStore()
        await store.search(query: "ada", client: client(stub))
        #expect(store.authExpired)
        #expect(store.people.isEmpty)
        #expect(store.errorMessage != nil)
        store.clear()
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
    }
}

@Suite("Browse active filter chip names")
struct BrowseChipLabelTests {
    @Test("active chips resolve genre, library and person names instead of ids")
    func namedChips() {
        let filter = BrowseFilter(
            genres: ["g1"],
            libraries: ["lib1"],
            people: ["p1"]
        )
        let chips = filter.chipItems(
            strings: .english,
            libraryNames: ["lib1": "Cinema"],
            genreNames: ["g1": "Drama"],
            personNames: ["p1": "Ada Lovelace"]
        )
        let labels = chips.map(\.label).joined(separator: " | ")
        #expect(labels.contains("Drama"))
        #expect(labels.contains("Cinema"))
        #expect(labels.contains("Ada Lovelace"))
        #expect(!labels.contains("g1"))
        #expect(!labels.contains("lib1"))
        #expect(!labels.contains("p1"))
    }

    @Test("filter draft rejects a non-positive added window and maps generic validation copy")
    func draftAddedWindowAndValidationCopy() {
        let draft = BrowseFilterDraft(filter: BrowseFilter(addedWithinDays: 0))
        #expect(draft.validationIssue == .outOfRange(field: "added_within_days"))
        #expect(draft.appliedFilter == nil)
        #expect(
            BrowseFilterValidationIssue.unsupportedOperator(field: "title", operator: "eq")
                .localizedMessage(in: .english) == AppStrings.english.browse.validationGeneric
        )
        #expect(
            BrowseFilterValidationIssue.notANumber(field: "year")
                .localizedMessage(in: .english)
                .contains(AppStrings.english.browse.filterYear)
        )
    }
}
