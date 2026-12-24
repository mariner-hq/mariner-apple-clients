import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import MarinerKit
import Observation
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Local fixture transport

final class MacDetailURLProtocol: URLProtocol {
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

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            body: Data
        ) {
            self.status = status
            self.headers = headers
            self.body = body
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Response
    fileprivate static let tokenHeader = "X-Mariner-Mac-Detail-Stub"

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var boxes: [String: MacDetailHandlerBox] = [:]

        func register(_ box: MacDetailHandlerBox, for token: String) {
            lock.withLock { boxes[token] = box }
        }

        func box(for token: String?) -> MacDetailHandlerBox? {
            guard let token else { return nil }
            return lock.withLock { boxes[token] }
        }

        func unregister(_ token: String) {
            lock.withLock { boxes[token] = nil }
        }
    }

    private static let registry = Registry()

    fileprivate static func register(_ box: MacDetailHandlerBox, for token: String) {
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

private final class MacDetailHandlerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: MacDetailURLProtocol.Handler

    init(_ handler: @escaping MacDetailURLProtocol.Handler) {
        self.handler = handler
    }

    func set(_ handler: @escaping MacDetailURLProtocol.Handler) {
        lock.withLock { self.handler = handler }
    }

    func call(_ request: URLRequest) throws -> MacDetailURLProtocol.Response {
        let current = lock.withLock { handler }
        return try current(request)
    }
}

final class MacDetailStubSession: @unchecked Sendable {
    let session: URLSession
    private let token: String
    private let box: MacDetailHandlerBox

    init(handler: @escaping MacDetailURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let box = MacDetailHandlerBox(handler)
        self.box = box
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacDetailURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [MacDetailURLProtocol.tokenHeader: token]
        session = URLSession(configuration: configuration)
        MacDetailURLProtocol.register(box, for: token)
    }

    func setHandler(_ handler: @escaping MacDetailURLProtocol.Handler) {
        box.set(handler)
    }

    func invalidate() async {
        MacDetailURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacDetailURLProtocol.unregister(token)
    }
}

