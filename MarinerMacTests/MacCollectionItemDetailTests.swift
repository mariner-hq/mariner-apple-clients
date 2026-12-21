import AppKit
import ApplicationServices
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Isolated URLProtocol fixture transport

private final class MacCollectionItemURLProtocol: URLProtocol {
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
            status = emptyStatus
            headers = [:]
            body = Data()
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub
    private static let header = "X-Mariner-Mac-Collection-Item-Test"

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

private final class MacCollectionItemStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping MacCollectionItemURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacCollectionItemURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [
            "X-Mariner-Mac-Collection-Item-Test": token,
        ]
        session = URLSession(configuration: configuration)
        MacCollectionItemURLProtocol.register(handler, for: token)
    }

    func invalidate() async {
        MacCollectionItemURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacCollectionItemURLProtocol.unregister(token)
    }
}

private final class MacCollectionItemLog: @unchecked Sendable {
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

private final class MacCollectionItemBool: @unchecked Sendable {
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

private final class MacCollectionItemCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var current: Int {
        lock.withLock { value }
    }

    func increment() {
        lock.withLock { value += 1 }
    }
}

private func macCollectionItemBody(_ request: URLRequest) -> Data {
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

private func macCollectionItemJSON(_ request: URLRequest) throws -> [String: Any] {
    let data = macCollectionItemBody(request)
    return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

// MARK: - Synthetic fixtures

private let macCollectionItemStandardUser = User(
    id: "u1",
    username: "ada",
    displayName: "Ada",
    isAdmin: false,
    profile: UserProfile(id: "p1", displayName: "Ada", kind: "standard")
)

private let macCollectionItemKidUser = User(
    id: "u2",
    username: "kid",
    displayName: "Kid",
    isAdmin: false,
    profile: UserProfile(id: "p2", displayName: "Kid", kind: "kid")
)

private let macCollectionItemNotFoundJSON = #"{"code":"not_found","message":"missing"}"#
private let macCollectionItemTechnicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":3600,"created_at":1,"updated_at":2}}"#

private func macCollectionItemMovieJSON(id: String, title: String) -> String {
    """
    {"id":"\(id)","library_id":"movies","title":"\(title)","year":2021,"overview":"A seam test.","favorited":false}
    """
}

private func macCollectionItemEpisodeJSON(id: String, title: String) -> String {
    """
    {"id":"\(id)","library_id":"shows","title":"\(title)","episode_number":2,"season_number":1,"show_title":"Harbor Lights","season_id":"sea1","favorited":false}
    """
}

@MainActor
private func macCollectionItemSession(
    stub: MacCollectionItemStubSession,
    user: User
) throws -> (SessionStore, SessionStore.Session) {
    let baseURL = try #require(URL(string: "http://mariner.collection.item.test:7797"))
    let persistence = InMemorySessionPersistence(initial: PersistedSession(
        serverURL: baseURL,
        token: "token-1",
        deviceToken: "device-1",
        user: user
    ))
    let store = MacSyntheticSessionFactory.makeStore(
        persistence: persistence,
        session: stub.session
    )
    let session = try #require(store.currentSession)
    return (store, session)
}

// MARK: - Accessibility host

private struct MacCollectionItemAXSnapshot {
    let strings: [String]

    func contains(_ text: String) -> Bool {
        strings.contains { $0.contains(text) }
    }
}

private func macCollectionItemAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macCollectionItemCollectStrings(
    _ element: AXUIElement,
    depth: Int = 0,
    into strings: inout [String]
) {
    guard depth < 18 else { return }
    let attributes = [
        kAXIdentifierAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
        kAXHelpAttribute,
    ]
    for attribute in attributes {
        if let text = macCollectionItemAXAttribute(element, attribute) as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                strings.append(trimmed)
            }
        }
    }
    if let children = macCollectionItemAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macCollectionItemCollectStrings(child, depth: depth + 1, into: &strings)
        }
    }
}

private func macCollectionItemFind(
    _ element: AXUIElement,
    label: String,
    depth: Int = 0
) -> AXUIElement? {
    guard depth < 18 else { return nil }
    let attributes = [
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
    ]
    for attribute in attributes {
        if let text = macCollectionItemAXAttribute(element, attribute) as? String,
           text.trimmingCharacters(in: .whitespacesAndNewlines) == label {
            return element
        }
    }
    if let children = macCollectionItemAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macCollectionItemFind(child, label: label, depth: depth + 1) {
                return found
            }
        }
    }
    return nil
}

