import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MarinerKit
import Observation
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Local fixture transport

private final class MacDiscoveryURLProtocol: URLProtocol {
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
    fileprivate static let tokenHeader = "X-Mariner-Mac-Discovery-Stub"

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var boxes: [String: MacDiscoveryHandlerBox] = [:]

        func register(_ box: MacDiscoveryHandlerBox, for token: String) {
            lock.withLock { boxes[token] = box }
        }

        func box(for token: String?) -> MacDiscoveryHandlerBox? {
            guard let token else { return nil }
            return lock.withLock { boxes[token] }
        }

        func unregister(_ token: String) {
            lock.withLock { boxes[token] = nil }
        }
    }

    private static let registry = Registry()

    fileprivate static func register(_ box: MacDiscoveryHandlerBox, for token: String) {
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

private final class MacDiscoveryHandlerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: MacDiscoveryURLProtocol.Handler

    init(_ handler: @escaping MacDiscoveryURLProtocol.Handler) {
        self.handler = handler
    }

    func set(_ handler: @escaping MacDiscoveryURLProtocol.Handler) {
        lock.withLock { self.handler = handler }
    }

    func call(_ request: URLRequest) throws -> MacDiscoveryURLProtocol.Response {
        let current = lock.withLock { handler }
        return try current(request)
    }
}

private final class MacDiscoveryStubSession: @unchecked Sendable {
    let session: URLSession
    private let token: String
    private let box: MacDiscoveryHandlerBox

    init(handler: @escaping MacDiscoveryURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let box = MacDiscoveryHandlerBox(handler)
        self.box = box
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacDiscoveryURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [MacDiscoveryURLProtocol.tokenHeader: token]
        session = URLSession(configuration: configuration)
        MacDiscoveryURLProtocol.register(box, for: token)
    }

    func setHandler(_ handler: @escaping MacDiscoveryURLProtocol.Handler) {
        box.set(handler)
    }

    func invalidate() async {
        MacDiscoveryURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacDiscoveryURLProtocol.unregister(token)
    }
}

private func macDiscoveryRequestBody(_ request: URLRequest) -> Data {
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

private struct MacDiscoveryRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data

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
            $0.key.caseInsensitiveCompare("X-Mariner-Mac-Discovery-Stub") != .orderedSame
        }
        headers = fields
        body = macDiscoveryRequestBody(request)
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    var bodyObject: [String: Any] {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }
}

private final class MacDiscoveryRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MacDiscoveryRequest] = []

    var requests: [MacDiscoveryRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        let recorded = MacDiscoveryRequest(request)
        lock.withLock { storage.append(recorded) }
    }

    func requests(path: String, method: String? = nil) -> [MacDiscoveryRequest] {
        lock.withLock {
            storage.filter { request in
                guard request.path == path else { return false }
                if let method { return request.method == method }
                return true
            }
        }
    }

    func count(path: String, method: String? = nil) -> Int {
        requests(path: path, method: method).count
    }
}

// MARK: - Fixtures

private let macDiscoveryBaseURLString = "http://mariner.discovery.test:7797"
private let macDiscoveryUnauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#
private let macDiscoveryNotFoundJSON = #"{"code":"not_found","message":"missing"}"#
private let macDiscoveryTechnicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":3600,"created_at":1,"updated_at":2}}"#

private let macDiscoveryMovieJSON = """
{"id":"m1","library_id":"movies","title":"Dune: Part Two","year":2024,"overview":"A desert crossing.","favorited":false}
"""

private let macDiscoveryMovieEntryJSON = """
{"kind":"movie","item":{"id":"m1","library_id":"movies","title":"Dune: Part Two","year":2024,"favorited":false}}
"""

private let macDiscoveryShowEntryJSON = """
{"kind":"tv","show":{"id":"s1","library_id":"shows","title":"Harbor Lights","year":2020},"episode_count":1}
"""

private let macDiscoveryGenresJSON = """
[
  {"id":"g1","name":"Server Label","key":"science_fiction","item_count":2,"image_url":null},
  {"id":"g2","name":"BBC Four","item_count":1}
]
"""

private let macDiscoveryGenrePageJSON = """
{"items":[\(macDiscoveryMovieEntryJSON),\(macDiscoveryShowEntryJSON)],"total":2,"offset":0,"limit":40,"next_cursor":null}
"""

private func macDiscoveryPeoplePageJSON(
    _ people: [(id: String, name: String, credits: Int)],
    total: Int,
    offset: Int = 0,
    limit: Int = 40
) -> String {
    let rows = people.map {
        #"{"id":"\#($0.id)","name":"\#($0.name)","headshot_url":null,"credit_count":\#($0.credits)}"#
    }.joined(separator: ",")
    return #"{"people":[\#(rows)],"total":\#(total),"offset":\#(offset),"limit":\#(limit)}"#
}

private let macDiscoveryPersonJSON = """
{"id":"p1","name":"Ada Actor","headshot_url":null,"credit_count":5}
"""

private let macDiscoveryPersonCreditsJSON = """
{"items":[\(macDiscoveryMovieEntryJSON)],"total":1,"offset":0,"limit":40,"next_cursor":null}
"""

private let macDiscoverySearchPeopleJSON = """
{"items":[],"people":[{"id":"p1","name":"Ada Actor","headshot_url":null,"credit_count":5}],"suggestion":null,"total":0,"offset":0,"limit":20}
"""

private let macDiscoveryHomeJSON = """
{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}
"""

private let macDiscoveryUser = User(
    id: "u1",
    username: "viewer",
    displayName: "Viewer",
    isAdmin: false,
    profile: UserProfile(id: "p1", displayName: "Viewer", kind: "standard")
)

private let macDiscoveryKidUser = User(
    id: "u2",
    username: "kid",
    displayName: "Kid",
    isAdmin: false,
    profile: UserProfile(id: "p2", displayName: "Kid", kind: "kid")
)

private let macDiscoveryGrandparentUser = User(
    id: "u3",
    username: "grandparent",
    displayName: "Grandparent",
    isAdmin: false,
    profile: UserProfile(id: "p3", displayName: "Grandparent", kind: "grandparent")
)

// MARK: - Offscreen hosted SwiftUI helpers

private struct MacDiscoveryAXSnapshot {
    let strings: [String]

    func contains(_ text: String) -> Bool {
        strings.contains { $0.contains(text) }
    }
}

private func macDiscoveryAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macDiscoveryAXCollectStrings(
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
        if let text = macDiscoveryAXAttribute(element, attribute) as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                strings.append(trimmed)
            }
        }
    }
    if let children = macDiscoveryAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macDiscoveryAXCollectStrings(child, depth: depth + 1, into: &strings)
        }
    }
}

private func macDiscoveryAXFind(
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
        if let text = macDiscoveryAXAttribute(element, attribute) as? String,
           text.trimmingCharacters(in: .whitespacesAndNewlines) == label {
            return element
        }
    }
    if let children = macDiscoveryAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macDiscoveryAXFind(child, label: label, depth: depth + 1) {
                return found
            }
        }
    }
    return nil
}

private func macDiscoveryAXFrame(_ element: AXUIElement) -> CGRect? {
    guard let positionValue = macDiscoveryAXAttribute(element, kAXPositionAttribute),
          let sizeValue = macDiscoveryAXAttribute(element, kAXSizeAttribute)
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: point, size: size)
}

private enum MacDiscoveryWaitError: Error, CustomStringConvertible {
    case unmet(String)

    var description: String {
        switch self {
        case let .unmet(description): "Timed out waiting for \(description)"
        }
    }
}

@MainActor
private func macDiscoveryWait(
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
    throw MacDiscoveryWaitError.unmet(description)
}

@MainActor
private final class MacDiscoveryHost<Content: View> {
    private let window: NSWindow
    private let hosting: NSHostingView<Content>
    private let identifier: String

