import Foundation
import MarinerKit
import Testing
@testable import MarinerMac

// MARK: - Isolated fixture transport

private final class MacBrowseTestURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            json: String = "{}"
        ) {
            self.status = status
            self.headers = headers
            body = Data(json.utf8)
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub
    fileprivate static let header = "X-Mac-Browse-Test-Stub"

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: Handler] = [:]

        func register(_ handler: @escaping Handler, for token: String) {
            lock.withLock { handlers[token] = handler }
        }

        func handler(for token: String?) -> Handler? {
            guard let token else { return nil }
            return lock.withLock { handlers[token] }
        }

        func unregister(_ token: String) {
            lock.withLock { handlers[token] = nil }
        }
    }

    private static let registry = Registry()

    fileprivate static func register(_ handler: @escaping Handler, for token: String) {
        registry.register(handler, for: token)
    }

    fileprivate static func unregister(_ token: String) {
        registry.unregister(token)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.registry.handler(
            for: request.value(forHTTPHeaderField: Self.header)
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            var handlerRequest = request
            handlerRequest.setValue(nil, forHTTPHeaderField: Self.header)
            let stub = try handler(handlerRequest)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: stub.status,
                      httpVersion: "HTTP/1.1",
                      headerFields: stub.headers
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty {
                client?.urlProtocol(self, didLoad: stub.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class MacBrowseTestStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping MacBrowseTestURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacBrowseTestURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [MacBrowseTestURLProtocol.header: token]
        session = URLSession(configuration: configuration)
        MacBrowseTestURLProtocol.register(handler, for: token)
    }

    func invalidate() {
        MacBrowseTestURLProtocol.unregister(token)
        session.invalidateAndCancel()
    }

    deinit {
        MacBrowseTestURLProtocol.unregister(token)
    }
}

private final class MacBrowseTestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        lock.withLock { storage.append(request) }
    }
}

private final class MacBrowseTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.withLock {
            let current = value
            value += 1
            return current
        }
    }
}

private func macBrowseTestRequestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        if read <= 0 { break }
        data.append(buffer, count: read)
    }
    return data
}