private enum MacCollectionItemWaitError: Error, CustomStringConvertible {
    case unmet(String)

    var description: String {
        switch self {
        case let .unmet(description): "Timed out waiting for \(description)"
        }
    }
}

@MainActor
private func macCollectionItemWait(
    _ description: String,
    timeout: Duration = .seconds(5),
    _ condition: @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    if condition() { return }
    throw MacCollectionItemWaitError.unmet(description)
}

@MainActor
private final class MacCollectionItemHost<Content: View> {
    private let window: NSWindow
    private let hosting: NSHostingView<Content>
    private let identifier: String

    init(root: Content, size: CGSize) {
        let identifier = "MarinerMacCollectionItem-\(UUID().uuidString)"
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = identifier
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.alphaValue = 0
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        self.hosting = hosting
        self.window = window
        self.identifier = identifier
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(120))
        hosting.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func applicationWindows() -> [AXUIElement] {
        let application = AXUIElementCreateApplication(getpid())
        return (macCollectionItemAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement])
            ?? []
    }

    func accessibilitySnapshot() -> MacCollectionItemAXSnapshot {
        var strings: [String] = []
        for window in applicationWindows() {
            macCollectionItemCollectStrings(window, into: &strings)
        }
        return MacCollectionItemAXSnapshot(strings: strings)
    }

    func press(label: String) -> Bool {
        for window in applicationWindows() {
            if let element = macCollectionItemFind(window, label: label) {
                return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            }
        }
        return false
    }

    func tearDown() {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

@MainActor
private func macCollectionItemRoot<Content: View>(
    _ content: Content,
    sessionStore: SessionStore,
    locale: AppLocale = .en
) -> some View {
    content
        .environment(sessionStore)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .marinerThemeContext(.marinerDark)
}

private struct MacCollectionItemNotificationProbe: View {
    let counter: MacCollectionItemCounter

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onReceive(NotificationCenter.default.publisher(for: .macCollectionsDidChange)) { _ in
                counter.increment()
            }
    }
}

// MARK: - Hosted seam tests

