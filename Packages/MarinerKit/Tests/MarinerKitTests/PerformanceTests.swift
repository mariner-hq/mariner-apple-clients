import Foundation
import Testing
@testable import MarinerKit

@Suite("Store state")
struct StoreStateTests {
    @Test("store outcome maps errors into primary, pagination and mutation channels")
    func outcomeChannels() {
        var state = StoreLoadState()
        state.beginLoad()
        #expect(state.isLoading)
        #expect(state.errorMessage == nil)
        #expect(state.loadMoreError == nil)

        let success: StoreOutcome<Int> = .success(7)
        #expect(success.applyPrimary(to: &state) == 7)
        #expect(!state.authExpired)
        state.finishLoad()
        #expect(!state.isLoading)

        state.authExpired = true
        let unauthorized: StoreOutcome<Int> = .unauthorized
        #expect(unauthorized.applyPrimary(to: &state) == nil)
        #expect(state.authExpired)
        #expect(state.errorMessage == StoreOutcome<Int>.unauthorizedMessage)

        state.beginLoadMore()
        #expect(state.isLoadingMore)
        #expect(state.loadMoreError == nil)
        let failure: StoreOutcome<Int> = .failure("page failed")
        #expect(failure.applyLoadMore(to: &state) == nil)
        #expect(state.loadMoreError == "page failed")
        state.finishLoadMore()
        #expect(!state.isLoadingMore)

        state.beginMutation()
        #expect(state.isMutating)
        let mutationFailure: StoreOutcome<Void> = .failure("mutation failed")
        mutationFailure.applyMutation(to: &state)
        #expect(state.errorMessage == "mutation failed")
        state.finishMutation()
        #expect(!state.isMutating)
    }

    @Test("store operation maps thrown errors into typed outcomes")
    @MainActor
    func operationMapping() async {
        let value = await StoreOperation.run { 42 }
        #expect(value.value == 42)
        #expect(!value.isUnauthorized)

        let unauthorized = await StoreOperation.run {
            throw MarinerError.unauthorized
        }
        #expect(unauthorized.isUnauthorized)
        #expect(unauthorized.value == nil)

        let failure = await StoreOperation.run {
            throw MarinerError.server(status: 500, code: "internal_error", message: "nope")
        }
        if case let .failure(message) = failure {
            #expect(message == "nope")
        } else {
            Issue.record("expected failure outcome")
        }
    }

    @Test("store pagination dedupes while preserving order")
    func paginationDedupe() {
        var items: [String] = []
        StorePagination.appendUnique(["b", "a", "b"], to: &items) { $0 }
        #expect(items == ["b", "a"])
        StorePagination.appendUnique(["a", "c", "d", "c"], to: &items) { $0 }
        #expect(items == ["b", "a", "c", "d"])
        StorePagination.appendUnique([], to: &items) { $0 }
        #expect(items == ["b", "a", "c", "d"])
    }
}

@Suite("Performance and memory bounds")
struct PerformanceTests {
    private func measure(
        _ name: String,
        iterations: Int,
        _ body: () throws -> Void
    ) rethrows -> Duration {
        let clock = ContinuousClock()
        let start = clock.now
        try body()
        let elapsed = start.duration(to: clock.now)
        let milliseconds = Double(elapsed.components.seconds) * 1000
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000
        let label = String(format: "[perf] %@: %.2f ms (%d iterations)", name, milliseconds, iterations)
        print(label)
        return elapsed
    }

    @Test("paginated dedupe stays bounded and fast across overlapping pages")
    func paginationDedupePerformance() throws {
        let uniqueCount = 2_000
        let duplicatePages = 120
        let pageSize = 200
        let firstPage = (0..<uniqueCount).map { "item-\($0)" }
        let duplicatePage = (0..<pageSize).map { "item-\($0)" }
        var items: [String] = []

        let elapsed = measure("pagination dedupe", iterations: duplicatePages * pageSize) {
            StorePagination.appendUnique(firstPage, to: &items) { $0 }
            for _ in 0..<duplicatePages {
                StorePagination.appendUnique(duplicatePage, to: &items) { $0 }
            }
        }

        #expect(items.count == uniqueCount, "dedupe must stay bounded to unique ids")
        #expect(items.first == "item-0")
        #expect(items.last == "item-\(uniqueCount - 1)")
        #expect(elapsed < .seconds(5))
    }