    init(
        root: Content,
        size: CGSize,
        styleMask: NSWindow.StyleMask = [.borderless],
        addsToolbar: Bool = false
    ) {
        let identifier = "MarinerMacDiscovery-\(UUID().uuidString)"
        let hosting = NSHostingView(rootView: root)
        if styleMask.contains(.titled) {
            hosting.sizingOptions = [.minSize]
        }
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = identifier
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.alphaValue = 0
        if addsToolbar {
            let toolbar = NSToolbar(identifier: "MarinerMacDiscoveryToolbar")
            window.toolbar = toolbar
            window.toolbarStyle = .unified
        }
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

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(140))
        layout()
    }

    private func applicationWindow() -> AXUIElement? {
        let application = AXUIElementCreateApplication(getpid())
        guard let windows = macDiscoveryAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]
        else { return nil }
        for window in windows {
            let windowIdentifier = macDiscoveryAXAttribute(window, kAXIdentifierAttribute) as? String
            let windowTitle = macDiscoveryAXAttribute(window, kAXTitleAttribute) as? String
            if windowIdentifier == identifier || windowTitle == identifier {
                return window
            }
        }
        return nil
    }

    func accessibilitySnapshot() -> MacDiscoveryAXSnapshot {
        guard let window = applicationWindow() else {
            return MacDiscoveryAXSnapshot(strings: [])
        }
        var strings: [String] = []
        macDiscoveryAXCollectStrings(window, into: &strings)
        return MacDiscoveryAXSnapshot(strings: strings)
    }

    func press(label: String, requireEnabled: Bool = false) -> Bool {
        guard let window = applicationWindow(),
              let element = macDiscoveryAXFind(window, label: label)
        else { return false }
        if requireEnabled, macDiscoveryAXAttribute(element, kAXEnabledAttribute) as? Bool != true {
            return false
        }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    func frame(label: String) -> CGRect? {
        guard let window = applicationWindow(),
              let element = macDiscoveryAXFind(window, label: label)
        else { return nil }
        return macDiscoveryAXFrame(element)
    }

    func windowFrame() -> CGRect? {
        guard let window = applicationWindow() else { return nil }
        return macDiscoveryAXFrame(window)
    }

    private func allWindows() -> [AXUIElement] {
        let application = AXUIElementCreateApplication(getpid())
        return macDiscoveryAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    func snapshotAcrossWindows() -> MacDiscoveryAXSnapshot {
        var strings: [String] = []
        for window in allWindows() {
            macDiscoveryAXCollectStrings(window, into: &strings)
        }
        return MacDiscoveryAXSnapshot(strings: strings)
    }

    private func window(containing marker: String) -> AXUIElement? {
        for window in allWindows() {
            var strings: [String] = []
            macDiscoveryAXCollectStrings(window, into: &strings)
            if strings.contains(where: { $0.contains(marker) }) {
                return window
            }
        }
        return nil
    }

    func press(label: String, inWindowContaining marker: String) -> Bool {
        guard let window = window(containing: marker),
              let element = macDiscoveryAXFind(window, label: label)
        else { return false }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    func tearDown() {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

@MainActor
private func macDiscoverySession(
    stub: MacDiscoveryStubSession,
    user: User = macDiscoveryUser
) throws -> (SessionStore, SessionStore.Session) {
    let baseURL = try #require(URL(string: macDiscoveryBaseURLString))
    let persistence = InMemorySessionPersistence(
        initial: PersistedSession(
            serverURL: baseURL,
            token: "token-1",
            deviceToken: "dev-1",
            user: user
        )
    )
    let store = MacSyntheticSessionFactory.makeStore(
        persistence: persistence,
        session: stub.session,
        userAgent: "MacDiscoveryTests/1.0"
    )
    let active = try #require(store.currentSession)
    return (store, active)
}

@MainActor
private func macDiscoveryRoot<Content: View>(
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

@MainActor
private func macDiscoveryPress(
    _ host: MacDiscoveryHost<some View>,
    label: String,
    timeout: Duration = .seconds(2)
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if host.press(label: label) { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return host.press(label: label)
}

@MainActor
private func macDiscoveryPressInWindow(
    _ host: MacDiscoveryHost<some View>,
    label: String,
    marker: String,
    timeout: Duration = .seconds(2)
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if host.press(label: label, inWindowContaining: marker) { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return host.press(label: label, inWindowContaining: marker)
}

@MainActor
@Observable
private final class MacDiscoveryPathModel {
    var path: [MacMediaTarget]

    init(path: [MacMediaTarget] = []) {
        self.path = path
    }
}

private struct MacDiscoveryRoutes<Root: View>: View {
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Bindable var pathModel: MacDiscoveryPathModel
    @ViewBuilder let root: () -> Root

    var body: some View {
        NavigationStack(path: $pathModel.path) {
            root()
                .navigationDestination(for: MacMediaTarget.self) { target in
                    switch target {
                    case let .item(id):
                        MacItemDetailView(
                            itemId: id,
                            session: session,
                            refreshRevision: refreshRevision
                        )
                    case let .show(id):
                        MacShowDetailView(
                            showId: id,
                            session: session,
                            refreshRevision: refreshRevision
                        )
                    case let .season(id):
                        MacSeasonDetailView(
                            seasonId: id,
                            session: session,
                            refreshRevision: refreshRevision
                        )
                    case let .library(id):
                        Text(id)
                    case let .genre(id, name):
                        MacGenreBrowseView(
                            genreId: id,
                            title: name,
                            session: session,
                            refreshRevision: refreshRevision,
                            onOpen: { target in
                                pathModel.path.append(target)
                            }
                        )
                    case let .person(id, name):
                        MacPersonDetailView(
                            personId: id,
                            name: name,
                            session: session,
                            refreshRevision: refreshRevision,
                            onOpen: { target in
                                pathModel.path.append(target)
                            }
                        )
                    }
                }
        }
    }
}

// MARK: - Policy and naming

@Suite("Mac discovery policy and naming")
struct MacDiscoveryPolicyTests {
    @Test("full navigation alone exposes discovery routes and People search")
    func navigationSets() {
        #expect(MacDiscoveryPolicy.isDiscoveryAvailable(for: .full))
        #expect(!MacDiscoveryPolicy.isDiscoveryAvailable(for: .simple))
        #expect(!MacDiscoveryPolicy.isDiscoveryAvailable(for: .kid))
        #expect(MacDiscoveryPolicy.searchScopes(for: .full) == SearchScope.allCases)
        #expect(MacDiscoveryPolicy.searchScopes(for: .simple) == [.all, .movie, .tv])
        #expect(MacDiscoveryPolicy.searchScopes(for: .kid) == [.all, .movie, .tv])

        let mediaTargets: [MacMediaTarget] = [
            .item("m1"), .show("s1"), .season("sea1"), .library("lib1"),
        ]
        for navSet in MarinerNavSet.allCases {
            for target in mediaTargets {
                #expect(MacDiscoveryPolicy.allows(target, for: navSet))
            }
            #expect(
                MacDiscoveryPolicy.allows(
                    .genre(id: "g1", name: "Drama"),
                    for: navSet
                ) == (navSet == .full)
            )
            #expect(
                MacDiscoveryPolicy.allows(
                    .person(id: "p1", name: "Ada"),
                    for: navSet
                ) == (navSet == .full)
            )
        }

        #expect(
            MacDiscoveryPolicy.effectiveSearchScope(
                .people,
                allowedScopes: [.all, .movie, .tv]
            ) == .all
        )
        #expect(
            MacDiscoveryPolicy.effectiveSearchScope(
                .people,
                allowedScopes: SearchScope.allCases
            ) == .people
        )
        #expect(MacDiscoveryPolicy.effectiveSearchScope(.tv, allowedScopes: [.tv]) == .tv)
        #expect(MacDiscoveryPolicy.effectiveSearchScope(.all, allowedScopes: []) == .all)

        #expect(
            MacSearchScopePolicy.effectiveScopes(
                allowedScopes: [],
                canSearchPeople: true
            ) == SearchScope.allCases
        )
        #expect(
            MacSearchScopePolicy.effectiveScopes(
                allowedScopes: [],
                canSearchPeople: false
            ) == [.all, .movie, .tv]
        )
        #expect(
            MacSearchScopePolicy.effectiveScopes(
                allowedScopes: SearchScope.allCases,
                canSearchPeople: false
            ) == [.all, .movie, .tv]
        )
        #expect(
            MacSearchScopePolicy.effectiveScopes(
                allowedScopes: [.people],
                canSearchPeople: false
            ) == [.all]
        )
        #expect(
            MacSearchScopePolicy.effectiveScopes(
                allowedScopes: [.all, .movie, .tv],
                canSearchPeople: true
            ) == [.all, .movie, .tv]
        )
    }

    @Test("navigation normalization strips discovery routes outside full navigation")
    func navigationNormalization() {
        var state = MacLibraryNavigationState()
        state.select(.movies)
        state.open(.item("m1"))
        state.open(.person(id: "p1", name: "Ada"))
        state.open(.show("s1"))
        state.select(.genres)
        state.open(.genre(id: "g1", name: "Drama"))

        state.normalize(
            for: MacLibraryNavigationPolicy.allowedDestinations(for: .full),
            navSet: .full
        )
        #expect(state.selection == .genres)
        #expect(state.path == [.genre(id: "g1", name: "Drama")])
        #expect(
            state.path(for: .movies)
                == [.item("m1"), .person(id: "p1", name: "Ada"), .show("s1")]
        )

        state.normalize(
            for: MacLibraryNavigationPolicy.allowedDestinations(for: .kid),
            navSet: .kid
        )
        #expect(state.selection == .home)
        #expect(state.path(for: .genres).isEmpty)
        #expect(state.path(for: .movies) == [.item("m1"), .show("s1")])
    }

    @Test("canonical genre keys localize in six locales with server-name fallback")
    func genreNames() {
        let canonicalKeys = [
            "action", "adventure", "animation", "comedy", "crime", "documentary",
            "drama", "family", "fantasy", "history", "horror", "music", "mystery",
            "romance", "science_fiction", "tv_movie", "thriller", "war", "western",
            "action_adventure", "kids", "news", "reality", "sci_fi_fantasy", "soap",
            "talk", "war_politics", "suspense", "mini_series", "anime", "children",
            "game_show",
        ]
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            for key in canonicalKeys {
                let genre = Genre(
                    id: "g-\(key)",
                    name: "Server Label",
                    itemCount: 2,
                    key: key
                )
                let localized = MacDiscoveryPolicy.genreName(genre, in: strings)
                #expect(!localized.isEmpty, "\(locale.rawValue) \(key)")
                #expect(localized != "Server Label", "\(locale.rawValue) \(key)")
                #expect(!localized.contains("_"), "\(locale.rawValue) \(key)")
            }
            let canonical = Genre(
                id: "g1",
                name: "Server Label",
                itemCount: 2,
                key: "science_fiction"
            )
            #expect(
                MacDiscoveryPolicy.genreName(canonical, in: strings)
                    == strings.genres.scienceFiction
            )
            let provider = Genre(id: "g2", name: "BBC Four", itemCount: 1)
            #expect(MacDiscoveryPolicy.genreName(provider, in: strings) == "BBC Four")
            let lowercaseProvider = Genre(id: "g3", name: "bbc four", itemCount: 1)
            #expect(
                MacDiscoveryPolicy.genreName(lowercaseProvider, in: strings)
                    == "Bbc Four"
            )
            let unnamed = Genre(id: "g4", name: "  ", itemCount: 0, key: "unknown_key")
            #expect(
                MacDiscoveryPolicy.genreName(unnamed, in: strings)
                    == strings.common.untitled
            )
        }
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            for option in PersonSortOption.allCases {
                #expect(!MacPersonSortMenu.title(option, in: strings).isEmpty)
            }
        }
    }
}