private func macDetailRequestBody(_ request: URLRequest) -> Data {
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

struct MacDetailRequest: Sendable {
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
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        self.query = query
        var fields = request.allHTTPHeaderFields ?? [:]
        fields = fields.filter {
            $0.key.caseInsensitiveCompare("X-Mariner-Mac-Detail-Stub") != .orderedSame
        }
        headers = fields
        body = macDetailRequestBody(request)
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

final class MacDetailRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MacDetailRequest] = []

    var requests: [MacDetailRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        let recorded = MacDetailRequest(request)
        lock.withLock { storage.append(recorded) }
    }

    func requests(path: String, method: String? = nil) -> [MacDetailRequest] {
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

// MARK: - Shared fixtures

let macDetailBaseURLString = "http://mariner.detail.test:7797"

private let macDetailUser = User(
    id: "u1",
    username: "viewer",
    displayName: "Viewer",
    isAdmin: false,
    profile: UserProfile(id: "p1", displayName: "Viewer", kind: "standard")
)

let macDetailTechnicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":3600,"created_at":1,"updated_at":2}}"#
let macDetailUnauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#
let macDetailNotFoundJSON = #"{"code":"not_found","message":"missing"}"#

func macDetailMovieJSON(
    _ id: String,
    title: String,
    year: Int = 2021,
    rating: String? = "PG-13",
    runtime: Int? = 116,
    missing: Int? = nil,
    favorited: Bool = false,
    overview: String? = "A quiet crossing.",
    position: Double? = nil,
    duration: Double? = nil
) -> String {
    var fields = [
        "\"id\":\"\(id)\"",
        "\"library_id\":\"movies\"",
        "\"title\":\"\(title)\"",
        "\"year\":\(year)",
        "\"favorited\":\(favorited)",
    ]
    if let rating { fields.append("\"content_rating\":\"\(rating)\"") }
    if let runtime { fields.append("\"runtime\":\(runtime)") }
    if let missing { fields.append("\"missing_since\":\(missing)") }
    if let overview { fields.append("\"overview\":\"\(overview)\"") }
    if let position { fields.append("\"position_seconds\":\(position)") }
    if let duration { fields.append("\"duration_seconds\":\(duration)") }
    return "{" + fields.joined(separator: ",") + "}"
}

func macDetailShowJSON(
    _ id: String,
    title: String,
    seasons: [(id: String, number: Int, name: String)]
) -> String {
    let seasonJSON = seasons.map { season in
        #"{"id":"\#(season.id)","show_id":"\#(id)","season_number":\#(season.number),"name":"\#(season.name)"}"#
    }.joined(separator: ",")
    return """
    {"show":{"id":"\(id)","library_id":"shows","title":"\(title)","year":2020,"content_rating":"TV-14","overview":"A harbor mystery.","favorited":false},"seasons":[\(seasonJSON)],"cast":[],"crew":[],"trailers":[],"companies":[],"genres":[{"id":"g1","name":"Drama","key":"drama"}]}
    """
}

func macDetailSeasonJSON(
    _ id: String,
    showTitle: String,
    number: Int = 1,
    name: String? = "Season One",
    overview: String? = "First season."
) -> String {
    var fields = [
        "\"id\":\"\(id)\"",
        "\"show_id\":\"s1\"",
        "\"season_number\":\(number)",
    ]
    if let name { fields.append("\"name\":\"\(name)\"") }
    if let overview { fields.append("\"overview\":\"\(overview)\"") }
    fields.append("\"year\":2020")
    let season = "{" + fields.joined(separator: ",") + "}"
    return """
    {"season":\(season),"show":{"id":"s1","title":"\(showTitle)"},"cast":[],"crew":[],"trailers":[],"genres":[{"id":"g1","name":"Drama","key":"drama"}]}
    """
}

func macDetailEpisodesPageJSON(
    offset: Int,
    limit: Int,
    total: Int,
    episodes: [String]
) -> String {
    let items = episodes.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":null}"#
}

let macDetailEmptyBrowsePageJSON = #"{"items":[],"total":0,"offset":0,"limit":24,"next_cursor":null}"#

func macDetailJSONObject(_ request: MacDetailRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
}

func macDetailJSONObject(_ request: URLRequest) -> [String: Any] {
    let data = macDetailRequestBody(request)
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

func macDetailSyntheticPNG(width: Int, height: Int, seed: Int) -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let info = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: info
    ) else { return Data() }
    let palettes: [(CGFloat, CGFloat, CGFloat)] = [
        (0.09, 0.55, 0.52),
        (0.72, 0.36, 0.16),
        (0.32, 0.26, 0.68),
        (0.20, 0.48, 0.30),
    ]
    let base = palettes[abs(seed) % palettes.count]
    context.setFillColor(red: base.0 * 0.35, green: base.1 * 0.35, blue: base.2 * 0.35, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: base.0, green: base.1, blue: base.2, alpha: 1)
    context.fill(CGRect(
        x: CGFloat(width) / 10,
        y: CGFloat(height) / 6,
        width: CGFloat(width) * 4 / 5,
        height: CGFloat(height) * 2 / 3
    ))
    context.setFillColor(red: 0.95, green: 0.82, blue: 0.35, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: CGFloat(width) / 12, height: CGFloat(height)))
    context.fill(CGRect(
        x: CGFloat(width) - CGFloat(width) / 12,
        y: 0,
        width: CGFloat(width) / 12,
        height: CGFloat(height)
    ))
    guard let image = context.makeImage() else { return Data() }
    guard let data = CFDataCreateMutable(nil, 0) else { return Data() }
    guard let destination = CGImageDestinationCreateWithData(
        data,
        "public.png" as CFString,
        1,
        nil
    ) else { return Data() }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return Data() }
    return data as Data
}

// MARK: - Offscreen hosted SwiftUI helpers

struct MacHostedAXSnapshot {
    let strings: [String]

    func contains(_ text: String) -> Bool {
        strings.contains { $0.contains(text) }
    }
}

private func macHostedAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macHostedAXCollectStrings(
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
        if let text = macHostedAXAttribute(element, attribute) as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                strings.append(trimmed)
            }
        }
    }
    if let children = macHostedAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macHostedAXCollectStrings(child, depth: depth + 1, into: &strings)
        }
    }
}

private func macHostedAXFind(
    _ element: AXUIElement,
    label: String,
    role: String? = nil,
    identifier: String? = nil,
    depth: Int = 0
) -> AXUIElement? {
    guard depth < 18 else { return nil }
    let attributes = [
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
    ]
    if (role == nil || (macHostedAXAttribute(element, kAXRoleAttribute) as? String) == role),
       (identifier == nil || (macHostedAXAttribute(element, kAXIdentifierAttribute) as? String) == identifier) {
        for attribute in attributes {
            if let text = macHostedAXAttribute(element, attribute) as? String,
               text.trimmingCharacters(in: .whitespacesAndNewlines) == label {
                return element
            }
        }
    }
    if let children = macHostedAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macHostedAXFind(
                child, label: label, role: role, identifier: identifier, depth: depth + 1
            ) {
                return found
            }
        }
    }
    return nil
}