@Suite("Mac item detail add to collection seam", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacCollectionItemDetailTests {
    private let hostSize = CGSize(width: 1100, height: 960)

    @Test("eligible item detail opens the add-to-collection sheet and toggles membership")
    func itemDetailAddToCollectionSheet() async throws {
        let log = MacCollectionItemLog()
        let added = MacCollectionItemBool()
        let stub = MacCollectionItemStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            switch (method, path) {
            case ("GET", "/api/v1/items/m1"):
                return .init(json: macCollectionItemMovieJSON(
                    id: "m1",
                    title: "Collection Seam Film"
                ))
            case ("GET", "/api/v1/items/m1/technical-info"):
                return .init(json: macCollectionItemTechnicalJSON)
            case ("GET", "/api/v1/collections"):
                let isAdded = added.current
                return .init(json: """
                [{"id":"c1","name":"Seam Shelf","item_count":\(isAdded ? 1 : 0),"contains_target":\(isAdded)}]
                """)
            case ("POST", "/api/v1/collections/c1/items"):
                let body = try macCollectionItemJSON(request)
                guard body["media_item_id"] as? String == "m1" else {
                    return .init(status: 422, json: #"{"code":"invalid","message":"Wrong item"}"#)
                }
                added.set(true)
                return .init(emptyStatus: 204)
            case ("DELETE", "/api/v1/collections/c1/items/m1"):
                added.set(false)
                return .init(emptyStatus: 204)
            default:
                return .init(status: 404, json: macCollectionItemNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macCollectionItemSession(
            stub: stub,
            user: macCollectionItemStandardUser
        )
        let notifications = MacCollectionItemCounter()
        let host = MacCollectionItemHost(
            root: macCollectionItemRoot(
                ZStack {
                    MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0)
                    MacCollectionItemNotificationProbe(counter: notifications)
                },
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macCollectionItemWait("item detail loaded") {
            host.accessibilitySnapshot().contains("Collection Seam Film")
        }
        try await host.settle()
        let addAccessibility = strings.addToCollectionNamed("Collection Seam Film")
        #expect(host.accessibilitySnapshot().contains(addAccessibility))
        #expect(log.requests(path: "/api/v1/collections").isEmpty)

        #expect(host.press(label: addAccessibility))
        try await macCollectionItemWait("add-to-collection sheet loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.collections.addToCollection)
                && snapshot.contains("Seam Shelf")
        }
        let collectionAddLabel = strings.collections.addTo + " Seam Shelf"
        let collectionRemoveLabel = strings.removeItemLabel("Seam Shelf")
        #expect(host.accessibilitySnapshot().contains(collectionAddLabel))

        try await macCollectionItemWait("collection add row enabled") {
            host.press(label: collectionAddLabel)
        }
        try await macCollectionItemWait("membership added and reloaded") {
            host.accessibilitySnapshot().contains(collectionRemoveLabel)
        }
        let addRequest = try #require(
            log.requests(path: "/api/v1/collections/c1/items", method: "POST").first
        )
        let addBody = try macCollectionItemJSON(addRequest)
        #expect(addBody["media_item_id"] as? String == "m1")
        #expect(addRequest.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
        let collectionLoad = try #require(log.requests(path: "/api/v1/collections").first)
        #expect(collectionLoad.url?.query?.contains("contains_item_id=m1") == true)
        try await macCollectionItemWait("collection change announced") {
            notifications.current == 1
        }

        try await macCollectionItemWait("collection remove row enabled") {
            host.press(label: collectionRemoveLabel)
        }
        try await macCollectionItemWait("membership removed and reloaded") {
            host.accessibilitySnapshot().contains(collectionAddLabel)
        }
        #expect(
            log.requests(path: "/api/v1/collections/c1/items/m1", method: "DELETE").count == 1
        )
        try await macCollectionItemWait("removal announced") {
            notifications.current == 2
        }
    }

    @Test("item detail hides add to collection for kid navigation and episodes")
    func itemDetailHidesAddToCollection() async throws {
        let stub = MacCollectionItemStubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/kid-film" {
                return .init(json: macCollectionItemMovieJSON(
                    id: "kid-film",
                    title: "Kid Film"
                ))
            }
            if path == "/api/v1/items/kid-film/technical-info" {
                return .init(json: macCollectionItemTechnicalJSON)
            }
            if path == "/api/v1/items/episode-1" {
                return .init(json: macCollectionItemEpisodeJSON(
                    id: "episode-1",
                    title: "Episode Seam"
                ))
            }
            if path == "/api/v1/items/episode-1/technical-info" {
                return .init(json: macCollectionItemTechnicalJSON)
            }
            return .init(status: 404, json: macCollectionItemNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let strings = AppStrings.forLocale(.en)

        let (kidStore, kidSession) = try macCollectionItemSession(
            stub: stub,
            user: macCollectionItemKidUser
        )
        let kidHost = MacCollectionItemHost(
            root: macCollectionItemRoot(
                MacItemDetailView(itemId: "kid-film", session: kidSession, refreshRevision: 0),
                sessionStore: kidStore
            ),
            size: hostSize
        )
        defer { kidHost.tearDown() }
        try await macCollectionItemWait("kid item detail loaded") {
            kidHost.accessibilitySnapshot().contains("Kid Film")
        }
        try await kidHost.settle()
        #expect(
            kidHost.accessibilitySnapshot()
                .contains(strings.addToCollectionNamed("Kid Film")) == false
        )

        let (standardStore, standardSession) = try macCollectionItemSession(
            stub: stub,
            user: macCollectionItemStandardUser
        )
        let episodeHost = MacCollectionItemHost(
            root: macCollectionItemRoot(
                MacItemDetailView(
                    itemId: "episode-1",
                    session: standardSession,
                    refreshRevision: 0
                ),
                sessionStore: standardStore
            ),
            size: hostSize
        )
        defer { episodeHost.tearDown() }
        try await macCollectionItemWait("episode detail loaded") {
            episodeHost.accessibilitySnapshot().contains("Episode Seam")
        }
        try await episodeHost.settle()
        #expect(
            episodeHost.accessibilitySnapshot()
                .contains(strings.addToCollectionNamed("Episode Seam")) == false
        )
    }
}