// MARK: - Store request integration

@Suite("Mac discovery store request integration", .timeLimit(.minutes(1)))
@MainActor
struct MacDiscoveryStoreIntegrationTests {
    private func client(_ stub: MacDiscoveryStubSession) throws -> MarinerClient {
        let baseURL = try #require(URL(string: macDiscoveryBaseURLString))
        return MarinerClient(
            baseURL: baseURL,
            token: "token-1",
            deviceToken: "dev-1",
            session: stub.session
        )
    }

    @Test("existing discovery stores encode genre, people, person and paging queries")
    func storeQueries() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let query = URLComponents(
                url: request.url ?? URL(fileURLWithPath: "/"),
                resolvingAgainstBaseURL: false
            )?.queryItems ?? []
            let offset = query.first(where: { $0.name == "offset" })?.value ?? "0"
            switch path {
            case "/api/v1/genres":
                return .init(json: macDiscoveryGenresJSON)
            case "/api/v1/people":
                if offset == "2" {
                    return .init(json: macDiscoveryPeoplePageJSON(
                        [("p3", "Third Writer", 1)],
                        total: 3,
                        offset: 2
                    ))
                }
                return .init(json: macDiscoveryPeoplePageJSON(
                    [("p1", "Ada Actor", 5), ("p2", "Grace Director", 2)],
                    total: 3
                ))
            case "/api/v1/people/p1":
                return .init(json: macDiscoveryPersonJSON)
            case "/api/v1/browse":
                return .init(json: macDiscoveryPersonCreditsJSON)
            default:
                return .init(status: 404, json: macDiscoveryNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let mariner = try client(stub)

        let genres = GenresStore()
        await genres.load(client: mariner)
        #expect(genres.genres.map(\.id) == ["g1", "g2"])
        let genreRequest = try #require(log.requests(path: "/api/v1/genres").first)
        #expect(genreRequest.method == "GET")
        #expect(genreRequest.header("Authorization") == "Bearer token-1")
        #expect(genreRequest.header("X-Mariner-Device") == "dev-1")

        let people = PeopleStore()
        await people.load(client: mariner)
        var request = try #require(log.requests(path: "/api/v1/people").last)
        #expect(request.query["offset"] == "0")
        #expect(request.query["limit"] == "40")
        #expect(request.query["sort"] == "credits")
        #expect(request.query["direction"] == "desc")
        #expect(request.query["role"] == nil)
        #expect(people.people.map(\.id) == ["p1", "p2"])
        #expect(people.total == 3 && people.hasMore)

        await people.toggleRole(.actor, client: mariner)
        request = try #require(log.requests(path: "/api/v1/people").last)
        #expect(request.query["role"] == "actor")
        await people.setSort(.name, client: mariner)
        request = try #require(log.requests(path: "/api/v1/people").last)
        #expect(request.query["sort"] == "name")
        #expect(request.query["direction"] == "asc")
        await people.setRoles([], client: mariner)
        await people.loadMore(client: mariner)
        request = try #require(log.requests(path: "/api/v1/people").last)
        #expect(request.query["offset"] == "2")

        let person = PersonDetailStore()
        await person.loadPage(personId: "p1", client: mariner)
        #expect(person.person?.name == "Ada Actor")
        #expect(person.credits.map(\.id) == ["m1"])
        let personRequest = try #require(log.requests(path: "/api/v1/people/p1").first)
        #expect(personRequest.header("Authorization") == "Bearer token-1")
        let browseRequest = try #require(log.requests(path: "/api/v1/browse", method: "POST").first)
        let browseBody = browseRequest.bodyObject
        let scope = try #require(browseBody["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "person")
        #expect(scope["id"] as? String == "p1")
        #expect(browseBody["sorts"] as? [String] == ["title_asc"])

        await person.setCreditSort(.titleDesc, personId: "p1", client: mariner)
        let sortedRequest = try #require(log.requests(path: "/api/v1/browse", method: "POST").last)
        #expect(sortedRequest.bodyObject["sorts"] as? [String] == ["title_desc"])
        #expect(person.creditSort == .titleDesc)
    }
}

// MARK: - Hosted journeys

@Suite("Mac discovery hosted journeys", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDiscoveryJourneyTests {
    private let hostSize = CGSize(width: 1180, height: 1200)

    @Test("genres load canonical names and genre browse opens items preserving history")
    func genresAndGenreBrowse() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/genres" {
                return .init(json: macDiscoveryGenresJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(json: macDiscoveryGenrePageJSON)
            }
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDiscoveryMovieJSON)
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDiscoveryTechnicalJSON)
            }
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let pathModel = MacDiscoveryPathModel()
        let host = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacDiscoveryRoutes(
                    session: session,
                    refreshRevision: 0,
                    pathModel: pathModel
                ) {
                    MacGenresView(session: session, refreshRevision: 0)
                },
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        let genreLabel = "\(strings.genres.scienceFiction), \(strings.titlesCount(2))"
        try await macDiscoveryWait("genres loaded with canonical and fallback names") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(genreLabel)
                && snapshot.contains("BBC Four, \(strings.titlesCount(1))")
                && snapshot.contains(strings.genreCount(2))
        }
        try await host.settle()
        #expect(log.count(path: "/api/v1/genres") == 1)
        let genresRequest = try #require(log.requests(path: "/api/v1/genres").first)
        #expect(genresRequest.header("Authorization") == "Bearer token-1")
        #expect(genresRequest.header("X-Mariner-Device") == "dev-1")

        #expect(host.press(label: genreLabel))
        let expectedGenre = MacMediaTarget.genre(id: "g1", name: strings.genres.scienceFiction)
        try await macDiscoveryWait("genre browse loaded and pushed genre target") {
            let snapshot = host.accessibilitySnapshot()
            return pathModel.path == [expectedGenre]
                && log.count(path: "/api/v1/browse", method: "POST") == 1
                && snapshot.contains("Dune: Part Two, 2024")
                && snapshot.contains(strings.titlesCount(2))
        }
        try await host.settle()
        let browseRequest = try #require(log.requests(path: "/api/v1/browse", method: "POST").first)
        let browseBody = browseRequest.bodyObject
        let scope = try #require(browseBody["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "genre")
        #expect(scope["id"] as? String == "g1")
        #expect(browseBody["sorts"] as? [String] == ["title_asc"])
        #expect(browseRequest.header("Authorization") == "Bearer token-1")

        #expect(host.press(label: "Dune: Part Two, 2024"))
        try await macDiscoveryWait("item detail opened after genre preserved in path") {
            let snapshot = host.accessibilitySnapshot()
            return pathModel.path == [expectedGenre, .item("m1")]
                && log.count(path: "/api/v1/items/m1") == 1
                && snapshot.contains(strings.common.addFavorite)
        }
        pathModel.path.removeLast()
        try await macDiscoveryWait("back returns to genre browse") {
            let snapshot = host.accessibilitySnapshot()
            return pathModel.path == [expectedGenre]
                && snapshot.contains("Dune: Part Two, 2024")
                && !snapshot.contains(strings.common.addFavorite)
        }
        #expect(log.count(path: "/api/v1/genres") == 1)
    }

    @Test("genre browse retries failures and preserves loaded rows across page errors")
    func genreBrowseErrorsAndPaging() async throws {
        let log = MacDiscoveryRequestLog()
        let firstPage = """
        {"items":[\(macDiscoveryMovieEntryJSON)],"total":2,"offset":0,"limit":40,"next_cursor":null}
        """
        let secondPage = """
        {"items":[\(macDiscoveryShowEntryJSON)],"total":2,"offset":1,"limit":40,"next_cursor":null}
        """
        let errorPage = #"{"code":"invalid","message":"Genre page unavailable"}"#
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            let body = (try? JSONSerialization.jsonObject(
                with: macDiscoveryRequestBody(request)
            ) as? [String: Any]) ?? [:]
            let offset = body["offset"] as? Int
            if offset == 1 {
                return .init(status: 422, json: errorPage)
            }
            return .init(json: firstPage)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let host = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacGenreBrowseView(
                    genreId: "g1",
                    title: "Science Fiction",
                    session: session,
                    refreshRevision: 0,
                    onOpen: { _ in }
                ),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macDiscoveryWait("first genre page loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Dune: Part Two, 2024")
                && snapshot.contains(strings.common.loadMore)
        }
        try await host.settle()
        #expect(host.press(label: strings.common.loadMore))
        try await macDiscoveryWait("load more failure keeps loaded row and shows retry") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Genre page unavailable")
                && snapshot.contains("Dune: Part Two, 2024")
                && snapshot.contains(strings.common.tryAgain)
                && !snapshot.contains(strings.common.loadMore)
        }
        stub.setHandler { request in
            log.append(request)
            let body = (try? JSONSerialization.jsonObject(
                with: macDiscoveryRequestBody(request)
            ) as? [String: Any]) ?? [:]
            if (body["offset"] as? Int) == 1 {
                return .init(json: secondPage)
            }
            return .init(json: firstPage)
        }
        try await host.settle()
        #expect(host.press(label: strings.common.tryAgain))
        try await macDiscoveryWait("retry appends page two and clears error") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Harbor Lights, TV · 2020 · 1 episode")
                && !snapshot.contains("Genre page unavailable")
                && !snapshot.contains(strings.common.loadMore)
        }
        let browseRequests = log.requests(path: "/api/v1/browse", method: "POST")
        #expect(browseRequests.count == 3)
        #expect(browseRequests.first?.bodyObject["offset"] == nil)
        #expect(browseRequests.last?.bodyObject["offset"] as? Int == 1)
        let scope = try #require(browseRequests.first?.bodyObject["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "genre")
        #expect(scope["id"] as? String == "g1")
    }

    @Test("people directory filters, toggles views, pages and opens person credits")
    func peopleDirectoryAndPersonDetail() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            let query = URLComponents(
                url: request.url ?? URL(fileURLWithPath: "/"),
                resolvingAgainstBaseURL: false
            )?.queryItems ?? []
            let queryValue: (String) -> String? = { name in
                query.first(where: { $0.name == name })?.value
            }
            if method == "GET", path == "/api/v1/people" {
                if queryValue("role") == "actor" {
                    return .init(json: macDiscoveryPeoplePageJSON(
                        [("p1", "Ada Actor", 5)],
                        total: 1
                    ))
                }
                if queryValue("offset") == "2" {
                    return .init(json: macDiscoveryPeoplePageJSON(
                        [("p3", "Third Writer", 1)],
                        total: 3,
                        offset: 2
                    ))
                }
                if queryValue("sort") == "name" {
                    return .init(json: macDiscoveryPeoplePageJSON(
                        [("p2", "Grace Director", 2), ("p1", "Ada Actor", 5)],
                        total: 3
                    ))
                }
                return .init(json: macDiscoveryPeoplePageJSON(
                    [("p1", "Ada Actor", 5), ("p2", "Grace Director", 2)],
                    total: 3
                ))
            }
            if method == "GET", path == "/api/v1/people/p1" {
                return .init(json: macDiscoveryPersonJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(json: macDiscoveryPersonCreditsJSON)
            }
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDiscoveryMovieJSON)
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDiscoveryTechnicalJSON)
            }
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let pathModel = MacDiscoveryPathModel()
        let host = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacDiscoveryRoutes(
                    session: session,
                    refreshRevision: 0,
                    pathModel: pathModel
                ) {
                    MacPeopleView(session: session, refreshRevision: 0)
                },
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macDiscoveryWait("people directory loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.peopleCount(3))
                && snapshot.contains("Ada Actor, 5 credits")
                && snapshot.contains(strings.common.loadMore)
        }
        try await host.settle()
        #expect(log.count(path: "/api/v1/people") == 1)
        let firstRequest = try #require(log.requests(path: "/api/v1/people").first)
        #expect(firstRequest.query["offset"] == "0")
        #expect(firstRequest.query["limit"] == "40")
        #expect(firstRequest.query["sort"] == "credits")
        #expect(firstRequest.query["direction"] == "desc")
        #expect(firstRequest.header("Authorization") == "Bearer token-1")

        #expect(host.press(label: strings.people.actors))
        try await macDiscoveryWait("actor role filter reloads directory") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.peopleCount(1))
                && snapshot.contains("Ada Actor, 5 credits")
                && log.requests(path: "/api/v1/people").last?.query["role"] == "actor"
        }
        try await host.settle()
        #expect(host.press(label: strings.people.allRoles))
        try await macDiscoveryWait("all roles clears filter") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.peopleCount(3))
                && log.requests(path: "/api/v1/people").last?.query["role"] == nil
        }
        try await host.settle()

        #expect(host.press(label: strings.common.loadMore))
        try await macDiscoveryWait("second people page appended") {
            let snapshot = host.accessibilitySnapshot()
            let last = log.requests(path: "/api/v1/people").last
            return last?.query["offset"] == "2"
                && snapshot.contains("Third Writer, 1 credit")
                && !snapshot.contains(strings.common.loadMore)
        }

        #expect(host.press(label: "Ada Actor, 5 credits"))
        let expectedPerson = MacMediaTarget.person(id: "p1", name: "Ada Actor")
        try await macDiscoveryWait("person detail loaded with credits") {
            let snapshot = host.accessibilitySnapshot()
            return pathModel.path == [expectedPerson]
                && log.count(path: "/api/v1/people/p1") == 1
                && snapshot.contains(strings.people.creditsTitle)
                && snapshot.contains("5 credits")
                && snapshot.contains("Dune: Part Two, 2024")
        }
        try await host.settle()
        let personBrowse = try #require(
            log.requests(path: "/api/v1/browse", method: "POST").first
        )
        let personScope = try #require(personBrowse.bodyObject["scope"] as? [String: Any])
        #expect(personScope["kind"] as? String == "person")
        #expect(personScope["id"] as? String == "p1")
        #expect(personBrowse.bodyObject["sorts"] as? [String] == ["title_asc"])

        #expect(host.press(label: "Dune: Part Two, 2024"))
        try await macDiscoveryWait("credit item pushes after person history") {
            let snapshot = host.accessibilitySnapshot()
            return pathModel.path == [expectedPerson, .item("m1")]
                && log.count(path: "/api/v1/items/m1") == 1
                && snapshot.contains(strings.common.addFavorite)
        }
        pathModel.path.removeLast()
        try await macDiscoveryWait("back returns to person credits") {
            let snapshot = host.accessibilitySnapshot()
            return pathModel.path == [expectedPerson]
                && snapshot.contains(strings.people.creditsTitle)
                && snapshot.contains("Dune: Part Two, 2024")
                && !snapshot.contains(strings.common.addFavorite)
        }
    }

    @Test("person detail keeps route name and credits when the person lookup fails")
    func personDetailLookupFallback() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p1" {
                return .init(status: 422, json: #"{"code":"invalid","message":"Person unavailable"}"#)
            }
            if path == "/api/v1/browse" {
                return .init(json: macDiscoveryPersonCreditsJSON)
            }
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let host = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacPersonDetailView(
                    personId: "p1",
                    name: "Ada Actor",
                    session: session,
                    refreshRevision: 0,
                    onOpen: { _ in }
                ),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macDiscoveryWait("route-name fallback keeps credits usable") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Ada Actor")
                && snapshot.contains("Person unavailable")
                && snapshot.contains("Dune: Part Two, 2024")
                && snapshot.contains(strings.common.tryAgain)
        }
        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/people/p1" {
                return .init(json: macDiscoveryPersonJSON)
            }
            if path == "/api/v1/browse" {
                return .init(json: macDiscoveryPersonCreditsJSON)
            }
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        try await host.settle()
        #expect(host.press(label: strings.common.tryAgain))
        try await macDiscoveryWait("person retry restores credit count") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("5 credits")
                && !snapshot.contains("Person unavailable")
                && snapshot.contains("Dune: Part Two, 2024")
        }
    }

    @Test("search opens people only for full navigation and preserves query and results")
    func searchPeopleAndRestrictions() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/search" {
                return .init(json: macDiscoverySearchPeopleJSON)
            }
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let strings = AppStrings.forLocale(.en)
        let search = MacSearchState()
        search.query = "Ada"
        var opened: [MacMediaTarget] = []
        let host = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacSearchView(
                    home: HomeStore(),
                    session: session,
                    search: search,
                    onOpen: { target in opened.append(target) }
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 920, height: 760)
        )
        defer { host.tearDown() }

        try await macDiscoveryWait("people-only search result") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.searchPeopleMatched(1))
                && snapshot.contains(strings.search.viewPeople)
                && log.count(path: "/api/v1/search") == 1
        }
        let firstSearch = try #require(log.requests(path: "/api/v1/search").first)
        #expect(firstSearch.query["q"] == "Ada")
        #expect(firstSearch.query["type"] == nil)
        #expect(firstSearch.query["offset"] == "0")
        #expect(firstSearch.query["limit"] == "20")
        #expect(firstSearch.header("Authorization") == "Bearer token-1")

        #expect(host.press(label: strings.search.viewPeople))
        try await macDiscoveryWait("people scope opened with person action") {
            let snapshot = host.accessibilitySnapshot()
            return search.scope == .people
                && snapshot.contains(strings.openPerson("Ada Actor"))
                && snapshot.contains("5 credits")
                && log.count(path: "/api/v1/search") == 2
        }
        try await host.settle()
        #expect(host.press(label: strings.openPerson("Ada Actor")))
        try await macDiscoveryWait("person target opened from search") {
            opened == [.person(id: "p1", name: "Ada Actor")]
        }
        #expect(search.query == "Ada")
        #expect(search.scope == .people)
        #expect(search.store.results?.people.map(\.id) == ["p1"])
        let requestsAfterOpen = log.count(path: "/api/v1/search")
        host.tearDown()

        let reopened = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacSearchView(
                    home: HomeStore(),
                    session: session,
                    search: search,
                    onOpen: { _ in }
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 920, height: 760)
        )
        defer { reopened.tearDown() }
        try await macDiscoveryWait("reopened search keeps settled query and person row") {
            let snapshot = reopened.accessibilitySnapshot()
            return snapshot.contains(strings.openPerson("Ada Actor"))
                && log.count(path: "/api/v1/search") == requestsAfterOpen
        }
        reopened.tearDown()

        let kidScopes = MacDiscoveryPolicy.searchScopes(for: .kid)
        let kidSearch = MacSearchState()
        kidSearch.query = "Ada"
        kidSearch.scope = .people
        kidSearch.restrictScopes(to: kidScopes)
        #expect(kidSearch.query == "Ada")
        #expect(kidSearch.scope == .all)
        #expect(kidSearch.store.results == nil)
        let kidOpened = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacSearchView(
                    home: HomeStore(),
                    session: session,
                    search: kidSearch,
                    allowedScopes: kidScopes,
                    canOpenPeople: false,
                    onOpen: { _ in
                        Issue.record("Kid search must not open people")
                    }
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 920, height: 760)
        )
        defer { kidOpened.tearDown() }
        try await macDiscoveryWait("kid search hides People scope and open action") {
            let snapshot = kidOpened.accessibilitySnapshot()
            return snapshot.contains(strings.search.noResultsTitle)
                && snapshot.contains(strings.search.noResultsMessage)
                && !snapshot.contains(strings.search.viewPeople)
                && !snapshot.contains(strings.openPerson("Ada Actor"))
                && !snapshot.contains(strings.search.people)
        }
    }

    @Test("shell full sidebar exposes discovery destinations and kid shell hides them")
    func shellNavigationRestrictions() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/home"):
                return .init(json: macDiscoveryHomeJSON)
            case ("GET", "/api/v1/genres"):
                return .init(json: macDiscoveryGenresJSON)
            case ("GET", "/api/v1/people"):
                return .init(json: macDiscoveryPeoplePageJSON(
                    [("p1", "Ada Actor", 5)],
                    total: 1
                ))
            case ("GET", "/api/v1/activity-feed"):
                return .init(json: #"{"items":[],"total":0}"#)
            default:
                return .init(status: 404, json: macDiscoveryNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let (fullStore, fullSession) = try macDiscoverySession(stub: stub)
        let theme = ThemeStore()
        let language = LanguageStore(deviceLanguage: "en")
        let fullHost = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacLibraryShell(session: fullSession)
                    .environment(theme)
                    .environment(language),
                sessionStore: fullStore
            ),
            size: CGSize(width: 1280, height: 900)
        )
        defer { fullHost.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macDiscoveryWait("full shell Home and discovery destinations") {
            let snapshot = fullHost.accessibilitySnapshot()
            return log.count(path: "/api/v1/home") == 1
                && snapshot.contains(strings.more.genres)
                && snapshot.contains(strings.more.people)
                && snapshot.contains(strings.more.activity)
        }
        try await fullHost.settle()
        #expect(fullHost.press(label: strings.more.genres))
        try await macDiscoveryWait("genres destination loads") {
            fullHost.accessibilitySnapshot().contains("Science Fiction, 2 titles")
                && log.count(path: "/api/v1/genres") == 1
        }
        try await fullHost.settle()
        #expect(fullHost.press(label: strings.more.people))
        try await macDiscoveryWait("people destination loads") {
            fullHost.accessibilitySnapshot().contains("Ada Actor, 5 credits")
                && log.count(path: "/api/v1/people") == 1
        }
        try await fullHost.settle()
        #expect(fullHost.press(label: strings.more.activity))
        try await macDiscoveryWait("activity destination loads") {
            fullHost.accessibilitySnapshot().contains(strings.activity.emptyTitle)
                && log.count(path: "/api/v1/activity-feed") == 1
        }
        fullHost.tearDown()

        let (kidStore, kidSession) = try macDiscoverySession(
            stub: stub,
            user: macDiscoveryKidUser
        )
        let kidHost = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacLibraryShell(session: kidSession)
                    .environment(theme)
                    .environment(language),
                sessionStore: kidStore
            ),
            size: CGSize(width: 1280, height: 900)
        )
        defer { kidHost.tearDown() }
        try await macDiscoveryWait("kid shell Home loaded") {
            kidHost.accessibilitySnapshot().contains(strings.tabs.home)
                && log.count(path: "/api/v1/home") >= 1
        }
        try await kidHost.settle()
        let kidSnapshot = kidHost.accessibilitySnapshot()
        #expect(!kidSnapshot.contains(strings.more.genres))
        #expect(!kidSnapshot.contains(strings.more.people))
        #expect(!kidSnapshot.contains(strings.more.activity))
        #expect(!kidSnapshot.contains(strings.libraryTypes.movie))

        let (grandparentStore, grandparentSession) = try macDiscoverySession(
            stub: stub,
            user: macDiscoveryGrandparentUser
        )
        let simpleHost = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacLibraryShell(session: grandparentSession)
                    .environment(theme)
                    .environment(language),
                sessionStore: grandparentStore
            ),
            size: CGSize(width: 1280, height: 900)
        )
        defer { simpleHost.tearDown() }
        try await macDiscoveryWait("simple shell Home loaded") {
            simpleHost.accessibilitySnapshot().contains(strings.tabs.home)
        }
        try await simpleHost.settle()
        let simpleSnapshot = simpleHost.accessibilitySnapshot()
        #expect(!simpleSnapshot.contains(strings.more.genres))
        #expect(!simpleSnapshot.contains(strings.more.people))
        #expect(!simpleSnapshot.contains(strings.more.activity))
    }

    @Test("discovery 401 routes session expiry and retired sessions make no requests")
    func discoverySessionFence() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            return .init(status: 401, json: macDiscoveryUnauthorizedJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let host = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacGenresView(session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }
        try await macDiscoveryWait("genres 401 expires the session") {
            sessionStore.currentSession == nil && sessionStore.notice != nil
        }
        #expect(log.count(path: "/api/v1/genres") == 1)
        host.tearDown()

        let retiredLog = MacDiscoveryRequestLog()
        let retiredStub = MacDiscoveryStubSession { request in
            retiredLog.append(request)
            return .init(json: macDiscoveryGenresJSON)
        }
        defer { await retiredStub.invalidate() }
        let (retiredStore, retiredSession) = try macDiscoverySession(stub: retiredStub)
        retiredStore.handleUnauthorized(for: retiredSession.client)
        #expect(retiredStore.currentSession == nil)
        let retiredHost = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacGenresView(session: retiredSession, refreshRevision: 0),
                sessionStore: retiredStore
            ),
            size: hostSize
        )
        defer { retiredHost.tearDown() }
        try await Task.sleep(for: .milliseconds(180))
        #expect(retiredLog.requests.isEmpty)
    }
}