private func macHostedAXFindContaining(
    _ element: AXUIElement,
    text: String,
    depth: Int = 0
) -> AXUIElement? {
    guard depth < 18 else { return nil }
    let attributes = [
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
    ]
    for attribute in attributes {
        if let value = macHostedAXAttribute(element, attribute) as? String,
           value.contains(text) {
            return element
        }
    }
    if let children = macHostedAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macHostedAXFindContaining(child, text: text, depth: depth + 1) {
                return found
            }
        }
    }
    return nil
}

private func macDetailAXCollectValues(
    _ element: AXUIElement,
    containing text: String,
    depth: Int = 0,
    into values: inout [String]
) {
    guard depth < 18 else { return }
    let labelAttributes = [kAXTitleAttribute, kAXDescriptionAttribute]
    let matchesLabel = labelAttributes.contains { attribute in
        guard let value = macHostedAXAttribute(element, attribute) as? String else { return false }
        return value.contains(text)
    }
    if matchesLabel,
       let value = macHostedAXAttribute(element, kAXValueAttribute) as? String,
       !value.isEmpty {
        values.append(value)
    }
    if let children = macHostedAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macDetailAXCollectValues(
                child,
                containing: text,
                depth: depth + 1,
                into: &values
            )
        }
    }
}

private func macHostedAXFrame(_ element: AXUIElement) -> CGRect? {
    guard let positionValue = macHostedAXAttribute(element, kAXPositionAttribute),
          let sizeValue = macHostedAXAttribute(element, kAXSizeAttribute)
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: point, size: size)
}

private enum MacHostedAXWaitError: Error, CustomStringConvertible {
    case unmet(String)

    var description: String {
        switch self {
        case let .unmet(description): "Timed out waiting for \(description)"
        }
    }
}

@MainActor
func macHostedAXWait(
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
    throw MacHostedAXWaitError.unmet(description)
}

@MainActor
final class MacHostedAXHost<Content: View> {
    private let window: NSWindow
    private let hosting: NSHostingView<Content>
    private let identifier: String