private func macBrowseTestBodyObject(_ request: URLRequest) throws -> [String: Any] {
    let data = macBrowseTestRequestBody(request)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func macBrowseEntryPageJSON(
    ids: [String],
    total: Int,
    nextCursor: String? = nil,
    offset: Int = 0,
    limit: Int = 40
) -> String {
    let items = ids.map {
        #"{"kind":"movie","item":{"id":"\#($0)","library_id":"films","title":"Title \#($0)","favorited":false}}"#
    }.joined(separator: ",")
    let cursor = nextCursor.map { "\"\($0)\"" } ?? "null"
    return "{\"items\":[\(items)],\"total\":\(total),\"offset\":\(offset),\"limit\":\(limit),\"next_cursor\":\(cursor)}"
}

private func macBrowseFavoritePageJSON(
    ids: [String],
    total: Int,
    offset: Int = 0,
    limit: Int = 40
) -> String {
    let items = ids.map {
        #"{"id":"\#($0)","library_id":"films","title":"Favorite \#($0)","favorited":true}"#
    }.joined(separator: ",")
    return "{\"items\":[\(items)],\"total\":\(total),\"offset\":\(offset),\"limit\":\(limit),\"next_cursor\":null}"
}

private func macBrowseBaseURL() throws -> URL {
    try #require(URL(string: "http://mariner.browse.test:7797"))
}

private func macBrowseUserFilter() throws -> BrowseFilterNode {
    var draft = MacBrowseFilterDraft()
    let root = draft.root.id
    let genreCandidate = draft.addClause(toGroup: root, field: .genre)
    let genre = try #require(genreCandidate)
    draft.updateClause(id: genre) { $0.list = ["g1"] }
    let yearCandidate = draft.addClause(toGroup: root, field: .year)
    let year = try #require(yearCandidate)
    draft.updateClause(id: year) { $0.text = "2020" }
    draft.setConjunction(groupID: root, conjunction: .or)
    return try #require(draft.appliedNode)
}

// MARK: - Browse store requests

@Suite("Mac browse store integration", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacBrowseStoreIntegrationTests {
    @Test("section browse sends pinned scope + recursive filter, keyset paging and compound sorts")
    func sectionBrowseRequests() async throws {
        let log = MacBrowseTestLog()
        let counter = MacBrowseTestCounter()
        let stub = MacBrowseTestStubSession { request in
            log.append(request)
            switch counter.next() {
            case 0:
                return .init(json: macBrowseEntryPageJSON(
                    ids: ["m3", "m1"],
                    total: 4,
                    nextCursor: "cursor-1"
                ))
            case 1:
                return .init(json: macBrowseEntryPageJSON(
                    ids: ["m2", "m3"],
                    total: 4,
                    nextCursor: nil
                ))
            default:
                return .init(json: macBrowseEntryPageJSON(
                    ids: ["m1", "m2"],
                    total: 2,
                    nextCursor: nil
                ))
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try macBrowseBaseURL(), token: "token", session: stub.session)
        let surface = MacBrowseSurface.section(.movie)
        let store = surface.makeStore(
            userFilter: try macBrowseUserFilter(),
            sorts: [.titleDesc, .yearAsc]
        )

        await store.load(client: client)
        #expect(store.items.map(\.id) == ["m3", "m1"])
        #expect(store.total == 4)
        #expect(store.hasMore)
        #expect(store.hasLoaded)
        #expect(!store.isLoading)
        #expect(store.errorMessage == nil)

        await store.loadMore(client: client)
        #expect(store.items.map(\.id) == ["m3", "m1", "m2"])
        #expect(store.total == 4)
        // The overlapping keyset page deduped m3; offset fallback can still
        // fetch the remaining server row because visible rows are below total.
        #expect(store.hasMore)

        await store.setSorts([.ratingDesc], client: client)
        #expect(store.items.map(\.id) == ["m1", "m2"])
        #expect(store.total == 2)
        #expect(store.sorts == [.ratingDesc])
        #expect(!store.hasMore)

        let requests = log.requests
        #expect(requests.count == 3)
        let first = requests[0]
        #expect(first.httpMethod == "POST")
        #expect(first.url?.path == "/api/v1/browse")
        let firstBody = try macBrowseTestBodyObject(first)
        let firstScope = try #require(firstBody["scope"] as? [String: Any])
        #expect(firstScope["kind"] as? String == "all")
        #expect(firstScope["id"] == nil)
        #expect(firstBody["sorts"] as? [String] == ["title_desc", "year_asc"])
        #expect(firstBody["limit"] as? Int == 40)
        #expect(firstBody["cursor"] == nil)
        let firstFilter = try #require(firstBody["filter"] as? [String: Any])
        #expect(firstFilter["kind"] as? String == "group")
        #expect(firstFilter["conjunction"] as? String == "and")
        let firstChildren = try #require(firstFilter["children"] as? [[String: Any]])
        #expect(firstChildren.count == 2)
        #expect(firstChildren[0]["field"] as? String == "kind")
        let pinnedValue = try #require(firstChildren[0]["value"] as? [String: Any])
        #expect(pinnedValue["value"] as? [String] == ["movie"])
        #expect(firstChildren[1]["kind"] as? String == "group")
        #expect(firstChildren[1]["conjunction"] as? String == "or")
        #expect((firstChildren[1]["children"] as? [[String: Any]])?.count == 2)

        let secondBody = try macBrowseTestBodyObject(requests[1])
        #expect(secondBody["cursor"] as? String == "cursor-1")
        #expect(secondBody["offset"] == nil)
        #expect(secondBody["sorts"] as? [String] == ["title_desc", "year_asc"])
        let secondFilter = try #require(secondBody["filter"] as? [String: Any])
        #expect(secondFilter["conjunction"] as? String == "and")

        let thirdBody = try macBrowseTestBodyObject(requests[2])
        #expect(thirdBody["sorts"] as? [String] == ["rating_desc"])
        #expect(thirdBody["cursor"] == nil)
        let thirdFilter = try #require(thirdBody["filter"] as? [String: Any])
        #expect(thirdFilter["conjunction"] as? String == "and")
    }

    @Test("browse refresh and load-more errors preserve rows and retry recovers")
    func browseErrorPreservation() async throws {
        let counter = MacBrowseTestCounter()
        let log = MacBrowseTestLog()
        let stub = MacBrowseTestStubSession { request in
            log.append(request)
            switch counter.next() {
            case 0:
                return .init(json: macBrowseEntryPageJSON(
                    ids: ["a", "b"],
                    total: 3,
                    nextCursor: "cursor-1"
                ))
            case 1:
                return .init(
                    status: 500,
                    json: #"{"code":"server_error","message":"Server busy"}"#
                )
            case 2:
                return .init(
                    status: 422,
                    json: #"{"code":"validation_error","message":"Bad page"}"#
                )
            default:
                return .init(json: macBrowseEntryPageJSON(
                    ids: ["c"],
                    total: 3,
                    nextCursor: nil
                ))
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try macBrowseBaseURL(), token: "token", session: stub.session)
        let store = MacBrowseSurface.library(
            MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 3)
        ).makeStore()

        await store.load(client: client)
        #expect(store.items.map(\.id) == ["a", "b"])

        await store.load(client: client)
        #expect(store.items.map(\.id) == ["a", "b"])
        #expect(store.hasLoaded)
        #expect(store.errorMessage != nil)
        #expect(store.isLoading == false)

        await store.loadMore(client: client)
        #expect(store.items.map(\.id) == ["a", "b"])
        #expect(store.loadMoreError != nil)
        #expect(store.hasMore)

        await store.loadMore(client: client)
        #expect(store.items.map(\.id) == ["a", "b", "c"])
        #expect(store.loadMoreError == nil)
        #expect(store.errorMessage != nil)
        #expect(store.total == 3)
        #expect(!store.hasMore)

        let requests = log.requests
        #expect(requests.count == 4)
        let firstBody = try macBrowseTestBodyObject(requests[0])
        let scope = try #require(firstBody["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "library")
        #expect(scope["id"] as? String == "films")
        #expect(firstBody["filter"] == nil)
        #expect(firstBody["sorts"] as? [String] == ["added_desc"])
        let retryBody = try macBrowseTestBodyObject(requests[3])
        #expect(retryBody["cursor"] as? String == "cursor-1")
        #expect(retryBody["offset"] == nil)
    }

    @Test("browse unauthorized flags expiry and a later success clears it")
    func browseExpiry() async throws {
        let counter = MacBrowseTestCounter()
        let stub = MacBrowseTestStubSession { _ in
            if counter.next() == 0 {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(json: macBrowseEntryPageJSON(ids: ["ok"], total: 1))
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try macBrowseBaseURL(), token: "token", session: stub.session)
        let store = MacBrowseSurface.section(.tv).makeStore()
        await store.load(client: client)
        #expect(store.authExpired)
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)
        await store.load(client: client)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(store.items.map(\.id) == ["ok"])
    }
}

// MARK: - Favorites listing store

@Suite("Mac favorites browse store", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacBrowseFavoritesStoreTests {
    @Test("favorites sends recursive filters, compound sorts and offset paging in server order")
    func favoritesRequests() async throws {
        let log = MacBrowseTestLog()
        let counter = MacBrowseTestCounter()
        let userFilter = try macBrowseUserFilter()
        let stub = MacBrowseTestStubSession { request in
            log.append(request)
            switch counter.next() {
            case 0:
                return .init(json: macBrowseFavoritePageJSON(ids: ["f3", "f1"], total: 3))
            case 1:
                return .init(json: macBrowseFavoritePageJSON(ids: ["f2", "f1"], total: 3))
            case 2:
                return .init(json: macBrowseFavoritePageJSON(ids: ["f1", "f2"], total: 3))
            default:
                return .init(json: macBrowseFavoritePageJSON(
                    ids: ["f3", "f1"],
                    total: 3,
                    offset: 2
                ))
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try macBrowseBaseURL(), token: "token", session: stub.session)
        let store = MacBrowseFavoritesStore()

        await store.load(client: client)
        #expect(store.items.map(\.id) == ["f3", "f1"])
        #expect(store.total == 3)
        #expect(store.hasMore)
        #expect(store.sorts == [.addedDesc])

        await store.setFilterNode(userFilter, client: client)
        #expect(store.items.map(\.id) == ["f2", "f1"])
        #expect(store.total == 3)
        #expect(store.hasMore)

        await store.setSorts([.titleAsc, .yearDesc], client: client)
        #expect(store.sorts == [.titleAsc, .yearDesc])
        #expect(store.items.map(\.id) == ["f1", "f2"])
        #expect(store.hasMore)

        await store.loadMore(client: client)
        #expect(store.items.map(\.id) == ["f1", "f2", "f3"])
        #expect(store.total == 3)
        #expect(!store.hasMore)

        let requests = log.requests
        #expect(requests.count == 4)
        for request in requests {
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/v1/browse/favorites")
        }
        let firstBody = try macBrowseTestBodyObject(requests[0])
        let firstScope = try #require(firstBody["scope"] as? [String: Any])
        #expect(firstScope["kind"] as? String == "favorites")
        #expect(firstScope["id"] == nil)
        #expect(firstBody["sorts"] as? [String] == ["added_desc"])
        #expect(firstBody["filter"] == nil)
        #expect(firstBody["offset"] == nil)

        let filterBody = try macBrowseTestBodyObject(requests[1])
        let filter = try #require(filterBody["filter"] as? [String: Any])
        #expect(filter["kind"] as? String == "group")
        #expect(filter["conjunction"] as? String == "or")
        #expect((filter["children"] as? [[String: Any]])?.count == 2)
        #expect(filterBody["sorts"] as? [String] == ["added_desc"])

        let sortBody = try macBrowseTestBodyObject(requests[2])
        #expect(sortBody["sorts"] as? [String] == ["title_asc", "year_desc"])
        #expect((sortBody["filter"] as? [String: Any])?["conjunction"] as? String == "or")

        let moreBody = try macBrowseTestBodyObject(requests[3])
        #expect(moreBody["offset"] as? Int == 2)
        #expect(moreBody["sorts"] as? [String] == ["title_asc", "year_desc"])
        #expect((moreBody["filter"] as? [String: Any])?["conjunction"] as? String == "or")
    }

    @Test("favorites keeps rows across refresh and load-more errors and retries")
    func favoritesErrorPreservation() async throws {
        let counter = MacBrowseTestCounter()
        let log = MacBrowseTestLog()
        let stub = MacBrowseTestStubSession { request in
            log.append(request)
            switch counter.next() {
            case 0:
                return .init(json: macBrowseFavoritePageJSON(ids: ["a", "b"], total: 3))
            case 1:
                return .init(
                    status: 422,
                    json: #"{"code":"validation_error","message":"Bad page"}"#
                )
            case 2:
                return .init(json: macBrowseFavoritePageJSON(ids: ["c"], total: 3, offset: 2))
            default:
                return .init(
                    status: 500,
                    json: #"{"code":"server_error","message":"Server busy"}"#
                )
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try macBrowseBaseURL(), token: "token", session: stub.session)
        let store = MacBrowseFavoritesStore()

        await store.load(client: client)
        #expect(store.items.map(\.id) == ["a", "b"])
        #expect(store.hasMore)

        await store.loadMore(client: client)
        #expect(store.items.map(\.id) == ["a", "b"])
        #expect(store.loadMoreError != nil)
        #expect(store.hasMore)

        await store.loadMore(client: client)
        #expect(store.items.map(\.id) == ["a", "b", "c"])
        #expect(store.loadMoreError == nil)
        #expect(!store.hasMore)
        let retryBody = try macBrowseTestBodyObject(log.requests[2])
        #expect(retryBody["offset"] as? Int == 2)

        await store.load(client: client)
        #expect(store.items.map(\.id) == ["a", "b", "c"])
        #expect(store.hasLoaded)
        #expect(store.errorMessage != nil)
    }

    @Test("favorites unauthorized flags expiry, retries clear it and null filter clears the tree")
    func favoritesExpiryAndFilterClear() async throws {
        let counter = MacBrowseTestCounter()
        let log = MacBrowseTestLog()
        let stub = MacBrowseTestStubSession { request in
            log.append(request)
            switch counter.next() {
            case 0:
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            case 1:
                return .init(json: macBrowseFavoritePageJSON(ids: ["a"], total: 1))
            default:
                return .init(json: macBrowseFavoritePageJSON(ids: ["b"], total: 1))
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try macBrowseBaseURL(), token: "token", session: stub.session)
        let store = MacBrowseFavoritesStore()

        await store.load(client: client)
        #expect(store.authExpired)
        #expect(store.errorMessage == MarinerError.unauthorized.localizedDescription)
        #expect(store.items.isEmpty)

        await store.load(client: client)
        #expect(!store.authExpired)
        #expect(store.errorMessage == nil)
        #expect(store.items.map(\.id) == ["a"])

        let userFilter = try macBrowseUserFilter()
        await store.setFilterNode(userFilter, client: client)
        #expect(store.filterNode == userFilter)
        #expect(store.items.map(\.id) == ["b"])
        #expect(log.requests.count == 3)
        let filteredBody = try macBrowseTestBodyObject(log.requests[2])
        #expect(filteredBody["filter"] != nil)

        await store.setFilterNode(nil, client: client)
        #expect(store.filterNode == nil)
        #expect(store.items.map(\.id) == ["b"])
        #expect(log.requests.count == 4)
        let clearedBody = try macBrowseTestBodyObject(log.requests[3])
        #expect(clearedBody["filter"] == nil)
    }
}