// MARK: - Rendering

private func macDiscoveryAccentPixelCount(_ image: CGImage) -> Int {
    let rep = NSBitmapImageRep(cgImage: image)
    var count = 0
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                continue
            }
            if color.redComponent < 0.25,
               color.greenComponent > 0.55,
               color.blueComponent > 0.45,
               color.greenComponent - color.redComponent > 0.3 {
                count += 1
            }
        }
    }
    return count
}

@Suite("Mac discovery rendering", .serialized)
@MainActor
struct MacDiscoveryRenderingTests {
    private func client() throws -> MarinerClient {
        MarinerClient(baseURL: try #require(URL(string: macDiscoveryBaseURLString)))
    }

    private func themed<Content: View>(
        _ content: Content,
        locale: AppLocale,
        size: DynamicTypeSize,
        easyReading: Bool,
        width: CGFloat
    ) -> some View {
        content
            .environment(\.locale, locale.foundationLocale)
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, size)
            .modifier(MacEasyReadingModifier(enabled: easyReading))
            .marinerThemeContext(.marinerDark)
            .frame(width: width)
            .background(MarinerPalette.background)
    }

    @Test("genre card renders in English, Arabic RTL, Easy Reading and accessibility sizes")
    func genreCardRendering() throws {
        let mariner = try client()
        func render(
            locale: AppLocale,
            size: DynamicTypeSize = .large,
            easyReading: Bool = false
        ) throws -> CGImage {
            let genre = Genre(
                id: "g1",
                name: "Server Label",
                itemCount: 2,
                imageUrl: nil,
                key: "science_fiction"
            )
            let title = MacDiscoveryPolicy.genreName(
                genre,
                in: AppStrings.forLocale(locale)
            )
            let view = themed(
                MacGenreCard(genre: genre, title: title, client: mariner),
                locale: locale,
                size: size,
                easyReading: easyReading,
                width: 320
            )
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }
        let standard = try render(locale: .en)
        let arabic = try render(locale: .ar)
        let easy = try render(locale: .en, easyReading: true)
        let accessible = try render(locale: .en, size: .accessibility3)
        #expect(standard.width == 320)
        #expect(arabic.width == 320)
        #expect(standard.height > 140)
        #expect(arabic.height >= standard.height)
        #expect(easy.height >= standard.height)
        #expect(accessible.height > standard.height)
    }