    init(root: Content, size: CGSize) {
        let identifier = "MarinerMacHosted-\(UUID().uuidString)"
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

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(120))
        layout()
    }

    private func applicationWindows() -> [AXUIElement] {
        let application = AXUIElementCreateApplication(getpid())
        return (macHostedAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    private func applicationWindow() -> AXUIElement? {
        for window in applicationWindows() {
            let windowIdentifier = macHostedAXAttribute(window, kAXIdentifierAttribute) as? String
            let windowTitle = macHostedAXAttribute(window, kAXTitleAttribute) as? String
            if windowIdentifier == identifier || windowTitle == identifier {
                return window
            }
        }
        return nil
    }

    func accessibilitySnapshot() -> MacHostedAXSnapshot {
        guard let window = applicationWindow() else {
            return MacHostedAXSnapshot(strings: [])
        }
        var strings: [String] = []
        macHostedAXCollectStrings(window, into: &strings)
        return MacHostedAXSnapshot(strings: strings)
    }

    /// Snapshot across the host window and any attached sheet or alert
    /// windows owned by the app under test.
    func allWindowsSnapshot() -> MacHostedAXSnapshot {
        var strings: [String] = []
        for window in applicationWindows() {
            macHostedAXCollectStrings(window, into: &strings)
        }
        return MacHostedAXSnapshot(strings: strings)
    }

    func windowFrame() -> CGRect? {
        guard let window = applicationWindow() else { return nil }
        return macHostedAXFrame(window)
    }

    func frame(label: String, role: String? = nil, identifier: String? = nil) -> CGRect? {
        guard let window = applicationWindow(),
              let element = macHostedAXFind(window, label: label, role: role, identifier: identifier)
        else { return nil }
        return macHostedAXFrame(element)
    }

    func value(label: String, identifier: String) -> String? {
        guard let window = applicationWindow(),
              let element = macHostedAXFind(window, label: label, identifier: identifier)
        else { return nil }
        return macHostedAXAttribute(element, kAXValueAttribute) as? String
    }

    func frame(containing text: String) -> CGRect? {
        guard let window = applicationWindow(),
              let element = macHostedAXFindContaining(window, text: text)
        else { return nil }
        return macHostedAXFrame(element)
    }

    func press(label: String, identifier: String? = nil, requireEnabled: Bool = false) -> Bool {
        guard let window = applicationWindow(),
              let element = macHostedAXFind(window, label: label, identifier: identifier)
        else { return false }
        if requireEnabled, macHostedAXAttribute(element, kAXEnabledAttribute) as? Bool != true {
            return false
        }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    /// Press an accessible control in the host window or any attached sheet
    /// or alert window.
    func pressInAnyWindow(label: String, requireEnabled: Bool = false) -> Bool {
        for window in applicationWindows() {
            guard let element = macHostedAXFind(window, label: label) else { continue }
            if requireEnabled,
               macHostedAXAttribute(element, kAXEnabledAttribute) as? Bool != true {
                return false
            }
            return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }
        return false
    }

    func values(containing text: String) -> [String] {
        guard let window = applicationWindow() else { return [] }
        var values: [String] = []
        macDetailAXCollectValues(window, containing: text, into: &values)
        return values
    }

    func bitmap() throws -> MacPartyBitmap {
        layout()
        hosting.displayIfNeeded()
        let representation = try #require(
            hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        )
        hosting.cacheDisplay(in: hosting.bounds, to: representation)
        let png = try #require(representation.representation(using: .png, properties: [:]))
        var colors = Set<UInt32>()
        let stepX = max(1, representation.pixelsWide / 64)
        let stepY = max(1, representation.pixelsHigh / 64)
        var y = 0
        while y < representation.pixelsHigh {
            var x = 0
            while x < representation.pixelsWide {
                if let color = representation.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                    let red = UInt32(max(0, min(255, color.redComponent * 255)))
                    let green = UInt32(max(0, min(255, color.greenComponent * 255)))
                    let blue = UInt32(max(0, min(255, color.blueComponent * 255)))
                    colors.insert((red << 16) | (green << 8) | blue)
                }
                x += stepX
            }
            y += stepY
        }
        return MacPartyBitmap(
            pixelWidth: representation.pixelsWide,
            pixelHeight: representation.pixelsHigh,
            png: png,
            distinctColors: colors.count
        )
    }

    func tearDown() {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

// MARK: - Session and hosted view helpers

@MainActor
func macDetailSession(
    stub: MacDetailStubSession,
    user: User = macDetailUser
) throws -> (SessionStore, SessionStore.Session) {
    let baseURL = try #require(URL(string: macDetailBaseURLString))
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
        userAgent: "MacDetailTests/1.0"
    )
    let active = try #require(store.currentSession)
    return (store, active)
}

@MainActor
func macDetailRoot<Content: View>(
    _ content: Content,
    sessionStore: SessionStore,
    locale: AppLocale = .en,
    play: (@MainActor @Sendable (MediaItem) -> Void)? = nil,
    playOnline: (@MainActor @Sendable (MediaItem) -> Void)? = nil,
    playOffline: (@MainActor @Sendable (String, String) -> Void)? = nil,
    download: (@MainActor @Sendable (MediaItem) -> Void)? = nil,
    loader: MacArtworkLoader? = nil
) -> some View {
    content
        .environment(sessionStore)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .environment(\.macPlay, play)
        .environment(\.macPlayOnline, playOnline)
        .environment(\.macPlayOffline, playOffline)
        .environment(\.macDownload, download)
        .environment(\.macArtworkLoader, loader)
        .marinerThemeContext(.marinerDark)
}

@MainActor
@Observable
final class MacDetailPathModel {
    var path: [MacMediaTarget]

    init(path: [MacMediaTarget]) {
        self.path = path
    }
}

struct MacDetailTestRoutes: View {
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Bindable var pathModel: MacDetailPathModel

    var body: some View {
        NavigationStack(path: $pathModel.path) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    case let .genre(_, name):
                        Text(name)
                    case let .person(_, name):
                        Text(name)
                    }
                }
        }
    }
}

final class MacDetailLocked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        storage = value
    }

    func get() -> Value {
        lock.withLock { storage }
    }

    func set(_ value: Value) {
        lock.withLock { storage = value }
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.withLock { body(&storage) }
    }
}

@Suite("Mac detail fixture support")
struct MacDetailFixtureSupportTests {
    @Test("shared detail fixtures encode deterministic synthetic payloads")
    func fixtureEncoding() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let movie = try decoder.decode(
            MediaItem.self,
            from: Data(macDetailMovieJSON("m1", title: "Arrival").utf8)
        )
        #expect(movie.id == "m1")
        #expect(movie.displayTitle == "Arrival")
        let show = try decoder.decode(
            ShowDetail.self,
            from: Data(macDetailShowJSON("s1", title: "Harbor Lights", seasons: []).utf8)
        )
        #expect(show.show.id == "s1")
        #expect(show.show.displayTitle == "Harbor Lights")
    }
}
