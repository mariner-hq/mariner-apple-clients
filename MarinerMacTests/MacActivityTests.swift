import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Local fixture transport

private final class MacActivityURLProtocol: URLProtocol {
    struct Response: Sendable {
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

    typealias Handler = @Sendable (URLRequest) throws -> Response
    fileprivate static let tokenHeader = "X-Mariner-Mac-Activity-Stub"

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var boxes: [String: MacActivityHandlerBox] = [:]

        func register(_ box: MacActivityHandlerBox, for token: String) {
            lock.withLock { boxes[token] = box }
        }

        func box(for token: String?) -> MacActivityHandlerBox? {
            guard let token else { return nil }
            return lock.withLock { boxes[token] }
        }

        func unregister(_ token: String) {
            lock.withLock { boxes[token] = nil }
        }
    }

    private static let registry = Registry()

    fileprivate static func register(_ box: MacActivityHandlerBox, for token: String) {
        registry.register(box, for: token)
    }

    fileprivate static func unregister(_ token: String) {
        registry.unregister(token)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: Self.tokenHeader),
              let box = Self.registry.box(for: token)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let stub = try box.call(request)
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

private final class MacActivityHandlerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: MacActivityURLProtocol.Handler

    init(_ handler: @escaping MacActivityURLProtocol.Handler) {
        self.handler = handler
    }

    func set(_ handler: @escaping MacActivityURLProtocol.Handler) {
        lock.withLock { self.handler = handler }
    }

    func call(_ request: URLRequest) throws -> MacActivityURLProtocol.Response {
        let current = lock.withLock { handler }
        return try current(request)
    }
}

private final class MacActivityStubSession: @unchecked Sendable {
    let session: URLSession
    private let token: String
    private let box: MacActivityHandlerBox

    init(handler: @escaping MacActivityURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let box = MacActivityHandlerBox(handler)
        self.box = box
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacActivityURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [MacActivityURLProtocol.tokenHeader: token]
        session = URLSession(configuration: configuration)
        MacActivityURLProtocol.register(box, for: token)
    }

    func setHandler(_ handler: @escaping MacActivityURLProtocol.Handler) {
        box.set(handler)
    }

    func invalidate() async {
        MacActivityURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacActivityURLProtocol.unregister(token)
    }
}

private struct MacActivityRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]

    init(_ request: URLRequest) {
        method = request.httpMethod ?? "GET"
        let url = request.url
        path = url?.path ?? ""
        let components = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        var items: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            items[item.name] = item.value ?? ""
        }
        query = items
        var fields = request.allHTTPHeaderFields ?? [:]
        fields = fields.filter {
            $0.key.caseInsensitiveCompare("X-Mariner-Mac-Activity-Stub") != .orderedSame
        }
        headers = fields
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

private final class MacActivityRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MacActivityRequest] = []

    var requests: [MacActivityRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        let recorded = MacActivityRequest(request)
        lock.withLock { storage.append(recorded) }
    }

    func requests(path: String) -> [MacActivityRequest] {
        lock.withLock { storage.filter { $0.path == path } }
    }

    func count(path: String) -> Int {
        requests(path: path).count
    }
}

// MARK: - Fixtures

private let macActivityBaseURLString = "http://mariner.activity.test:7797"
private let macActivityUnauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#
private let macActivityNotFoundJSON = #"{"code":"not_found","message":"missing"}"#
private let macActivityHomeJSON = """
{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}
"""

private let macActivityUser = User(
    id: "u1",
    username: "viewer",
    displayName: "Viewer",
    isAdmin: false,
    profile: UserProfile(id: "p1", displayName: "Viewer", kind: "standard")
)

private func macActivityEntryJSON(
    id: String,
    event: String,
    createdAt: Int
) -> String {
    #"{"id":"\#(id)","event_name":"\#(event)","event_data":{"event":"\#(event)"},"created_at":\#(createdAt)}"#
}

private func macActivityPageJSON(entries: [String], total: Int) -> String {
    #"{"items":[\#(entries.joined(separator: ","))],"total":\#(total)}"#
}

private func macActivityFirstPageEntries() -> [String] {
    var entries = [macActivityEntryJSON(id: "a1", event: "stream.started", createdAt: 1_700_000_000)]
    for index in 2...50 {
        let number = String(format: "%02d", index)
        entries.append(macActivityEntryJSON(
            id: "a\(index)",
            event: "library.scan_\(number)",
            createdAt: 1_700_000_000 - index * 60
        ))
    }
    return entries
}