    @Test("person cards and rows render in Arabic RTL, Easy Reading and accessibility sizes")
    func personRendering() throws {
        let mariner = try client()
        let person = Person(id: "p1", name: "Ada Actor", headshotUrl: nil, creditCount: 5)

        func renderGrid(
            locale: AppLocale,
            size: DynamicTypeSize = .large,
            easyReading: Bool = false
        ) throws -> CGImage {
            let view = themed(
                MacPersonGridCard(person: person, client: mariner),
                locale: locale,
                size: size,
                easyReading: easyReading,
                width: 220
            )
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }

        func renderRow(
            locale: AppLocale,
            size: DynamicTypeSize = .large,
            easyReading: Bool = false
        ) throws -> CGImage {
            let view = themed(
                MacPersonListRow(person: person, client: mariner),
                locale: locale,
                size: size,
                easyReading: easyReading,
                width: 460
            )
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }

        let grid = try renderGrid(locale: .en)
        let gridArabic = try renderGrid(locale: .ar)
        let gridEasy = try renderGrid(locale: .en, easyReading: true)
        let gridAccessible = try renderGrid(locale: .en, size: .accessibility3)
        #expect(grid.width == 220)
        #expect(gridArabic.height >= grid.height)
        #expect(gridEasy.height >= grid.height)
        #expect(gridAccessible.width == 220)
        #expect(gridAccessible.height > 0)
        #expect(gridAccessible.height != grid.height)

        let row = try renderRow(locale: .en)
        let rowArabic = try renderRow(locale: .ar)
        let rowEasy = try renderRow(locale: .en, easyReading: true)
        let rowAccessible = try renderRow(locale: .en, size: .accessibility3)
        #expect(row.width == 460)
        #expect(rowArabic.width == 460)
        #expect(row.height > 70)
        #expect(rowEasy.height >= row.height)
        #expect(rowAccessible.height >= row.height)
    }

