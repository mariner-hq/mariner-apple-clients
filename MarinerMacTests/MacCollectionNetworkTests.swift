import Foundation
import MarinerKit
import Testing
@testable import MarinerMac

// MARK: - Isolated URLProtocol transport

private final class MacCollectionTestURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        init(status: Int = 200, json: String = "{}") {
            self.status = status
            headers = ["Content-Type": "application/json"]
            body = Data(json.utf8)
        }

        init(emptyStatus: Int) {
            self.status = emptyStatus
            headers = [:]
            body = Data()
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub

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
    private static let header = "X-Mariner-Mac-Collection-Test"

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

private final class MacCollectionTestStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping MacCollectionTestURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacCollectionTestURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [
            "X-Mariner-Mac-Collection-Test": token,
        ]
        session = URLSession(configuration: configuration)
        MacCollectionTestURLProtocol.register(handler, for: token)
    }

    func invalidate() async {
        MacCollectionTestURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacCollectionTestURLProtocol.unregister(token)
    }
}

private final class MacCollectionTestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        lock.withLock { storage.append(request) }
    }

    func requests(path: String, method: String? = nil) -> [URLRequest] {
        lock.withLock {
            storage.filter { request in
                guard request.url?.path == path else { return false }
                if let method, request.httpMethod != method { return false }
                return true
            }
        }
    }
}

private final class MacCollectionTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ value: Bool = false) {
        self.value = value
    }

    var current: Bool {
        lock.withLock { value }
    }

    func set(_ newValue: Bool) {
        lock.withLock { value = newValue }
    }
}

private func macCollectionTestUser() -> User {
    User(
        id: "u1",
        username: "ada",
        displayName: "Ada",
        isAdmin: false,
        profile: UserProfile(id: "p1", displayName: "Ada", kind: "standard")
    )
}

@MainActor
private func macCollectionTestSession(
    stub: MacCollectionTestStubSession
) throws -> (SessionStore, SessionStore.Session) {
    let baseURL = try #require(URL(string: "http://mariner.collection.test:7797"))
    let persistence = InMemorySessionPersistence(initial: PersistedSession(
        serverURL: baseURL,
        token: "token-1",
        deviceToken: "device-1",
        user: macCollectionTestUser()
    ))
    let store = MacSyntheticSessionFactory.makeStore(
        persistence: persistence,
        session: stub.session
    )
    let session = try #require(store.currentSession)
    return (store, session)
}

private func macCollectionRequestBody(_ request: URLRequest) -> Data {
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

private func macCollectionJSON(_ request: URLRequest) throws -> [String: Any] {
    let data = macCollectionRequestBody(request)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return [:]
    }
    return object
}

private func macCollectionPlaylistFixture(
    id: String = "sp1",
    name: String = "Recent",
    rules: String,
    sorts: String = #"["added_desc","custom_sort"]"#
) throws -> SmartPlaylist {
    let json = """
    {"id":"\(id)","name":"\(name)","rules":\(rules),"sorts":\(sorts)}
    """
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(SmartPlaylist.self, from: Data(json.utf8))
}

private let macCollectionOpaqueRulesJSON = """
{
  "kind": "group",
  "conjunction": "and",
  "children": [
    {
      "kind": "clause",
      "field": "title",
      "operator": "contains",
      "value": {"type": "text", "value": "Harbor"}
    },
    {
      "kind": "future_rule",
      "payload": {"x": 1, "nested": ["keep", "verbatim"]}
    }
  ]
}
"""

private func macCollectionJSONContains(_ value: JSONValue, kind: String) -> Bool {
    switch value {
    case let .object(object):
        if object["kind"]?.stringValue == kind { return true }
        return object.values.contains { macCollectionJSONContains($0, kind: kind) }
    case let .array(values):
        return values.contains { macCollectionJSONContains($0, kind: kind) }
    default:
        return false
    }
}

// MARK: - Combined overview requests