private let macActivityNewestEntry = macActivityEntryJSON(
    id: "a0",
    event: "stream.started",
    createdAt: 1_700_000_100
)

private let macActivityLastEntry = macActivityEntryJSON(
    id: "a51",
    event: "playback.last_beacon",
    createdAt: 1_699_999_000
)

private let macActivitySearchErrorJSON = #"{"code":"invalid","message":"Activity page unavailable"}"#
private let macActivityRefreshErrorJSON = #"{"code":"invalid","message":"Activity refresh unavailable"}"#

// MARK: - Offscreen hosted SwiftUI helpers

private struct MacActivityAXSnapshot {
    let strings: [String]

    func contains(_ text: String) -> Bool {
        strings.contains { $0.contains(text) }
    }
}

private func macActivityAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macActivityAXCollectStrings(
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
        if let text = macActivityAXAttribute(element, attribute) as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                strings.append(trimmed)
            }
        }
    }
    if let children = macActivityAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macActivityAXCollectStrings(child, depth: depth + 1, into: &strings)
        }
    }
}

private func macActivityAXFind(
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
        if let text = macActivityAXAttribute(element, attribute) as? String,
           text.trimmingCharacters(in: .whitespacesAndNewlines) == label {
            return element
        }
    }
    if let children = macActivityAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macActivityAXFind(child, label: label, depth: depth + 1) {
                return found
            }
        }
    }
    return nil
}

private enum MacActivityWaitError: Error, CustomStringConvertible {
    case unmet(String)

    var description: String {
        switch self {
        case let .unmet(description): "Timed out waiting for \(description)"
        }
    }
}

@MainActor
private func macActivityWait(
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
    throw MacActivityWaitError.unmet(description)
}

@MainActor
private final class MacActivityHost<Content: View> {
    private let window: NSWindow
    private let hosting: NSHostingView<Content>
    private let identifier: String

    init(root: Content, size: CGSize) {
        let identifier = "MarinerMacActivity-\(UUID().uuidString)"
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
        layout()
    }

    func layout() {
        hosting.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func resize(to size: CGSize) {
        window.setContentSize(size)
        hosting.frame = NSRect(origin: .zero, size: size)
        layout()
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(140))
        layout()
    }