    @Test("search person rows reuse the initials avatar fallback")
    func searchPersonRowInitialsFallback() throws {
        let mariner = try client()
        let withoutHeadshot = Person(
            id: "p1",
            name: "Ada Actor",
            headshotUrl: nil,
            creditCount: 5
        )
        let withHeadshot = Person(
            id: "p2",
            name: "Grace Director",
            headshotUrl: "/api/v1/people/p2/headshot",
            creditCount: 2
        )
        func accentCount(for person: Person) throws -> Int {
            let view = themed(
                MacLibraryPersonRow(person: person, client: mariner, onOpen: {}),
                locale: .en,
                size: .large,
                easyReading: false,
                width: 420
            )
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            return macDiscoveryAccentPixelCount(image)
        }
        let initialsPixels = try accentCount(for: withoutHeadshot)
        let placeholderPixels = try accentCount(for: withHeadshot)
        #expect(initialsPixels > 900)
        #expect(initialsPixels > placeholderPixels * 3)
    }
}


@Suite("Mac search people suggestion", .serialized)
@MainActor
struct MacSearchPeopleSuggestionTests {
    @Test("people scope hides media title suggestions while keeping person rows")
    func peopleScopeSuggestion() async throws {
        let response = #"{"items":[],"people":[{"id":"p1","name":"Ada Actor","headshot_url":null,"credit_count":5}],"suggestion":"Ada Actor","total":0,"offset":0,"limit":20}"#
        let stub = MacDiscoveryStubSession { request in
            if request.url?.path == "/api/v1/search" {
                return .init(json: response)
            }
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let strings = AppStrings.english
        let search = MacSearchState()
        search.query = "Ada"
        search.scope = .people
        let host = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacSearchView(
                    home: HomeStore(),
                    session: session,
                    search: search,
                    onOpen: { _ in }
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 920, height: 760)
        )
        defer { host.tearDown() }
        try await macDiscoveryWait("people search row") {
            host.accessibilitySnapshot().contains(strings.openPerson("Ada Actor"))
        }
        let snapshot = host.accessibilitySnapshot()
        #expect(!snapshot.contains(strings.suggestion("Ada Actor")))
        #expect(snapshot.contains(strings.openPerson("Ada Actor")))
    }
}

@Suite("Mac selection pill chip layout", .serialized)
@MainActor
struct MacPillChoiceChipLayoutTests {
    @Test("selected pill chip shows a checkmark and keeps a 44pt target")
    func selectedScopeChipGeometry() async throws {
        func host(selected: Bool) -> MacHostedAXHost<AnyView> {
            let chip = MacPillChoiceChip(title: "Movies", selected: selected, action: {})
                .environment(\.locale, Locale(identifier: "en"))
                .environment(\.layoutDirection, .leftToRight)
                .environment(\.dynamicTypeSize, .large)
                .marinerThemeContext(.marinerDark)
                .frame(width: 240, height: 100)
                .background(MarinerPalette.background)
            return MacHostedAXHost(root: AnyView(chip), size: CGSize(width: 240, height: 100))
        }
        let selectedHost = host(selected: true)
        defer { selectedHost.tearDown() }
        let plainHost = host(selected: false)
        defer { plainHost.tearDown() }
        try await macHostedAXWait("selected scope chip") {
            selectedHost.frame(label: "Movies") != nil
        }
        try await macHostedAXWait("unselected scope chip") {
            plainHost.frame(label: "Movies") != nil
        }
        try await selectedHost.settle()
        try await plainHost.settle()
        let selectedFrame = try #require(selectedHost.frame(label: "Movies"))
        let plainFrame = try #require(plainHost.frame(label: "Movies"))
        #expect(selectedFrame.height >= 44)
        #expect(plainFrame.height >= 44)
        #expect(selectedFrame.width > plainFrame.width + 6)
    }
}


// MARK: - G4 browse controls

private func macDiscoveryEntryPage(
    _ entries: [String],
    total: Int,
    nextCursor: String? = nil
) -> String {
    let cursor = nextCursor.map { "\"\($0)\"" } ?? "null"
    return #"{"items":[\#(entries.joined(separator: ","))],"total":\#(total),"offset":0,"limit":40,"next_cursor":\#(cursor)}"#
}