@Suite("Mac collections overview requests", .timeLimit(.minutes(1)))
@MainActor
struct MacCollectionsOverviewNetworkTests {
    @Test("Collections and smart playlists load with bearer auth and compose one overview")
    func combinedLoad() async throws {
        let log = MacCollectionTestLog()
        let stub = MacCollectionTestStubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/collections":
                return .init(json: #"[{"id":"c1","name":"Noir","item_count":2}]"#)
            case "/api/v1/smart-playlists":
                return .init(json: """
                [{"id":"sp1","name":"Recent","rules":{"kind":"group","conjunction":"and","children":[]},"sorts":"added_desc"}]
                """)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"No route"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macCollectionTestSession(stub: stub)
        #expect(sessionStore.isCurrent(session.client))

        let collectionsStore = CollectionsStore()
        let playlistsStore = SmartPlaylistsStore()
        await collectionsStore.load(client: session.client)
        await playlistsStore.load(client: session.client)

        #expect(log.requests.count == 2)
        let collectionRequest = try #require(log.requests(path: "/api/v1/collections").first)
        #expect(collectionRequest.httpMethod == "GET")
        #expect(collectionRequest.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
        #expect(collectionRequest.value(forHTTPHeaderField: "X-Mariner-Device") == "device-1")
        let playlistRequest = try #require(log.requests(path: "/api/v1/smart-playlists").first)
        #expect(playlistRequest.httpMethod == "GET")
        #expect(playlistRequest.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")

        let model = MacCollectionsOverviewModel(
            collections: collectionsStore.collections,
            playlists: playlistsStore.playlists,
            collectionsLoaded: collectionsStore.hasLoaded,
            playlistsLoaded: playlistsStore.hasLoaded,
            collectionsLoading: collectionsStore.isLoading,
            playlistsLoading: playlistsStore.isLoading,
            collectionsError: collectionsStore.errorMessage,
            playlistsError: playlistsStore.errorMessage,
            collectionsMutationError: collectionsStore.mutationError,
            playlistsMutationError: playlistsStore.mutationError,
            sort: .defaultSort
        )
        #expect(model.presentation == .populated)
        #expect(model.orderedCards.map(\.kind) == [.collection, .smartPlaylist])
        #expect(model.orderedCards.map(\.name) == ["Noir", "Recent"])
        #expect(model.orderedCards.first?.itemCount == 2)
        #expect(model.orderedCards.last?.itemCount == nil)
        #expect(playlistsStore.playlists.first?.sorts == ["added_desc"])
    }
}

// MARK: - Manual collection flows

@Suite("Mac collection CRUD and membership requests", .timeLimit(.minutes(1)))
@MainActor
struct MacCollectionCRUDNetworkTests {
    @Test("create, rename, toggle membership, create-and-add and delete stay in sync")
    func manualCollectionFlow() async throws {
        let log = MacCollectionTestLog()
        let stub = MacCollectionTestStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            switch (method, path) {
            case ("GET", "/api/v1/collections"):
                let query = request.url?.query ?? ""
                let contains = query.contains("contains_item_id=m1")
                return .init(json: """
                [{"id":"c1","name":"Noir","item_count":2,"contains_target":\(contains)}]
                """)
            case ("POST", "/api/v1/collections"):
                let body = try macCollectionJSON(request)
                let name = body["name"] as? String ?? ""
                if name == "Trip" {
                    return .init(json: #"{"id":"c2","name":"Trip","item_count":0}"#)
                }
                return .init(json: #"{"id":"c3","name":"Watch","item_count":0}"#)
            case ("PUT", "/api/v1/collections/c2"):
                let body = try macCollectionJSON(request)
                if body["name"] as? String == "Bad" {
                    return .init(
                        status: 422,
                        json: #"{"code":"validation_error","message":"Name is invalid"}"#
                    )
                }
                return .init(json: #"{"id":"c2","name":"Journey","item_count":0}"#)
            case ("DELETE", "/api/v1/collections/c2"):
                return .init(emptyStatus: 204)
            case ("POST", "/api/v1/collections/c1/items"),
                 ("POST", "/api/v1/collections/c3/items"):
                return .init(emptyStatus: 204)
            case ("DELETE", "/api/v1/collections/c1/items/m1"):
                return .init(emptyStatus: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"No route"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (_, session) = try macCollectionTestSession(stub: stub)
        let store = CollectionsStore()

        await store.load(client: session.client, containsItemId: "m1")
        #expect(store.collections.map(\.id) == ["c1"])
        #expect(store.collections.first?.containsTarget == true)
        let loadRequest = try #require(log.requests(path: "/api/v1/collections").first)
        #expect(loadRequest.url?.query == "contains_item_id=m1")

        let created = try #require(await store.create(name: "  Trip  ", client: session.client))
        #expect(created.id == "c2")
        #expect(store.collections.map(\.id) == ["c1", "c2"])
        let createRequest = try #require(
            log.requests(path: "/api/v1/collections", method: "POST").first
        )
        let createBody = try macCollectionJSON(createRequest)
        #expect(createBody["name"] as? String == "Trip")

        await store.rename(created, name: "Journey", client: session.client)
        #expect(store.collections.first { $0.id == "c2" }?.name == "Journey")
        let renameRequest = try #require(
            log.requests(path: "/api/v1/collections/c2", method: "PUT").first
        )
        let renameBody = try macCollectionJSON(renameRequest)
        #expect(renameBody["name"] as? String == "Journey")

        await store.rename(created, name: "Bad", client: session.client)
        #expect(store.mutationError == AppStrings.english.errors.requestRejected)
        #expect(store.collections.first { $0.id == "c2" }?.name == "Journey")

        let notContained = CollectionSummary(
            id: "c1",
            name: "Noir",
            itemCount: 2,
            containsTarget: false
        )
        let added = await store.toggle(
            target: .item("m1"),
            collection: notContained,
            client: session.client
        )
        #expect(added)
        let addRequest = try #require(
            log.requests(path: "/api/v1/collections/c1/items", method: "POST").first
        )
        let addBody = try macCollectionJSON(addRequest)
        #expect(addBody["media_item_id"] as? String == "m1")

        let contained = CollectionSummary(
            id: "c1",
            name: "Noir",
            itemCount: 3,
            containsTarget: true
        )
        let removed = await store.toggle(
            target: .item("m1"),
            collection: contained,
            client: session.client
        )
        #expect(removed)
        #expect(log.requests(path: "/api/v1/collections/c1/items/m1", method: "DELETE").count == 1)

        let createdAndAdded = await store.createAndAdd(
            name: "  Watch  ",
            target: .item("m9"),
            client: session.client
        )
        #expect(createdAndAdded?.id == "c3")
        #expect(store.collections.map(\.id) == ["c1", "c2", "c3"])
        let addToNew = try #require(
            log.requests(path: "/api/v1/collections/c3/items", method: "POST").first
        )
        let addToNewBody = try macCollectionJSON(addToNew)
        #expect(addToNewBody["media_item_id"] as? String == "m9")

        let deleted = await store.delete(id: "c2", client: session.client)
        #expect(deleted)
        #expect(store.collections.map(\.id) == ["c1", "c3"])
        #expect(log.requests(path: "/api/v1/collections/c2", method: "DELETE").count == 1)
    }

    @Test("collection detail browse sends collection scope, sorts and offset pages")
    func collectionDetailBrowse() async throws {
        let log = MacCollectionTestLog()
        let failRefresh = MacCollectionTestFlag()
        let stub = MacCollectionTestStubSession { request in
            log.append(request)
            if request.httpMethod == "POST", request.url?.path == "/api/v1/browse" {
                if failRefresh.current {
                    return .init(status: 503, json: #"{"code":"unavailable","message":"Try later"}"#)
                }
                let body = try macCollectionJSON(request)
                let offset = body["offset"] as? Int ?? 0
                if offset > 0 {
                    return .init(json: """
                    {"items":[{"kind":"movie","item":{"id":"m3","library_id":"films","title":"Third","favorited":false}}],"total":3,"offset":2,"limit":40,"next_cursor":null}
                    """)
                }
                return .init(json: """
                {"items":[{"kind":"movie","item":{"id":"m1","library_id":"films","title":"First","favorited":false}},{"kind":"movie","item":{"id":"m2","library_id":"films","title":"Second","favorited":false}}],"total":3,"offset":0,"limit":40,"next_cursor":null}
                """)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"No route"}"#)
        }
        defer { await stub.invalidate() }
        let (_, session) = try macCollectionTestSession(stub: stub)
        let browse = BrowseStore(scope: .collection(id: "c1"), sort: .titleAsc)

        await browse.load(client: session.client)
        #expect(browse.items.map(\.id) == ["m1", "m2"])
        #expect(browse.total == 3)
        #expect(browse.hasMore)
        let first = try #require(log.requests(path: "/api/v1/browse").first)
        let firstBody = try macCollectionJSON(first)
        let scope = try #require(firstBody["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "collection")
        #expect(scope["id"] as? String == "c1")
        #expect(firstBody["sorts"] as? [String] == ["title_asc"])
        #expect(firstBody["limit"] as? Int == 40)

        await browse.loadMore(client: session.client)
        #expect(browse.items.map(\.id) == ["m1", "m2", "m3"])
        #expect(!browse.hasMore)
        let second = try #require(log.requests(path: "/api/v1/browse").last)
        let secondBody = try macCollectionJSON(second)
        #expect(secondBody["offset"] as? Int == 2)

        await browse.setSort(.addedDesc, client: session.client)
        #expect(browse.items.count == 2)
        let sortRequest = try #require(log.requests(path: "/api/v1/browse").last)
        let sortBody = try macCollectionJSON(sortRequest)
        #expect(sortBody["sorts"] as? [String] == ["added_desc"])

        failRefresh.set(true)
        await browse.load(client: session.client)
        #expect(browse.items.map(\.id) == ["m1", "m2"])
        #expect(browse.errorMessage != nil)
        #expect(browse.hasLoaded)
    }

    @Test("collection detail keeps collection scope across filters, compound sorts and pages")
    func collectionDetailFilterSortPageScope() async throws {
        let log = MacCollectionTestLog()
        let stub = MacCollectionTestStubSession { request in
            log.append(request)
            guard request.httpMethod == "POST", request.url?.path == "/api/v1/browse" else {
                return .init(status: 404, json: #"{"code":"not_found","message":"No route"}"#)
            }
            let body = try macCollectionJSON(request)
            let sorts = body["sorts"] as? [String] ?? []
            let cursor = body["cursor"] as? String
            if cursor == "cursor-s1" {
                return .init(json: """
                {"items":[{"kind":"movie","item":{"id":"m3","library_id":"films","title":"Harbor Three","favorited":false}}],"total":2,"offset":2,"limit":40,"next_cursor":null}
                """)
            }
            if body["filter"] != nil {
                if sorts == ["added_desc", "year_asc"] {
                    return .init(json: """
                    {"items":[{"kind":"movie","item":{"id":"m2","library_id":"films","title":"Harbor Two","favorited":false}}],"total":2,"offset":0,"limit":40,"next_cursor":"cursor-s1"}
                    """)
                }
                return .init(json: """
                {"items":[{"kind":"movie","item":{"id":"m1","library_id":"films","title":"Harbor One","favorited":false}}],"total":2,"offset":0,"limit":40,"next_cursor":"cursor-f1"}
                """)
            }
            return .init(json: """
            {"items":[{"kind":"movie","item":{"id":"m1","library_id":"films","title":"Harbor One","favorited":false}},{"kind":"movie","item":{"id":"m2","library_id":"films","title":"Harbor Two","favorited":false}}],"total":3,"offset":0,"limit":40,"next_cursor":"cursor-i1"}
            """)
        }
        defer { await stub.invalidate() }
        let (_, session) = try macCollectionTestSession(stub: stub)
        let browse = BrowseStore(scope: .collection(id: "c1"), sort: .titleAsc)
        let filter = BrowseFilterNode.clause(
            field: .title,
            op: .contains,
            value: .text("Harbor")
        )

        await browse.load(client: session.client)
        #expect(browse.items.map(\.id) == ["m1", "m2"])
        #expect(browse.hasMore)

        await browse.setFilterNode(filter, client: session.client)
        #expect(browse.filterNode == filter)
        #expect(browse.items.map(\.id) == ["m1"])
        #expect(browse.hasMore)

        await browse.setSorts([.addedDesc, .yearAsc], client: session.client)
        #expect(browse.sorts == [.addedDesc, .yearAsc])
        #expect(browse.filterNode == filter)
        #expect(browse.items.map(\.id) == ["m2"])
        #expect(browse.hasMore)

        await browse.loadMore(client: session.client)
        #expect(browse.items.map(\.id) == ["m2", "m3"])
        #expect(!browse.hasMore)

        let invalid = BrowseFilterNode.group(conjunction: "or", children: [])
        let requestsBeforeInvalid = log.requests.count
        await browse.setFilterNode(invalid, client: session.client)
        #expect(log.requests.count == requestsBeforeInvalid)
        #expect(browse.filterNode == filter)
        #expect(browse.items.map(\.id) == ["m2", "m3"])

        let requests = log.requests
        #expect(requests.count == 4)
        for request in requests {
            #expect(request.url?.path == "/api/v1/browse")
            let body = try macCollectionJSON(request)
            let scope = try #require(body["scope"] as? [String: Any])
            #expect(scope["kind"] as? String == "collection")
            #expect(scope["id"] as? String == "c1")
            #expect(body["limit"] as? Int == 40)
            #expect(browse.scope == .collection(id: "c1"))
        }

        let initial = try macCollectionJSON(requests[0])
        #expect(initial["sorts"] as? [String] == ["title_asc"])
        #expect(initial["filter"] == nil)

        let filtered = try macCollectionJSON(requests[1])
        #expect(filtered["sorts"] as? [String] == ["title_asc"])
        let filteredNode = try #require(filtered["filter"] as? [String: Any])
        #expect(filteredNode["field"] as? String == "title")
        #expect(filteredNode["operator"] as? String == "contains")
        let filteredValue = try #require(filteredNode["value"] as? [String: Any])
        #expect(filteredValue["type"] as? String == "text")
        #expect(filteredValue["value"] as? String == "Harbor")

        let sorted = try macCollectionJSON(requests[2])
        #expect(sorted["sorts"] as? [String] == ["added_desc", "year_asc"])
        #expect(sorted["filter"] != nil)

        let paged = try macCollectionJSON(requests[3])
        #expect(paged["sort"] == nil)
        #expect(paged["sorts"] as? [String] == ["added_desc", "year_asc"])
        #expect(paged["cursor"] as? String == "cursor-s1")
        #expect(paged["filter"] != nil)
    }
}

// MARK: - Smart playlist flows

@Suite("Mac smart playlist draft, preview and detail flows", .timeLimit(.minutes(1)))
@MainActor
struct MacSmartPlaylistNetworkTests {
    @Test("draft editing preserves opaque rule nodes and unfamiliar sort tokens")
    func draftPreservesUnknowns() throws {
        let playlist = try macCollectionPlaylistFixture(rules: macCollectionOpaqueRulesJSON)
        var draft = SmartPlaylistDraft(playlist)
        #expect(draft.rules == playlist.rules)
        #expect(draft.sorts == ["added_desc", "custom_sort"])

        guard case let .group(root) = draft.root.kind,
              let firstNode = root.children.first,
              case .clause = firstNode.kind
        else {
            Issue.record("Expected a root group with a leading clause")
            return
        }
        draft.updateClause(
            id: firstNode.id,
            clause: SmartPlaylistRuleClause(
                field: .title,
                filterOperator: .contains,
                value: .text("Nope")
            )
        )
        draft.addSort(field: .year, direction: .desc)

        #expect(draft.sorts == ["added_desc", "custom_sort", "year_desc"])
        if case let .object(rootObject) = draft.rules,
           case let .array(children)? = rootObject["children"] {
            #expect(children.count == 2)
            #expect(children.contains { macCollectionJSONContains($0, kind: "future_rule") })
        } else {
            Issue.record("Expected compiled root group")
        }

        let unfamiliar = try #require(draft.sortRows.first { $0.isUnfamiliar })
        #expect(unfamiliar.token == "custom_sort")
        draft.updateSortField(id: unfamiliar.id, field: .title)
        draft.toggleSortDirection(id: unfamiliar.id)
        #expect(draft.sortRows.first { $0.id == unfamiliar.id }?.token == "custom_sort")
        draft.removeSort(id: unfamiliar.id)
        #expect(draft.sorts == ["added_desc", "year_desc"])
    }

    @Test("invalid numeric rules stay out of preview filters until valid")
    func previewExcludesInvalidValues() throws {
        var draft = SmartPlaylistDraft(nil)
        guard case let .group(initialRoot) = draft.root.kind else {
            Issue.record("Expected a root group")
            return
        }
        draft.addClause(toGroup: initialRoot.id, field: .marinerScore)
        guard case let .group(root) = draft.root.kind,
              let scoreNode = root.children.last,
              case .clause = scoreNode.kind
        else {
            Issue.record("Expected an added Mariner score clause")
            return
        }
        draft.updateClause(
            id: scoreNode.id,
            clause: SmartPlaylistRuleClause(
                field: .marinerScore,
                filterOperator: .gte,
                value: .float(150)
            )
        )
        #expect(draft.previewRules == nil)
        #expect(draft.rules == .null)

        draft.updateClause(
            id: scoreNode.id,
            clause: SmartPlaylistRuleClause(
                field: .marinerScore,
                filterOperator: .gte,
                value: .float(90)
            )
        )
        let compiled = try #require(draft.previewRules)
        if case let .object(object) = compiled {
            let json = String(describing: object)
            #expect(json.contains("mariner_score"))
            #expect(json.contains("90"))
            #expect(!json.contains("150"))
        } else {
            Issue.record("Expected compiled filter group")
        }
    }

    @Test("playlist save and delete encode the preserved draft and preview reads total")
    func playlistStoreAndPreviewRequests() async throws {
        let log = MacCollectionTestLog()
        let previewRequestSeen = MacCollectionTestFlag()
        let stub = MacCollectionTestStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            switch (method, path) {
            case ("GET", "/api/v1/smart-playlists"):
                return .init(json: """
                [{"id":"sp1","name":"Recent","rules":\(macCollectionOpaqueRulesJSON),"sorts":"added_desc,custom_sort"}]
                """)
            case ("POST", "/api/v1/smart-playlists"):
                let body = try macCollectionJSON(request)
                let name = body["name"] as? String ?? ""
                return .init(json: """
                {"id":"sp2","name":"\(name)","rules":\(macCollectionOpaqueRulesJSON),"sorts":["title_asc"]}
                """)
            case ("PUT", "/api/v1/smart-playlists/sp1"):
                let body = try macCollectionJSON(request)
                let name = body["name"] as? String ?? ""
                return .init(json: """
                {"id":"sp1","name":"\(name)","rules":\(macCollectionOpaqueRulesJSON),"sorts":["added_desc","custom_sort","year_desc"]}
                """)
            case ("DELETE", "/api/v1/smart-playlists/sp1"):
                return .init(emptyStatus: 204)
            case ("POST", "/api/v1/browse"):
                previewRequestSeen.set(true)
                return .init(json: """
                {"items":[],"total":7,"offset":0,"limit":1,"next_cursor":null}
                """)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"No route"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (_, session) = try macCollectionTestSession(stub: stub)
        let store = SmartPlaylistsStore()

        await store.load(client: session.client)
        #expect(store.playlists.map(\.id) == ["sp1"])
        let playlist = try #require(store.playlists.first)
        #expect(playlist.sorts == ["added_desc", "custom_sort"])

        let created = await store.save(
            editing: nil,
            name: "  Fresh  ",
            rules: .object([
                "kind": .string("group"),
                "conjunction": .string("and"),
                "children": .array([]),
            ]),
            sorts: ["title_asc"],
            client: session.client
        )
        #expect(created?.id == "sp2")
        #expect(store.playlists.map(\.id) == ["sp1", "sp2"])
        let createRequest = try #require(
            log.requests(path: "/api/v1/smart-playlists", method: "POST").first
        )
        let createBody = try macCollectionJSON(createRequest)
        #expect(createBody["name"] as? String == "Fresh")
        #expect(createBody["sorts"] as? [String] == ["title_asc"])

        var draft = SmartPlaylistDraft(playlist)
        guard case let .group(root) = draft.root.kind,
              let firstNode = root.children.first,
              case .clause = firstNode.kind
        else {
            Issue.record("Expected a root group with a leading clause")
            return
        }
        draft.updateClause(
            id: firstNode.id,
            clause: SmartPlaylistRuleClause(
                field: .title,
                filterOperator: .contains,
                value: .text("Harbor Lights")
            )
        )
        draft.addSort(field: .year, direction: .desc)
        let saved = await store.save(
            editing: playlist,
            name: "Recent",
            rules: draft.rules,
            sorts: draft.sorts,
            client: session.client
        )
        #expect(saved?.id == "sp1")
        let updateRequest = try #require(
            log.requests(path: "/api/v1/smart-playlists/sp1", method: "PUT").first
        )
        let updateBody = try macCollectionJSON(updateRequest)
        #expect(updateBody["sorts"] as? [String] == ["added_desc", "custom_sort", "year_desc"])
        let updateRulesObject = try #require(updateBody["rules"])
        let updateRulesData = try JSONSerialization.data(withJSONObject: updateRulesObject)
        let updateRules = try JSONDecoder().decode(JSONValue.self, from: updateRulesData)
        #expect(macCollectionJSONContains(updateRules, kind: "future_rule"))
        let updateRulesText = String(decoding: updateRulesData, as: UTF8.self)
        #expect(updateRulesText.contains("Harbor Lights"))

        let preview = SmartPlaylistPreviewStore()
        await preview.load(
            rules: draft.previewRules,
            sorts: draft.sorts,
            client: session.client
        )
        #expect(previewRequestSeen.current)
        #expect(preview.total == 7)
        let previewRequest = try #require(log.requests(path: "/api/v1/browse").first)
        let previewBody = try macCollectionJSON(previewRequest)
        let previewScope = try #require(previewBody["scope"] as? [String: Any])
        #expect(previewScope["kind"] as? String == "all")
        #expect(previewBody["limit"] as? Int == 1)
        #expect(previewBody["offset"] as? Int == 0)
        #expect(previewBody["sorts"] as? [String] == ["added_desc", "custom_sort", "year_desc"])
        let previewFilterObject = try #require(previewBody["filter"])
        let previewFilterData = try JSONSerialization.data(withJSONObject: previewFilterObject)
        let previewFilter = try JSONDecoder().decode(JSONValue.self, from: previewFilterData)
        #expect(macCollectionJSONContains(previewFilter, kind: "future_rule"))
        let previewFilterText = String(decoding: previewFilterData, as: UTF8.self)
        #expect(previewFilterText.contains("Harbor Lights"))

        let deleted = await store.delete(playlist, client: session.client)
        #expect(deleted)
        #expect(store.playlists.map(\.id) == ["sp2"])
        #expect(log.requests(path: "/api/v1/smart-playlists/sp1", method: "DELETE").count == 1)
    }

    @Test("smart playlist detail paginates and preserves rows and metadata on refresh errors")
    func smartPlaylistDetailFlow() async throws {
        let log = MacCollectionTestLog()
        let failRefresh = MacCollectionTestFlag()
        let stub = MacCollectionTestStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let query = request.url?.query ?? ""
            switch path {
            case "/api/v1/smart-playlists":
                return .init(json: """
                [{"id":"sp1","name":"Recent","rules":\(macCollectionOpaqueRulesJSON),"sorts":"added_desc,custom_sort"}]
                """)
            case "/api/v1/smart-playlists/sp1/items":
                if failRefresh.current {
                    return .init(
                        status: 503,
                        json: #"{"code":"unavailable","message":"Try later"}"#
                    )
                }
                if query.contains("offset=2") {
                    return .init(json: """
                    {"items":[{"kind":"movie","item":{"id":"m3","library_id":"films","title":"Third","favorited":false}}],"total":3,"offset":2,"limit":40,"next_cursor":null}
                    """)
                }
                return .init(json: """
                {"items":[{"kind":"movie","item":{"id":"m1","library_id":"films","title":"First","favorited":false}},{"kind":"movie","item":{"id":"m2","library_id":"films","title":"Second","favorited":false}}],"total":3,"offset":0,"limit":40,"next_cursor":null}
                """)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"No route"}"#)
            }
        }
        defer { await stub.invalidate() }
        let (_, session) = try macCollectionTestSession(stub: stub)
        let store = SmartPlaylistDetailStore(playlistId: "sp1")

        await store.load(client: session.client)
        #expect(store.playlist?.id == "sp1")
        #expect(store.playlist?.sorts == ["added_desc", "custom_sort"])
        #expect(store.items.map(\.id) == ["m1", "m2"])
        #expect(store.total == 3)
        #expect(store.hasMore)
        let first = try #require(log.requests(path: "/api/v1/smart-playlists/sp1/items").first)
        #expect(first.url?.query?.contains("offset=0") == true)
        #expect(first.url?.query?.contains("limit=40") == true)

        await store.loadMore(client: session.client)
        #expect(store.items.map(\.id) == ["m1", "m2", "m3"])
        #expect(store.total == 3)
        #expect(!store.hasMore)
        let second = try #require(log.requests(path: "/api/v1/smart-playlists/sp1/items").last)
        #expect(second.url?.query?.contains("offset=2") == true)

        failRefresh.set(true)
        await store.load(client: session.client)
        #expect(store.playlist?.id == "sp1")
        #expect(store.playlist?.sorts == ["added_desc", "custom_sort"])
        #expect(store.items.map(\.id) == ["m1", "m2", "m3"])
        #expect(store.total == 3)
        #expect(store.hasLoaded)
        #expect(store.loadError != nil)
        #expect(store.errorMessage != nil)
    }
}

// MARK: - Session fencing

@Suite("Mac collections session fencing", .timeLimit(.minutes(1)))
@MainActor
struct MacCollectionSessionGateTests {
    @Test("live sessions run fenced work and expire through the gate")
    func liveSession() async throws {
        let log = MacCollectionTestLog()
        let stub = MacCollectionTestStubSession { request in
            log.append(request)
            return .init(json: "[]")
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macCollectionTestSession(stub: stub)
        #expect(MacCollectionSessionGate.isCurrent(session, in: sessionStore))

        let store = CollectionsStore()
        await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
            await store.load(client: session.client)
        }
        #expect(store.hasLoaded)
        #expect(log.requests(path: "/api/v1/collections").count == 1)

        MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
        #expect(sessionStore.currentSession == nil)
        if case .signedOut = sessionStore.state {
            // Expected expiry.
        } else {
            Issue.record("Expected the live session to expire")
        }
    }

    @Test("retired sessions never run loads or expire a newer session")
    func retiredSession() async throws {
        let log = MacCollectionTestLog()
        let stub = MacCollectionTestStubSession { request in
            log.append(request)
            return .init(json: "[]")
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macCollectionTestSession(stub: stub)
        sessionStore.signOut()
        #expect(!MacCollectionSessionGate.isCurrent(session, in: sessionStore))
        #expect(sessionStore.notice == nil)

        let store = CollectionsStore()
        var ran = false
        await MacCollectionSessionGate.ifCurrent(session, in: sessionStore) {
            ran = true
            await store.load(client: session.client)
        }
        #expect(!ran)
        #expect(log.requests.isEmpty)
        #expect(!store.hasLoaded)

        MacCollectionSessionGate.handleExpiry(for: session, in: sessionStore)
        #expect(sessionStore.currentSession == nil)
        #expect(sessionStore.notice == nil)
    }
}