    private func applicationWindow() -> AXUIElement? {
        let application = AXUIElementCreateApplication(getpid())
        guard let windows = macActivityAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]
        else { return nil }
        for window in windows {
            let windowIdentifier = macActivityAXAttribute(window, kAXIdentifierAttribute) as? String
            let windowTitle = macActivityAXAttribute(window, kAXTitleAttribute) as? String
            if windowIdentifier == identifier || windowTitle == identifier {
                return window
            }
        }
        return nil
    }

    func accessibilitySnapshot() -> MacActivityAXSnapshot {
        guard let window = applicationWindow() else {
            return MacActivityAXSnapshot(strings: [])
        }
        var strings: [String] = []
        macActivityAXCollectStrings(window, into: &strings)
        return MacActivityAXSnapshot(strings: strings)
    }

    func press(label: String, requireEnabled: Bool = false) -> Bool {
        guard let window = applicationWindow(),
              let element = macActivityAXFind(window, label: label)
        else { return false }
        if requireEnabled, macActivityAXAttribute(element, kAXEnabledAttribute) as? Bool != true {
            return false
        }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    func tearDown() {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

@MainActor
private func macActivitySession(
    stub: MacActivityStubSession
) throws -> (SessionStore, SessionStore.Session) {
    let baseURL = try #require(URL(string: macActivityBaseURLString))
    let persistence = InMemorySessionPersistence(
        initial: PersistedSession(
            serverURL: baseURL,
            token: "token-1",
            deviceToken: "dev-1",
            user: macActivityUser
        )
    )
    let store = MacSyntheticSessionFactory.makeStore(
        persistence: persistence,
        session: stub.session,
        userAgent: "MacActivityTests/1.0"
    )
    let active = try #require(store.currentSession)
    return (store, active)
}

@MainActor
private func macActivityRoot<Content: View>(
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

private struct MacActivityHarness: View {
    let store: ActivityStore
    let session: SessionStore.Session
    @State private var revision: UInt64 = 0

    var body: some View {
        VStack(spacing: 0) {
            Button("MacActivityRefresh") {
                revision &+= 1
            }
            .accessibilityLabel("MacActivityRefresh")
            MacActivityView(
                store: store,
                session: session,
                refreshRevision: revision
            )
        }
    }
}

private func macActivityPageNumber(_ request: URLRequest) -> Int {
    let components = request.url.flatMap {
        URLComponents(url: $0, resolvingAgainstBaseURL: false)
    }
    let value = components?.queryItems?.first(where: { $0.name == "page" })?.value ?? "0"
    return Int(value) ?? 0
}

private func macActivityDecodedEntry(
    id: String = "a1",
    event: String = "stream.started",
    createdAt: Int = 1_700_000_000
) throws -> ActivityEntry {
    let json = macActivityEntryJSON(id: id, event: event, createdAt: createdAt)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(ActivityEntry.self, from: Data(json.utf8))
}

// MARK: - Hosted journeys

@Suite("Mac activity hosted journeys", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacActivityJourneyTests {
    private let hostSize = CGSize(width: 1080, height: 1200)

    @Test("activity loads, pages with retry, refreshes unread and marks read locally")
    func activityPagingUnreadAndMarkRead() async throws {
        let log = MacActivityRequestLog()
        let firstPage = macActivityFirstPageEntries()
        let lastPage = [macActivityLastEntry]
        let newFirstPage = [macActivityNewestEntry] + firstPage
        let secondPageJSON = macActivityPageJSON(entries: lastPage, total: 51)

        let stub = MacActivityStubSession { request in
            log.append(request)
            let page = macActivityPageNumber(request)
            if page == 0 {
                return .init(json: macActivityPageJSON(entries: firstPage, total: 51))
            }
            return .init(status: 422, json: macActivitySearchErrorJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macActivitySession(stub: stub)
        let store = ActivityStore()
        let host = MacActivityHost(
            root: macActivityRoot(
                MacActivityHarness(store: store, session: session),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        let playbackEntry = try macActivityDecodedEntry()
        let playbackLabel = strings.activityLabel(for: playbackEntry)
        try await macActivityWait("activity first page loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(playbackLabel)
                && snapshot.contains("Library Scan 50")
                && !snapshot.contains(strings.common.loadMore)
                && !snapshot.contains(strings.activity.markAllRead)
                && !snapshot.contains(strings.activity.unread)
        }
        try await host.settle()
        #expect(log.count(path: "/api/v1/activity-feed") == 1)
        let firstRequest = try #require(log.requests(path: "/api/v1/activity-feed").first)
        #expect(firstRequest.method == "GET")
        #expect(firstRequest.query["page"] == "0")
        #expect(firstRequest.query["per_page"] == "50")
        #expect(firstRequest.header("Authorization") == "Bearer token-1")
        #expect(firstRequest.header("X-Mariner-Device") == "dev-1")
        #expect(!host.accessibilitySnapshot().contains(strings.activityUnreadCount(1)))

        try await Task.sleep(for: .milliseconds(320))
        #expect(log.count(path: "/api/v1/activity-feed") == 1)

        // Bring the end marker into the viewport without pressing a control.
        host.resize(to: CGSize(width: hostSize.width, height: 7600))
        try await macActivityWait("page one failure keeps rows and shows retry") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.errors.requestRejected)
                && snapshot.contains("Library Scan 50")
                && !snapshot.contains(strings.common.tryAgain)
                && snapshot.contains(strings.common.loadMore)
        }
        try await host.settle()
        #expect(log.requests(path: "/api/v1/activity-feed").last?.query["page"] == "1")
        #expect(log.requests(path: "/api/v1/activity-feed").last?.query["per_page"] == "50")

        stub.setHandler { request in
            log.append(request)
            let page = macActivityPageNumber(request)
            if page == 0 {
                return .init(json: macActivityPageJSON(entries: firstPage, total: 51))
            }
            return .init(json: secondPageJSON)
        }
        try await host.settle()
        #expect(host.press(label: strings.common.loadMore))
        try await macActivityWait("page one retry appends last entry") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Playback Last Beacon")
                && !snapshot.contains(strings.errors.requestRejected)
                && !snapshot.contains(strings.common.tryAgain)
                && !snapshot.contains(strings.common.loadMore)
        }
        #expect(log.count(path: "/api/v1/activity-feed") == 3)
        host.resize(to: hostSize)

        stub.setHandler { request in
            log.append(request)
            let page = macActivityPageNumber(request)
            if page == 0 {
                return .init(json: macActivityPageJSON(entries: newFirstPage, total: 52))
            }
            return .init(json: macActivityPageJSON(entries: lastPage, total: 52))
        }
        try await host.settle()
        #expect(host.press(label: "MacActivityRefresh"))
        try await macActivityWait("refresh marks the new arrival unread") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.activityUnreadCount(1))
                && snapshot.contains(strings.activity.markAllRead)
                && snapshot.contains(strings.activity.unread)
                && snapshot.contains("Library Scan 50")
        }
        try await host.settle()
        #expect(store.unreadCount == 1)
        #expect(log.requests(path: "/api/v1/activity-feed").last?.query["page"] == "0")
        #expect(log.count(path: "/api/v1/activity-feed") == 4)

        stub.setHandler { request in
            log.append(request)
            let page = macActivityPageNumber(request)
            if page == 0 {
                return .init(status: 422, json: macActivityRefreshErrorJSON)
            }
            return .init(json: macActivityPageJSON(entries: lastPage, total: 52))
        }
        try await host.settle()
        #expect(host.press(label: "MacActivityRefresh"))
        try await macActivityWait("refresh failure preserves rows and unread state") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.errors.requestRejected)
                && snapshot.contains("Library Scan 50")
                && snapshot.contains(strings.activityUnreadCount(1))
                && snapshot.contains(strings.common.tryAgain)
        }
        try await host.settle()
        #expect(store.unreadCount == 1)

        stub.setHandler { request in
            log.append(request)
            let page = macActivityPageNumber(request)
            if page == 0 {
                return .init(json: macActivityPageJSON(entries: newFirstPage, total: 52))
            }
            return .init(json: macActivityPageJSON(entries: lastPage, total: 52))
        }
        try await host.settle()
        #expect(host.press(label: strings.common.tryAgain))
        try await macActivityWait("refresh retry clears error and keeps unread") {
            let snapshot = host.accessibilitySnapshot()
            return !snapshot.contains(strings.errors.requestRejected)
                && snapshot.contains("Library Scan 50")
                && snapshot.contains(strings.activityUnreadCount(1))
        }
        let requestsBeforeMarkRead = log.count(path: "/api/v1/activity-feed")
        try await host.settle()
        #expect(host.press(label: strings.activity.markAllRead))
        try await macActivityWait("mark all read clears session-local unread") {
            let snapshot = host.accessibilitySnapshot()
            return store.unreadCount == 0
                && !snapshot.contains(strings.activityUnreadCount(1))
                && !snapshot.contains(strings.activity.markAllRead)
                && !snapshot.contains(strings.activity.unread)
                && snapshot.contains("Library Scan 50")
        }
        #expect(log.count(path: "/api/v1/activity-feed") == requestsBeforeMarkRead)

        host.resize(to: CGSize(width: hostSize.width, height: 7600))
        try await macActivityWait("historical page after mark read stays read") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Playback Last Beacon")
                && !snapshot.contains(strings.activityUnreadCount(1))
                && !snapshot.contains(strings.activity.markAllRead)
                && !snapshot.contains(strings.common.loadMore)
        }
        #expect(store.unreadCount == 0)
    }

    @Test("activity pagination error retry keeps loaded rows")
    func activityPaginationRetry() async throws {
        let log = MacActivityRequestLog()
        let firstPage = macActivityFirstPageEntries()
        let stub = MacActivityStubSession { request in
            log.append(request)
            let page = macActivityPageNumber(request)
            if page == 0 {
                return .init(json: macActivityPageJSON(entries: firstPage, total: 51))
            }
            return .init(status: 422, json: macActivitySearchErrorJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macActivitySession(stub: stub)
        let store = ActivityStore()
        let host = MacActivityHost(
            root: macActivityRoot(
                MacActivityView(store: store, session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macActivityWait("activity first page loaded") {
            host.accessibilitySnapshot().contains("Library Scan 50")
        }
        try await host.settle()
        host.resize(to: CGSize(width: hostSize.width, height: 7600))
        try await macActivityWait("pagination failure keeps rows") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.errors.requestRejected)
                && snapshot.contains("Library Scan 50")
                && snapshot.contains(strings.common.loadMore)
        }
        #expect(store.entries.count == 50)
        #expect(store.errorMessage == strings.errors.requestRejected)
    }

    @Test("activity 401 routes session expiry and retired sessions never fetch")
    func activitySessionFence() async throws {
        let log = MacActivityRequestLog()
        let stub = MacActivityStubSession { request in
            log.append(request)
            return .init(status: 401, json: macActivityUnauthorizedJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macActivitySession(stub: stub)
        let store = ActivityStore()
        let host = MacActivityHost(
            root: macActivityRoot(
                MacActivityView(store: store, session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }
        try await macActivityWait("activity 401 expires session") {
            sessionStore.currentSession == nil && sessionStore.notice != nil
        }
        #expect(log.count(path: "/api/v1/activity-feed") == 1)
        host.tearDown()

        let retiredLog = MacActivityRequestLog()
        let retiredStub = MacActivityStubSession { request in
            retiredLog.append(request)
            return .init(json: macActivityPageJSON(entries: [], total: 0))
        }
        defer { await retiredStub.invalidate() }
        let (retiredStore, retiredSession) = try macActivitySession(stub: retiredStub)
        retiredStore.handleUnauthorized(for: retiredSession.client)
        #expect(retiredStore.currentSession == nil)
        let retiredActivity = ActivityStore()
        let retiredHost = MacActivityHost(
            root: macActivityRoot(
                MacActivityView(
                    store: retiredActivity,
                    session: retiredSession,
                    refreshRevision: 0
                ),
                sessionStore: retiredStore
            ),
            size: hostSize
        )
        defer { retiredHost.tearDown() }
        try await Task.sleep(for: .milliseconds(180))
        #expect(retiredLog.requests.isEmpty)
        #expect(!retiredActivity.hasLoaded)
    }

    @Test("shell reuses one activity store across destination switches without polling")
    func shellActivityLifetime() async throws {
        let log = MacActivityRequestLog()
        let entry = macActivityEntryJSON(id: "a1", event: "stream.started", createdAt: 1_700_000_000)
        let stub = MacActivityStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/home" {
                return .init(json: macActivityHomeJSON)
            }
            if path == "/api/v1/activity-feed" {
                return .init(json: macActivityPageJSON(entries: [entry], total: 1))
            }
            return .init(status: 404, json: macActivityNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macActivitySession(stub: stub)
        let theme = ThemeStore()
        let language = LanguageStore(deviceLanguage: "en")
        let host = MacActivityHost(
            root: macActivityRoot(
                MacLibraryShell(session: session)
                    .environment(theme)
                    .environment(language),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 1280, height: 900)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macActivityWait("shell Home loaded") {
            host.accessibilitySnapshot().contains(strings.more.activity)
                && log.count(path: "/api/v1/home") == 1
        }
        try await host.settle()
        #expect(host.press(label: strings.more.activity))
        try await macActivityWait("activity destination loaded") {
            host.accessibilitySnapshot().contains("Playback started")
                && log.count(path: "/api/v1/activity-feed") == 1
        }
        try await host.settle()
        #expect(host.press(label: strings.tabs.home))
        try await macActivityWait("home destination restored") {
            !host.accessibilitySnapshot().contains("Playback started")
        }
        try await host.settle()
        #expect(host.press(label: strings.more.activity))
        try await macActivityWait("activity store kept across switch") {
            host.accessibilitySnapshot().contains("Playback started")
        }
        try await host.settle()
        #expect(log.count(path: "/api/v1/activity-feed") == 1)
        try await Task.sleep(for: .milliseconds(250))
        #expect(log.count(path: "/api/v1/activity-feed") == 1)
    }
}

// MARK: - Rendering

@Suite("Mac activity rendering", .serialized)
@MainActor
struct MacActivityRenderingTests {
    @Test("activity rows render in English, Arabic RTL, Easy Reading and accessibility sizes")
    func activityRowRendering() throws {
        func render(
            locale: AppLocale,
            unread: Bool,
            size: DynamicTypeSize = .large,
            easyReading: Bool = false
        ) throws -> CGImage {
            let entry = try macActivityDecodedEntry(
                id: "a1",
                event: "stream.started",
                createdAt: 1_700_000_000
            )
            let view = MacActivityRow(entry: entry, unread: unread)
                .environment(\.locale, locale.foundationLocale)
                .environment(
                    \.layoutDirection,
                    locale.direction == .rtl ? .rightToLeft : .leftToRight
                )
                .environment(\.dynamicTypeSize, size)
                .modifier(MacEasyReadingModifier(enabled: easyReading))
                .marinerThemeContext(.marinerDark)
                .frame(width: 520)
                .background(MarinerPalette.background)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }

        let standard = try render(locale: .en, unread: false)
        let unread = try render(locale: .en, unread: true)
        let arabic = try render(locale: .ar, unread: true)
        let easy = try render(locale: .en, unread: true, easyReading: true)
        let accessible = try render(locale: .en, unread: true, size: .accessibility3)
        #expect(standard.width == 520)
        #expect(unread.width == 520)
        #expect(arabic.width == 520)
        #expect(standard.height > 60)
        #expect(unread.height >= standard.height)
        #expect(easy.height >= standard.height)
        #expect(
            accessible.height >= standard.height,
            "standard \(standard.height), easy \(easy.height), accessible \(accessible.height)"
        )
    }
}