@Suite("Mac discovery browse controls", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDiscoveryBrowseControlTests {
    @Test("genre filter, compound sort, clear and paging preserve genre scope and fence retired sessions")
    func genreFilterSortPaging() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/browse" else {
                return .init(status: 404, json: macDiscoveryNotFoundJSON)
            }
            let body = MacDiscoveryRequest(request).bodyObject
            let cursor = body["cursor"] as? String
            let sorts = body["sorts"] as? [String] ?? []
            let hasFilter = body["filter"] != nil
            if cursor == "cursor-1" || cursor == "cursor-f" {
                return .init(json: macDiscoveryEntryPage(
                    [macDiscoveryShowEntryJSON],
                    total: 3
                ))
            }
            if hasFilter {
                if sorts.first == "year_desc" {
                    return .init(json: macDiscoveryEntryPage(
                        [macDiscoveryMovieEntryJSON],
                        total: 1
                    ))
                }
                return .init(json: macDiscoveryEntryPage(
                    [macDiscoveryMovieEntryJSON],
                    total: 3,
                    nextCursor: "cursor-f"
                ))
            }
            if sorts.first == "year_desc" {
                return .init(json: macDiscoveryEntryPage(
                    [macDiscoveryMovieEntryJSON],
                    total: 1
                ))
            }
            return .init(json: macDiscoveryEntryPage(
                [macDiscoveryMovieEntryJSON],
                total: 3,
                nextCursor: "cursor-1"
            ))
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let store = BrowseStore(scope: .genre(id: "g1"), sort: .titleAsc)
        let state = MacBrowseFilterSortState(defaultSort: .titleAsc)

        await store.load(client: session.client)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.hasMore)
        await store.loadMore(client: session.client)
        #expect(store.items.map(\.id) == ["m1", "s1"])

        var filterDraft = MacBrowseFilterDraft()
        let genreRootID = filterDraft.root.id
        let genreClauseID = filterDraft.addClause(toGroup: genreRootID, field: .title)
        let clauseID = try #require(genreClauseID)
        filterDraft.updateClause(id: clauseID) { $0.text = "Harbor" }
        state.applyFilter(
            filterDraft,
            to: store,
            client: session.client,
            sessionStore: sessionStore
        )
        try await macDiscoveryWait("genre filter reload") {
            log.count(path: "/api/v1/browse", method: "POST") == 3 && !store.isLoading
        }
        #expect(state.hasActiveFilter)
        #expect(state.appliedFilterCount == 1)
        #expect(store.items.map(\.id) == ["m1"])
        #expect(store.hasMore)

        await store.loadMore(client: session.client)
        #expect(store.items.map(\.id) == ["m1", "s1"])

        state.applySorts(
            [.yearDesc],
            to: store,
            client: session.client,
            sessionStore: sessionStore
        )
        try await macDiscoveryWait("genre compound sort reload") {
            log.count(path: "/api/v1/browse", method: "POST") == 5 && !store.isLoading
        }
        #expect(store.sorts == [.yearDesc])
        #expect(state.hasActiveFilter)
        #expect(store.items.map(\.id) == ["m1"])

        state.removeFilterChip(
            clauseID,
            store: store,
            client: session.client,
            sessionStore: sessionStore
        )
        try await macDiscoveryWait("genre chip removal reload") {
            log.count(path: "/api/v1/browse", method: "POST") == 6 && !store.isLoading
        }
        #expect(!state.hasActiveFilter)
        #expect(store.filterNode == nil)
        #expect(store.sorts == [.yearDesc])

        state.applySorts(
            [.titleAsc],
            to: store,
            client: session.client,
            sessionStore: sessionStore
        )
        try await macDiscoveryWait("genre sort reset reload") {
            log.count(path: "/api/v1/browse", method: "POST") == 7 && !store.isLoading
        }

        let requests = log.requests(path: "/api/v1/browse", method: "POST")
        #expect(requests.count == 7)
        for request in requests {
            let body = request.bodyObject
            let scope = try #require(body["scope"] as? [String: Any])
            #expect(scope["kind"] as? String == "genre")
            #expect(scope["id"] as? String == "g1")
        }
        #expect(requests[0].bodyObject["sorts"] as? [String] == ["title_asc"])
        #expect(requests[0].bodyObject["filter"] == nil)
        #expect(requests[0].bodyObject["cursor"] == nil)
        #expect(requests[1].bodyObject["cursor"] as? String == "cursor-1")

        let filterBody = requests[2].bodyObject
        #expect(filterBody["cursor"] == nil)
        #expect(filterBody["offset"] == nil)
        #expect(filterBody["sorts"] as? [String] == ["title_asc"])
        let filterNode = try #require(filterBody["filter"] as? [String: Any])
        #expect(filterNode["field"] as? String == "title")
        #expect(filterNode["operator"] as? String == "contains")

        let filteredMoreBody = requests[3].bodyObject
        #expect(filteredMoreBody["cursor"] as? String == "cursor-f")
        #expect((filteredMoreBody["filter"] as? [String: Any])?["field"] as? String == "title")
        #expect(filteredMoreBody["sorts"] as? [String] == ["title_asc"])

        let sortedBody = requests[4].bodyObject
        #expect(sortedBody["sorts"] as? [String] == ["year_desc"])
        #expect(sortedBody["cursor"] == nil)
        #expect(sortedBody["offset"] == nil)
        #expect((sortedBody["filter"] as? [String: Any])?["field"] as? String == "title")

        let clearedBody = requests[5].bodyObject
        #expect(clearedBody["filter"] == nil)
        #expect(clearedBody["sorts"] as? [String] == ["year_desc"])
        #expect(clearedBody["cursor"] == nil)

        let resetBody = requests[6].bodyObject
        #expect(resetBody["sorts"] as? [String] == ["title_asc"])
        #expect(resetBody["filter"] == nil)

        sessionStore.handleUnauthorized(for: session.client)
        #expect(sessionStore.currentSession == nil)
        state.applySorts(
            [.ratingDesc],
            to: store,
            client: session.client,
            sessionStore: sessionStore
        )
        state.clearFilter(
            store: store,
            client: session.client,
            sessionStore: sessionStore
        )
        try await Task.sleep(for: .milliseconds(120))
        #expect(log.count(path: "/api/v1/browse", method: "POST") == 7)
    }

    @Test("person credits preserve person scope through filter, sort, paging and clear")
    func personCreditFilterSortPaging() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            guard request.url?.path == "/api/v1/browse" else {
                return .init(status: 404, json: macDiscoveryNotFoundJSON)
            }
            let body = MacDiscoveryRequest(request).bodyObject
            let cursor = body["cursor"] as? String
            let hasFilter = body["filter"] != nil
            if cursor == "cursor-person" {
                return .init(json: macDiscoveryEntryPage(
                    [macDiscoveryShowEntryJSON],
                    total: 3
                ))
            }
            if hasFilter {
                return .init(json: macDiscoveryEntryPage(
                    [macDiscoveryMovieEntryJSON],
                    total: 2,
                    nextCursor: "cursor-person"
                ))
            }
            return .init(json: macDiscoveryEntryPage(
                [macDiscoveryMovieEntryJSON],
                total: 1
            ))
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let credits = BrowseStore(scope: .person(id: "p1"), sort: .titleAsc)
        let state = MacBrowseFilterSortState(defaultSort: .titleAsc)
        await credits.load(client: session.client)
        #expect(credits.items.map(\.id) == ["m1"])

        var draft = MacBrowseFilterDraft()
        let personRootID = draft.root.id
        let personClause = draft.addClause(toGroup: personRootID, field: .year)
        let clauseID = try #require(personClause)
        draft.updateClause(id: clauseID) {
            $0.text = "2024"
            $0.setOperator(.gte)
        }
        state.applyFilter(draft, to: credits, client: session.client, sessionStore: sessionStore)
        try await macDiscoveryWait("person filter reload") {
            log.count(path: "/api/v1/browse", method: "POST") == 2 && !credits.isLoading
        }
        #expect(credits.items.map(\.id) == ["m1"])
        #expect(credits.hasMore)
        await credits.loadMore(client: session.client)
        #expect(credits.items.map(\.id) == ["m1", "s1"])

        state.applySorts(
            [.ratingDesc, .titleAsc],
            to: credits,
            client: session.client,
            sessionStore: sessionStore
        )
        try await macDiscoveryWait("person compound sort reload") {
            log.count(path: "/api/v1/browse", method: "POST") == 4 && !credits.isLoading
        }

        state.clearFilter(
            store: credits,
            client: session.client,
            sessionStore: sessionStore
        )
        try await macDiscoveryWait("person clear filter reload") {
            log.count(path: "/api/v1/browse", method: "POST") == 5 && !credits.isLoading
        }
        #expect(credits.items.map(\.id) == ["m1"])

        let requests = log.requests(path: "/api/v1/browse", method: "POST")
        #expect(requests.count == 5)
        for request in requests {
            let body = request.bodyObject
            let scope = try #require(body["scope"] as? [String: Any])
            #expect(scope["kind"] as? String == "person")
            #expect(scope["id"] as? String == "p1")
        }
        #expect(requests[1].bodyObject["sorts"] as? [String] == ["title_asc"])
        let filterNode = try #require(requests[1].bodyObject["filter"] as? [String: Any])
        #expect(filterNode["field"] as? String == "year")
        #expect(filterNode["operator"] as? String == "gte")
        #expect(requests[2].bodyObject["cursor"] as? String == "cursor-person")
        #expect((requests[2].bodyObject["filter"] as? [String: Any])?["field"] as? String == "year")
        #expect(requests[3].bodyObject["sorts"] as? [String] == ["rating_desc", "title_asc"])
        #expect(requests[3].bodyObject["cursor"] == nil)
        #expect((requests[3].bodyObject["filter"] as? [String: Any])?["field"] as? String == "year")
        #expect(requests[4].bodyObject["sorts"] as? [String] == ["rating_desc", "title_asc"])
        #expect(requests[4].bodyObject["filter"] == nil)
        #expect(requests[4].bodyObject["cursor"] == nil)
    }

    @Test("genre and person credits expose native filter and sort sheets")
    func nativeSheetsForDiscoveryCredits() async throws {
        let log = MacDiscoveryRequestLog()
        let stub = MacDiscoveryStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/genres" {
                return .init(json: macDiscoveryGenresJSON)
            }
            if method == "GET", path == "/api/v1/people/p1" {
                return .init(json: macDiscoveryPersonJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(json: macDiscoveryEntryPage(
                    [macDiscoveryMovieEntryJSON],
                    total: 1
                ))
            }
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let strings = AppStrings.english

        let genreHost = MacDiscoveryHost(
            root: macDiscoveryRoot(
                NavigationStack {
                    MacGenreBrowseView(
                        genreId: "g1",
                        title: strings.genres.scienceFiction,
                        session: session,
                        refreshRevision: 0,
                        onOpen: { _ in }
                    )
                },
                sessionStore: sessionStore
            ),
            size: CGSize(width: 1000, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            addsToolbar: true
        )
        defer { genreHost.tearDown() }
        try await macDiscoveryWait("genre credits loaded") {
            genreHost.accessibilitySnapshot().contains("Dune: Part Two, 2024")
        }
        try await genreHost.settle()
        #expect(await macDiscoveryPress(genreHost, label: strings.browse.filters))
        try await macDiscoveryWait("genre filter sheet visible") {
            genreHost.snapshotAcrossWindows().contains(strings.collections.addRule)
        }
        #expect(
            await macDiscoveryPressInWindow(
                genreHost,
                label: strings.collections.cancel,
                marker: strings.collections.addRule
            )
        )
        try await macDiscoveryWait("genre filter sheet dismissed") {
            !genreHost.snapshotAcrossWindows().contains(strings.collections.addRule)
        }
        try await genreHost.settle()
        #expect(await macDiscoveryPress(genreHost, label: strings.browse.sortTitles))
        try await macDiscoveryWait("genre sort sheet visible") {
            genreHost.snapshotAcrossWindows().contains(strings.browse.addTiebreaker)
        }
        #expect(
            await macDiscoveryPressInWindow(
                genreHost,
                label: strings.collections.cancel,
                marker: strings.browse.addTiebreaker
            )
        )
        try await macDiscoveryWait("genre sort sheet dismissed") {
            !genreHost.snapshotAcrossWindows().contains(strings.browse.addTiebreaker)
        }
        genreHost.tearDown()

        let personHost = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacPersonDetailView(
                    personId: "p1",
                    name: "Ada Actor",
                    session: session,
                    refreshRevision: 0,
                    onOpen: { _ in }
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 1000, height: 800)
        )
        defer { personHost.tearDown() }
        try await macDiscoveryWait("person credits loaded") {
            personHost.accessibilitySnapshot().contains("Dune: Part Two, 2024")
        }
        try await personHost.settle()
        #expect(await macDiscoveryPress(personHost, label: strings.browse.filters))
        try await macDiscoveryWait("person filter sheet visible") {
            personHost.snapshotAcrossWindows().contains(strings.collections.addRule)
        }
        #expect(
            await macDiscoveryPressInWindow(
                personHost,
                label: strings.collections.cancel,
                marker: strings.collections.addRule
            )
        )
        try await macDiscoveryWait("person filter sheet dismissed") {
            !personHost.snapshotAcrossWindows().contains(strings.collections.addRule)
        }
        try await personHost.settle()
        #expect(await macDiscoveryPress(personHost, label: strings.browse.sortTitles))
        try await macDiscoveryWait("person sort sheet visible") {
            personHost.snapshotAcrossWindows().contains(strings.browse.addTiebreaker)
        }
        #expect(
            await macDiscoveryPressInWindow(
                personHost,
                label: strings.browse.addTiebreaker,
                marker: strings.browse.addTiebreaker
            )
        )
        #expect(
            await macDiscoveryPressInWindow(
                personHost,
                label: strings.browse.apply,
                marker: strings.browse.addTiebreaker
            )
        )
        try await macDiscoveryWait("person compound sort request") {
            log.requests(path: "/api/v1/browse", method: "POST").last?
                .bodyObject["sorts"] as? [String] == ["title_asc", "year_desc"]
                && !personHost.snapshotAcrossWindows().contains(strings.browse.addTiebreaker)
        }
        let personSort = try #require(
            log.requests(path: "/api/v1/browse", method: "POST").last
        )
        let personSortScope = try #require(personSort.bodyObject["scope"] as? [String: Any])
        #expect(personSortScope["kind"] as? String == "person")
        #expect(personSortScope["id"] as? String == "p1")
    }

    @Test("genre and person credit pages expire on browse 401 and retired sessions make no requests")
    func discoveryBrowseAuthFencing() async throws {
        let genreLog = MacDiscoveryRequestLog()
        let genreStub = MacDiscoveryStubSession { request in
            genreLog.append(request)
            return .init(status: 401, json: macDiscoveryUnauthorizedJSON)
        }
        defer { await genreStub.invalidate() }
        let (genreStore, genreSession) = try macDiscoverySession(stub: genreStub)
        let genreHost = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacGenreBrowseView(
                    genreId: "g1",
                    title: "Science Fiction",
                    session: genreSession,
                    refreshRevision: 0,
                    onOpen: { _ in }
                ),
                sessionStore: genreStore
            ),
            size: CGSize(width: 1000, height: 800)
        )
        defer { genreHost.tearDown() }
        try await macDiscoveryWait("genre browse 401 expires session") {
            genreStore.currentSession == nil && genreStore.notice != nil
        }
        #expect(genreLog.count(path: "/api/v1/browse") == 1)

        let personLog = MacDiscoveryRequestLog()
        let personStub = MacDiscoveryStubSession { request in
            personLog.append(request)
            if request.url?.path == "/api/v1/people/p1" {
                return .init(json: macDiscoveryPersonJSON)
            }
            if request.url?.path == "/api/v1/browse" {
                return .init(status: 401, json: macDiscoveryUnauthorizedJSON)
            }
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        defer { await personStub.invalidate() }
        let (personStore, personSession) = try macDiscoverySession(stub: personStub)
        let personHost = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacPersonDetailView(
                    personId: "p1",
                    name: "Ada Actor",
                    session: personSession,
                    refreshRevision: 0,
                    onOpen: { _ in }
                ),
                sessionStore: personStore
            ),
            size: CGSize(width: 1000, height: 800)
        )
        defer { personHost.tearDown() }
        try await macDiscoveryWait("person credits 401 expires session") {
            personStore.currentSession == nil && personStore.notice != nil
        }
        #expect(personLog.count(path: "/api/v1/browse") == 1)

        let retiredLog = MacDiscoveryRequestLog()
        let retiredStub = MacDiscoveryStubSession { request in
            retiredLog.append(request)
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        defer { await retiredStub.invalidate() }
        let (retiredStore, retiredSession) = try macDiscoverySession(stub: retiredStub)
        retiredStore.handleUnauthorized(for: retiredSession.client)
        #expect(retiredStore.currentSession == nil)
        let retiredGenre = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacGenreBrowseView(
                    genreId: "g1",
                    title: "Science Fiction",
                    session: retiredSession,
                    refreshRevision: 0,
                    onOpen: { _ in }
                ),
                sessionStore: retiredStore
            ),
            size: CGSize(width: 1000, height: 800)
        )
        defer { retiredGenre.tearDown() }
        let retiredPerson = MacDiscoveryHost(
            root: macDiscoveryRoot(
                MacPersonDetailView(
                    personId: "p1",
                    name: "Ada Actor",
                    session: retiredSession,
                    refreshRevision: 0,
                    onOpen: { _ in }
                ),
                sessionStore: retiredStore
            ),
            size: CGSize(width: 1000, height: 800)
        )
        defer { retiredPerson.tearDown() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(retiredLog.requests.isEmpty)
    }
}