    @Test("browse filter encoding stays deterministic and fast")
    func filterEncodingPerformance() throws {
        let filter = BrowseFilter(
            kind: "movie",
            watched: true,
            addedWithinDays: 30,
            minimumRating: 70,
            minimumYear: 1990
        )
        let request = BrowseRequest(
            scope: .library(id: "lib"),
            sorts: [.titleAsc, .ratingDesc],
            limit: 40,
            filter: filter.node
        )
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        var encoded = Data()

        let elapsed = try measure("browse filter encoding", iterations: 2_000) {
            for _ in 0..<2_000 {
                encoded = try encoder.encode(request)
            }
        }

        let object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        let scopeObject = try #require(object["scope"] as? [String: Any])
        #expect(scopeObject["kind"] as? String == "library")
        #expect(scopeObject["id"] as? String == "lib")
        #expect(object["sorts"] as? [String] == ["title_asc", "rating_desc"])
        let filterObject = try #require(object["filter"] as? [String: Any])
        #expect(filterObject["kind"] as? String == "group")
        let children = try #require(filterObject["children"] as? [[String: Any]])
        #expect(children.count == 5)
        #expect(elapsed < .seconds(5))
    }

    @Test("JSON value parsing handles nested payloads deterministically and fast")
    func jsonValueParsingPerformance() throws {
        let json = #"{"name":"sample","enabled":true,"count":42,"ratio":0.75,"tags":["a","b","c"],"nested":{"items":[{"id":1},{"id":2}]},"nothing":null}"#
        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        var parsed: JSONValue?

        let elapsed = try measure("JSON value parsing", iterations: 3_000) {
            for _ in 0..<3_000 {
                parsed = try decoder.decode(JSONValue.self, from: data)
            }
        }

        let value = try #require(parsed)
        let object = try #require(value.objectValue)
        #expect(object["name"]?.stringValue == "sample")
        #expect(object["enabled"]?.boolValue == true)
        #expect(object["count"]?.intValue == 42)
        #expect(object["ratio"]?.doubleValue == 0.75)
        #expect(object["tags"]?.arrayValue?.count == 3)
        #expect(object["nested"]?.objectValue?["items"]?.arrayValue?.count == 2)
        #expect(value.hashValue == JSONValue.object(object).hashValue)
        #expect(elapsed < .seconds(5))
    }

    @Test("large model decoding stays fast and deterministic")
    func largeModelDecodingPerformance() throws {
        let itemCount = 1_500
        let entries = (0..<itemCount).map { index in
            #"{"kind":"movie","item":{"id":"m\#(index)","library_id":"lib","title":"Title \#(index)","year":2024,"overview":"A compact overview for item \#(index).","favorited":false}}"#
        }.joined(separator: ",")
        let json = #"{"items":[\#(entries)],"total":\#(itemCount),"offset":0,"limit":\#(itemCount),"next_cursor":null}"#
        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var page: PaginatedLibraryEntries?

        let elapsed = try measure("large model decoding", iterations: 10) {
            for _ in 0..<10 {
                page = try decoder.decode(PaginatedLibraryEntries.self, from: data)
            }
        }

        let decoded = try #require(page)
        #expect(decoded.items.count == itemCount)
        #expect(decoded.items.last?.id == "m\(itemCount - 1)")
        #expect(decoded.total == itemCount)
        #expect(data.count > 100_000)
        print("[perf] large model payload: \(data.count) bytes, \(itemCount) entries")
        #expect(elapsed < .seconds(10))
    }

    @Test("path sanitization rejects traversal and stays fast")
    func pathSanitizationPerformance() throws {
        let adversarial = "../../etc/passwd?token=secret#frag/" + String(repeating: "a", count: 512)
        let encoded = MarinerEndpoint.component("a/b?c#d")
        #expect(!encoded.contains("/"))
        #expect(!encoded.contains("?"))
        #expect(!encoded.contains("#"))

        let folder = OfflineDownloads.folderName(for: adversarial)
        #expect(!folder.contains("/"))
        #expect(folder != "." && folder != "..")
        #expect(!folder.hasPrefix(".."))
        #expect(folder.count <= 96)

        var normalized: URL?
        let elapsed = measure("path sanitization", iterations: 5_000) {
            for _ in 0..<5_000 {
                _ = MarinerEndpoint.component(adversarial)
                _ = OfflineDownloads.folderName(for: adversarial)
                normalized = ServerAddress.normalize("https://example.test:8443/prefix/?a=1#frag")
            }
        }
        #expect(normalized?.absoluteString == "https://example.test:8443/prefix")
        #expect(elapsed < .seconds(5))
    }

    @Test("network cache and request bounds are explicit")
    func cacheAndMemoryBounds() {
        let session = URLSession.mariner()
        defer { session.invalidateAndCancel() }
        #expect(session.configuration.urlCache == nil)
        #expect(session.configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(session.configuration.httpCookieStorage == nil)
        #expect(!session.configuration.httpShouldSetCookies)
        #expect(session.configuration.timeoutIntervalForRequest == 30)
        #expect(session.configuration.timeoutIntervalForResource == 120)
    }
}