@Suite("Mac search Easy Reading geometry", .serialized)
@MainActor
struct MacSearchEasyReadingGeometryTests {
    @Test("search sheet fits a 760pt Easy Reading host in both directions")
    func searchSheetEasyReadingGeometry() async throws {
        let stub = MacDiscoveryStubSession { request in
            if request.url?.path == "/api/v1/search" {
                return .init(json: macDiscoverySearchPeopleJSON)
            }
            return .init(status: 404, json: macDiscoveryNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDiscoverySession(stub: stub)
        let sheetSize = CGSize(width: 760, height: 600)
        for locale in [AppLocale.en, .ar] {
            let strings = AppStrings.forLocale(locale)
            let search = MacSearchState()
            search.query = "Ada"
            search.scope = .people
            let root = MacSearchView(
                home: HomeStore(),
                session: session,
                search: search,
                onOpen: { _ in }
            )
            .environment(sessionStore)
            .environment(\.locale, locale.foundationLocale)
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, .large)
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: true))
            .marinerThemeContext(.marinerDark)
            .frame(width: sheetSize.width, height: sheetSize.height)
            .background(MarinerPalette.background)
            let host = MacHostedAXHost(root: AnyView(root), size: sheetSize)
            defer { host.tearDown() }
            let personLabel = strings.openPerson("Ada Actor")
            try await macHostedAXWait("search controls \(locale.rawValue)") {
                host.frame(label: strings.common.close) != nil
                    && host.frame(label: strings.search.placeholder) != nil
                    && host.frame(label: strings.search.people) != nil
                    && host.frame(label: personLabel) != nil
            }
            try await host.settle()
            let window = try #require(host.windowFrame())
            #expect(abs(window.width - sheetSize.width) <= 1)
            #expect(abs(window.height - sheetSize.height) <= 1)
            let labels = [
                strings.common.close,
                strings.search.placeholder,
                strings.search.people,
                personLabel,
            ]
            for label in labels {
                let frame = try #require(host.frame(label: label))
                if label == strings.search.placeholder {
                    #expect(frame.width >= 300, "\(locale.rawValue) \(label) \(frame)")
                } else {
                    #expect(frame.width >= 44, "\(locale.rawValue) \(label) \(frame)")
                    #expect(frame.height >= 44, "\(locale.rawValue) \(label) \(frame)")
                }
                #expect(
                    frame.minX >= window.minX - 1 && frame.maxX <= window.maxX + 1,
                    "\(locale.rawValue) \(label) \(frame) window \(window)"
                )
                #expect(
                    frame.minY >= window.minY - 1 && frame.maxY <= window.maxY + 1,
                    "\(locale.rawValue) \(label) \(frame) window \(window)"
                )
            }
        }
    }
}
