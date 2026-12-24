import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Isolated URLProtocol fixture transport

private final class MacSmokeURLProtocol: URLProtocol {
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
    private static let tokenHeader = "X-Mariner-Mac-Smoke-Stub"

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
        guard let token = request.value(forHTTPHeaderField: Self.tokenHeader),
              let handler = Self.registry.handler(for: token)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let stub = try handler(request)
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

private struct MacSmokeRequest: Sendable {
    let method: String
    let url: URL?
    let headers: [String: String]
    let body: Data

    init(_ request: URLRequest) {
        method = request.httpMethod ?? "GET"
        url = request.url
        var fields = request.allHTTPHeaderFields ?? [:]
        fields = fields.filter {
            $0.key.caseInsensitiveCompare("X-Mariner-Mac-Smoke-Stub") != .orderedSame
        }
        headers = fields
        body = macSmokeRequestBody(request)
    }

    var path: String { url?.path ?? "" }
    var host: String? { url?.host }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

private final class MacSmokeStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping MacSmokeURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacSmokeURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["X-Mariner-Mac-Smoke-Stub": token]
        session = URLSession(configuration: configuration)
        MacSmokeURLProtocol.register(handler, for: token)
    }

    func invalidate() async {
        MacSmokeURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacSmokeURLProtocol.unregister(token)
    }
}

private final class MacSmokeRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MacSmokeRequest] = []

    var requests: [MacSmokeRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        let recorded = MacSmokeRequest(request)
        lock.withLock { storage.append(recorded) }
    }

    func requests(path: String, method: String? = nil) -> [MacSmokeRequest] {
        lock.withLock {
            storage.filter { request in
                guard request.path == path else { return false }
                if let method {
                    return request.method == method
                }
                return true
            }
        }
    }

    func count(path: String, method: String? = nil) -> Int {
        requests(path: path, method: method).count
    }

    func first(path: String, method: String? = nil) -> MacSmokeRequest? {
        requests(path: path, method: method).first
    }
}

private func macSmokeRequestBody(_ request: URLRequest) -> Data {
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

// MARK: - Synthetic server fixtures

private let macSmokeBaseURLString = "http://mariner.smoke.test:7797"

private struct MacSmokeUser: Sendable {
    let id: String
    let username: String
    let displayName: String
    let profileID: String
    let kind: String

    var user: User {
        User(
            id: id,
            username: username,
            displayName: displayName,
            isAdmin: false,
            profile: UserProfile(id: profileID, displayName: displayName, kind: kind)
        )
    }

    var json: String {
        """
        {"id":"\(id)","username":"\(username)","display_name":"\(displayName)","is_admin":false,"profile":{"id":"\(profileID)","display_name":"\(displayName)","kind":"\(kind)"}}
        """
    }
}

private struct MacSmokeFixture: Sendable {
    let profileLanguage: String
    let meUser: MacSmokeUser
    let loginUser: MacSmokeUser
    let loginToken: String
    let loginDeviceToken: String

    init(
        profileLanguage: String = "en",
        meUser: MacSmokeUser,
        loginUser: MacSmokeUser,
        loginToken: String = "smoke-restored-token",
        loginDeviceToken: String = "smoke-restored-device"
    ) {
        self.profileLanguage = profileLanguage
        self.meUser = meUser
        self.loginUser = loginUser
        self.loginToken = loginToken
        self.loginDeviceToken = loginDeviceToken
    }
}

private let macSmokeRestoredUser = MacSmokeUser(
    id: "u1",
    username: "ada",
    displayName: "Ada",
    profileID: "p1",
    kind: "standard"
)

private let macSmokeRefreshedUser = MacSmokeUser(
    id: "u1",
    username: "ada",
    displayName: "Ada Lovelace",
    profileID: "p1",
    kind: "standard"
)

private let macSmokeLoginUser = MacSmokeUser(
    id: "u2",
    username: "grace",
    displayName: "Grace Hopper",
    profileID: "p2",
    kind: "standard"
)

private let macSmokePreferencesJSON = """
{"preferences":[{"key":"onboarding.tour_completed","value":true,"source":"profile","kind":"bool","section":"onboarding","options":[],"hidden":true,"min":null,"max":null}]}
"""

private let macSmokePopulatedHomeJSON = """
{
  "libraries": [
    {"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},
    {"id":"shows","name":"Shows","type":"tv","path":"/media/tv","scan_status":"idle","item_count":1}
  ],
  "featured": [
    {"kind":"movie","item":{"id":"featured","library_id":"movies","title":"Beacon","year":2019,"favorited":true}},
    {"kind":"tv","show":{"id":"harbor","library_id":"shows","title":"Harbor Lights","year":2020},"episode_count":6}
  ],
  "continue_watching": [
    {"id":"voyage","library_id":"movies","title":"The Long Voyage","year":2021,"overview":"A quiet crossing.","position_seconds":1500,"duration_seconds":3600,"content_rating":"PG-13","runtime":120,"favorited":false}
  ],
  "up_next": [
    {"id":"ep-2","library_id":"shows","title":"Episode 2","episode_number":2,"season_number":1,"show_title":"Harbor Lights","favorited":false}
  ],
  "favorites": [
    {"id":"favorite","library_id":"movies","title":"Beacon","year":2019,"favorited":true}
  ],
  "recently_added": [
    {"library":{"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},"recently_added":[
      {"kind":"movie","item":{"id":"beacon","library_id":"movies","title":"Beacon","year":2019,"favorited":true}}
    ]}
  ]
}
"""

private func macSmokeThemeBootScript() -> String {
    """
    (function(){var t={"schema":1,"id":"harbor","name":"Harbor","tokens":{"background":"#123456","color-scheme":"dark"},"layout":{"nav":"top","navSet":"full","targets":"standard","density":"comfortable","content":"wide","hero":"cinema","cards":"poster","motion":"full","chrome":"glass","focus":"subtle","typeScale":"standard"},"capabilities":{"showRatingText":true}};var r=document.documentElement;window.__MARINER_THEME_ENGINE__=true;window.__MARINER_THEME__=t;})();
    """
}

private func macSmokeLocaleBootScript(profileLanguage: String) -> String {
    """
    window.__MARINER_LOCALE__={"serverDefault":"en","acceptLanguage":"en","profileLanguage":"\(profileLanguage)"};
    """
}

private func macSmokeHandler(
    log: MacSmokeRequestLog,
    fixture: MacSmokeFixture
) -> MacSmokeURLProtocol.Handler {
    { request in
        log.append(request)
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        switch (method, path) {
        case ("GET", "/api/v1/auth/me"):
            return .init(json: fixture.meUser.json)
        case ("GET", "/api/v1/theme/boot.js"):
            return .init(
                headers: ["Content-Type": "application/javascript"],
                json: macSmokeThemeBootScript()
            )
        case ("GET", "/api/v1/locale/boot.js"):
            return .init(
                headers: ["Content-Type": "application/javascript"],
                json: macSmokeLocaleBootScript(profileLanguage: fixture.profileLanguage)
            )
        case ("GET", "/api/v1/home"):
            return .init(json: macSmokePopulatedHomeJSON)
        case ("GET", "/api/v1/parties"):
            return .init(json: "[]")
        case ("GET", "/api/v1/me/preferences"):
            return .init(json: macSmokePreferencesJSON)
        case ("POST", "/api/v1/auth/login"):
            let body = """
            {"token":"\(fixture.loginToken)","user":\(fixture.loginUser.json)}
            """
            return .init(
                headers: [
                    "Content-Type": "application/json",
                    "Set-Cookie": "mariner_device=\(fixture.loginDeviceToken); Path=/",
                ],
                json: body
            )
        case ("POST", "/api/v1/auth/logout"):
            return .init(status: 204)
        default:
            return .init(
                status: 404,
                json: #"{"code":"not_found","message":"Smoke fixture has no route"}"#
            )
        }
    }
}

// MARK: - Hosted SwiftUI layout and rendering helpers

@MainActor
private func macSmokeModel(
    persistence: InMemorySessionPersistence,
    stub: MacSmokeStubSession,
    deviceLanguage: String
) -> MacAppModel {
    let store = MacSyntheticSessionFactory.makeStore(
        persistence: persistence,
        session: stub.session,
        userAgent: "MarinerMacSmoke/1.0"
    )
    return MacAppModel(
        session: store,
        theme: ThemeStore(),
        language: LanguageStore(deviceLanguage: deviceLanguage)
    )
}

private final class MacSmokeLiveLanguage: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String

    init(_ initial: String) {
        value = initial
    }

    var current: String {
        lock.withLock { value }
    }

    func set(_ next: String) {
        lock.withLock { value = next }
    }
}

private func macSmokeLiveHandler(
    log: MacSmokeRequestLog,
    language: MacSmokeLiveLanguage
) -> MacSmokeURLProtocol.Handler {
    { request in
        log.append(request)
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        switch (method, path) {
        case ("GET", "/api/v1/auth/me"):
            return .init(json: macSmokeRefreshedUser.json)
        case ("GET", "/api/v1/theme/boot.js"):
            return .init(
                headers: ["Content-Type": "application/javascript"],
                json: macSmokeThemeBootScript()
            )
        case ("GET", "/api/v1/locale/boot.js"):
            return .init(
                headers: ["Content-Type": "application/javascript"],
                json: macSmokeLocaleBootScript(profileLanguage: language.current)
            )
        case ("GET", "/api/v1/home"):
            return .init(json: macSmokePopulatedHomeJSON)
        case ("GET", "/api/v1/parties"):
            return .init(json: "[]")
        case ("GET", "/api/v1/me/preferences"):
            return .init(json: macSmokePreferencesJSON)
        case ("PUT", "/api/v1/me/preferences/interface.language"):
            let object = try? JSONSerialization.jsonObject(
                with: macSmokeRequestBody(request)
            ) as? [String: Any]
            let value = object?["value"] as? String ?? ""
            language.set(value)
            let applied = #"{"key":"interface.language","value":"\#(value)","source":"profile","applied":true}"#
            return .init(json: applied)
        default:
            return .init(
                status: 404,
                json: #"{"code":"not_found","message":"Live fixture has no route"}"#
            )
        }
    }
}

/// Mirrors the production scene chrome while observing the live language store
/// so tests can switch locale and layout direction without recreating the host.
private struct MacSmokeLiveRootView: View {
    let model: MacAppModel
    let easyReading: Bool
    let viewerEventConfiguration: MacViewerEventConfiguration

    var body: some View {
        let resolution = model.language.current
        MacRootView(viewerEventConfiguration: viewerEventConfiguration)
            .environment(model.session)
            .environment(model.theme)
            .environment(model.language)
            .environment(\.scenePhase, .active)
            .tint(MarinerPalette.accent)
            .environment(
                \.layoutDirection,
                resolution.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.locale, Locale(identifier: resolution.locale.rawValue))
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: easyReading))
            .marinerThemeContext(model.theme.current)
            .preferredColorScheme(model.theme.current.colorScheme == "light" ? .light : .dark)
            .frame(minWidth: MacWindowMetrics.minWidth, minHeight: MacWindowMetrics.minHeight)
    }
}

@MainActor
private func macSmokeRootView(
    model: MacAppModel,
    easyReading: Bool,
    direction: LayoutDirection,
    locale: Locale
) -> some View {
    MacRootView(viewerEventConfiguration: macSmokeQuietViewerConfiguration())
        .environment(model.session)
        .environment(model.theme)
        .environment(model.language)
        .environment(\.scenePhase, .active)
        .tint(MarinerPalette.accent)
        .environment(\.layoutDirection, direction)
        .environment(\.locale, locale)
        .modifier(MacTypeScaleModifier())
        .modifier(MacEasyReadingModifier(enabled: easyReading))
        .marinerThemeContext(model.theme.current)
        .preferredColorScheme(model.theme.current.colorScheme == "light" ? .light : .dark)
        .frame(minWidth: MacWindowMetrics.minWidth, minHeight: MacWindowMetrics.minHeight)
}

@MainActor
private func macSmokeShellView(
    model: MacAppModel,
    session: SessionStore.Session,
    easyReading: Bool,
    direction: LayoutDirection,
    locale: Locale
) -> some View {
    MacLibraryShell(
        session: session,
        viewerEventConfiguration: macSmokeQuietViewerConfiguration()
    )
        .environment(model.session)
        .environment(model.theme)
        .environment(model.language)
        .environment(\.scenePhase, .active)
        .tint(MarinerPalette.accent)
        .environment(\.layoutDirection, direction)
        .environment(\.locale, locale)
        .modifier(MacTypeScaleModifier())
        .modifier(MacEasyReadingModifier(enabled: easyReading))
        .marinerThemeContext(
            model.theme.current,
            showsRatingText: model.theme.shouldShowRatingText(
                profileKind: session.user.profile.kind,
                snapshot: model.theme.current
            )
        )
        .preferredColorScheme(model.theme.current.colorScheme == "light" ? .light : .dark)
        .frame(minWidth: MacWindowMetrics.minWidth, minHeight: MacWindowMetrics.minHeight)
}

@MainActor
private final class MacSmokeIdleViewerSource: ViewerEventSource {
    func stream() -> AsyncThrowingStream<ViewerStreamMessage, Error> {
        AsyncThrowingStream { _ in }
    }
}

@MainActor
private func macSmokeQuietViewerConfiguration() -> MacViewerEventConfiguration {
    MacViewerEventConfiguration(source: MacSmokeIdleViewerSource())
}

@MainActor
private struct MacSmokeLiveHarness {
    let host: MacSmokeHost
    let model: MacAppModel
    let active: SessionStore.Session
    let stub: MacSmokeStubSession
    let log: MacSmokeRequestLog
}

@MainActor
private func macSmokeMakeLiveHarness(
    size: CGSize,
    easyReading: Bool,
    sidebarScrollerMode: MacSmokeSidebarScrollerMode
) async throws -> MacSmokeLiveHarness {
    let baseURL = try #require(URL(string: macSmokeBaseURLString))
    let log = MacSmokeRequestLog()
    let languageState = MacSmokeLiveLanguage("en")
    let stub = MacSmokeStubSession(
        handler: macSmokeLiveHandler(log: log, language: languageState)
    )
    let persistence = InMemorySessionPersistence(
        initial: PersistedSession(
            serverURL: baseURL,
            token: "smoke-restored-token",
            deviceToken: "smoke-restored-device",
            user: macSmokeRestoredUser.user
        )
    )
    let model = macSmokeModel(persistence: persistence, stub: stub, deviceLanguage: "en")
    let active = try #require(model.session.currentSession)
    let host = MacSmokeHost(
        root: MacSmokeLiveRootView(
            model: model,
            easyReading: easyReading,
            viewerEventConfiguration: macSmokeQuietViewerConfiguration()
        ),
        size: size,
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        addsToolbar: true,
        sidebarScrollerMode: sidebarScrollerMode
    )
    host.layout()
    return MacSmokeLiveHarness(
        host: host,
        model: model,
        active: active,
        stub: stub,
        log: log
    )
}

@MainActor
private func macSmokeLiveRootReady(
    _ harness: MacSmokeLiveHarness,
    strings: AppStrings
) -> Bool {
    harness.log.count(path: "/api/v1/auth/me") == 1
        && harness.log.count(path: "/api/v1/theme/boot.js") == 1
        && harness.log.count(path: "/api/v1/locale/boot.js") == 1
        && harness.log.count(path: "/api/v1/home") == 1
        && harness.log.count(path: "/api/v1/parties") == 1
        && harness.log.count(path: "/api/v1/me/preferences") == 1
        && harness.model.theme.isBootSettled
        && harness.model.session.currentSession?.user.effectiveDisplayName == "Ada Lovelace"
        && harness.host.accessibilitySnapshot().contains(strings.welcome("Ada Lovelace"))
}

private struct MacSmokeBitmap: Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    let png: Data
    let distinctColors: Int
}

private struct MacSmokeScenarioResult {
    let bitmap: MacSmokeBitmap
    let frameSize: CGSize
    let isRTL: Bool
}

private struct MacSmokeAccessibilitySnapshot {
    let strings: [String]

    func contains(_ text: String) -> Bool {
        strings.contains { $0.contains(text) }
    }
}

private struct MacSmokeAccessibilityNode {
    let role: String
    let identifier: String
    let title: String
    let description: String
    let value: String
    let frame: CGRect
}

private func macSmokeAXString(_ element: AXUIElement, _ attribute: String) -> String {
    guard let value = macSmokeAXAttribute(element, attribute) else { return "" }
    if let string = value as? String {
        return string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let number = value as? NSNumber {
        return number.stringValue
    }
    return ""
}

private func macSmokeAXFrame(_ element: AXUIElement) -> CGRect? {
    guard let positionValue = macSmokeAXAttribute(element, kAXPositionAttribute),
          let sizeValue = macSmokeAXAttribute(element, kAXSizeAttribute)
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: point, size: size)
}

private func macSmokeAXCollectNodes(
    _ element: AXUIElement,
    depth: Int = 0,
    into nodes: inout [MacSmokeAccessibilityNode]
) {
    guard depth < 24 else { return }
    let rawValue = macSmokeAXString(element, kAXValueAttribute)
    let value = rawValue.isEmpty
        ? macSmokeAXString(element, kAXValueDescriptionAttribute)
        : rawValue
    let node = MacSmokeAccessibilityNode(
        role: macSmokeAXString(element, kAXRoleAttribute),
        identifier: macSmokeAXString(element, kAXIdentifierAttribute),
        title: macSmokeAXString(element, kAXTitleAttribute),
        description: macSmokeAXString(element, kAXDescriptionAttribute),
        value: value,
        frame: macSmokeAXFrame(element) ?? .zero
    )
    nodes.append(node)
    if let children = macSmokeAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macSmokeAXCollectNodes(child, depth: depth + 1, into: &nodes)
        }
    }
}

@MainActor
private func macSmokeAccessibilityNodes(identifier: String) -> [MacSmokeAccessibilityNode] {
    guard let window = macSmokeAXWindow(identifier: identifier) else { return [] }
    var nodes: [MacSmokeAccessibilityNode] = []
    macSmokeAXCollectNodes(window, into: &nodes)
    return nodes
}

@MainActor
private func macSmokeAXWindow(identifier: String) -> AXUIElement? {
    let application = AXUIElementCreateApplication(getpid())
    guard let windows = macSmokeAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]
    else { return nil }
    for window in windows {
        let windowIdentifier = macSmokeAXString(window, kAXIdentifierAttribute)
        let windowTitle = macSmokeAXString(window, kAXTitleAttribute)
        guard windowIdentifier == identifier || windowTitle == identifier else { continue }
        return window
    }
    return nil
}

private func macSmokeAXPress(_ element: AXUIElement, label: String, depth: Int = 0) -> Bool {
    guard depth < 24 else { return false }
    let labels = [
        macSmokeAXString(element, kAXTitleAttribute),
        macSmokeAXString(element, kAXDescriptionAttribute),
        macSmokeAXString(element, kAXValueAttribute),
        macSmokeAXString(element, kAXIdentifierAttribute),
    ]
    var actions: CFArray?
    let hasPress = AXUIElementCopyActionNames(element, &actions) == .success
        && ((actions as? [String]) ?? []).contains(kAXPressAction as String)
    if labels.contains(label), hasPress,
       AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
        return true
    }
    if let children = macSmokeAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children where macSmokeAXPress(child, label: label, depth: depth + 1) {
            return true
        }
    }
    return false
}

private func macSmokeAXPerformAction(
    _ element: AXUIElement,
    identifier: String,
    action: String,
    depth: Int = 0
) -> Bool {
    guard depth < 24 else { return false }
    if macSmokeAXString(element, kAXIdentifierAttribute) == identifier {
        return AXUIElementPerformAction(element, action as CFString) == .success
    }
    if let children = macSmokeAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children where macSmokeAXPerformAction(
            child,
            identifier: identifier,
            action: action,
            depth: depth + 1
        ) {
            return true
        }
    }
    return false
}

private func macSmokeAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macSmokeAXCollectStrings(
    _ element: AXUIElement,
    depth: Int = 0,
    into strings: inout [String]
) {
    guard depth < 16 else { return }
    let attributes = [
        kAXIdentifierAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
        kAXPlaceholderValueAttribute,
        kAXHelpAttribute,
    ]
    for attribute in attributes {
        if let text = macSmokeAXAttribute(element, attribute) as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                strings.append(trimmed)
            }
        }
    }
    if let children = macSmokeAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macSmokeAXCollectStrings(child, depth: depth + 1, into: &strings)
        }
    }
}

@MainActor
private func macSmokeAccessibilitySnapshot(identifier: String) -> MacSmokeAccessibilitySnapshot {
    let application = AXUIElementCreateApplication(getpid())
    guard let windows = macSmokeAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]
    else {
        return MacSmokeAccessibilitySnapshot(strings: [])
    }
    for window in windows {
        let windowIdentifier = macSmokeAXAttribute(window, kAXIdentifierAttribute) as? String
        let windowTitle = macSmokeAXAttribute(window, kAXTitleAttribute) as? String
        guard windowIdentifier == identifier || windowTitle == identifier else { continue }
        var strings: [String] = []
        macSmokeAXCollectStrings(window, into: &strings)
        return MacSmokeAccessibilitySnapshot(strings: strings)
    }
    return MacSmokeAccessibilitySnapshot(strings: [])
}

private enum MacSmokeSidebarScrollerMode {
    case overlay
    case legacy

    var style: NSScroller.Style {
        switch self {
        case .overlay:
            return .overlay
        case .legacy:
            return .legacy
        }
    }
}

/// Offscreen hosted test window. AppKit constrains titled windows to the
/// visible display frame when they are ordered in; keep the requested frame so
/// fixture geometry does not depend on the host machine's screen size.
@MainActor
private final class MacSmokeTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Offscreen, alpha-zero hosting window ordered far outside the display so
/// SwiftUI materializes its accessibility tree. Tests inspect that tree and
/// render only the hosted view into a bitmap; they never capture the desktop
/// or touch the app's real stores.
@MainActor
private final class MacSmokeHost {
    private let window: NSWindow
    private let hosting: NSView
    private let identifier: String
    private let sidebarScrollerMode: MacSmokeSidebarScrollerMode?

    init<Content: View>(
        root: Content,
        size: CGSize,
        styleMask: NSWindow.StyleMask = [.borderless],
        addsToolbar: Bool = false,
        sidebarScrollerMode: MacSmokeSidebarScrollerMode? = nil
    ) {
        let identifier = "MarinerMacSmoke-\(UUID().uuidString)"
        let hosting = NSHostingView(rootView: root)
        if styleMask.contains(.titled) {
            hosting.sizingOptions = [.minSize]
        }
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = MacSmokeTestWindow(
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
            let toolbar = NSToolbar(identifier: "MarinerMacSmokeToolbar")
            window.toolbar = toolbar
            window.toolbarStyle = .unified
        }
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        self.hosting = hosting
        self.window = window
        self.identifier = identifier
        self.sidebarScrollerMode = sidebarScrollerMode
        window.orderFrontRegardless()
        layout()
    }

    var frameSize: CGSize { hosting.frame.size }
    var fittingSize: CGSize { hosting.fittingSize }

    func accessibilitySnapshot() -> MacSmokeAccessibilitySnapshot {
        macSmokeAccessibilitySnapshot(identifier: identifier)
    }

    func accessibilityNodes() -> [MacSmokeAccessibilityNode] {
        macSmokeAccessibilityNodes(identifier: identifier)
    }

    @discardableResult
    func press(label: String) -> Bool {
        guard let window = macSmokeAXWindow(identifier: identifier) else { return false }
        return macSmokeAXPress(window, label: label)
    }

    @discardableResult
    func perform(action: String, onIdentifier identifier: String) -> Bool {
        guard let window = macSmokeAXWindow(identifier: self.identifier) else { return false }
        return macSmokeAXPerformAction(window, identifier: identifier, action: action)
    }

    private func sidebarScrollerViews(
        in view: NSView,
        into found: inout [NSScrollView]
    ) {
        if let scrollView = view as? NSScrollView {
            let frame = scrollView.convert(scrollView.bounds, to: hosting)
            let atWindowEdge = frame.minX <= 1 || frame.maxX >= hosting.bounds.width - 1
            let sidebarWidths = (MacLibraryLayout.sidebarMinimumWidth - 1)...(MacLibraryLayout.sidebarMaximumWidth + 1)
            if frame.width > 0,
               frame.height > 0,
               sidebarWidths.contains(frame.width),
               atWindowEdge {
                found.append(scrollView)
            }
        }
        for subview in view.subviews {
            sidebarScrollerViews(in: subview, into: &found)
        }
    }

    func sidebarScrollerMetrics() -> [MacSmokeSidebarScrollerMetrics] {
        var scrollViews: [NSScrollView] = []
        sidebarScrollerViews(in: hosting, into: &scrollViews)
        return scrollViews.map { scrollView in
            let vertical = scrollView.verticalScroller
            let verticalWidth = vertical?.frame.width ?? 0
            let verticalFrame = vertical?.frame ?? .zero
            let verticalVisible = scrollView.hasVerticalScroller
                && vertical.map {
                    !$0.isHidden && verticalFrame.width > 0 && verticalFrame.height > 0
                } == true
            let gutter = scrollView.scrollerStyle == .legacy && verticalVisible
                ? verticalWidth
                : 0
            return MacSmokeSidebarScrollerMetrics(
                style: scrollView.scrollerStyle,
                hasVerticalScroller: scrollView.hasVerticalScroller,
                verticalVisible: verticalVisible,
                verticalWidth: verticalWidth,
                verticalControlSize: vertical?.controlSize,
                gutter: gutter,
                reservedGutter: scrollView.bounds.width - scrollView.contentView.frame.width
            )
        }
    }

    func sidebarScrollerDiagnostics() -> String {
        var scrollViews: [NSScrollView] = []
        sidebarScrollerViews(in: hosting, into: &scrollViews)
        let metrics = sidebarScrollerMetrics()
        let details = scrollViews.enumerated().map { index, scrollView in
            let frame = scrollView.convert(scrollView.bounds, to: hosting)
            let vertical = scrollView.verticalScroller
            let verticalFrame = vertical.map { String(describing: $0.frame) } ?? "nil"
            return "sidebar[\(index)] frame=\(frame) rawFrame=\(scrollView.frame) bounds=\(scrollView.bounds) metrics=\(metrics) style=\(scrollView.scrollerStyle.rawValue) hasVertical=\(scrollView.hasVerticalScroller) autohide=\(scrollView.autohidesScrollers) content=\(scrollView.contentView.frame) document=\(String(describing: scrollView.documentView?.frame)) vertical=\(String(describing: vertical != nil)) verticalHidden=\(String(describing: vertical?.isHidden)) verticalStyle=\(String(describing: vertical?.scrollerStyle.rawValue)) verticalControl=\(String(describing: vertical?.controlSize.rawValue)) verticalFrame=\(verticalFrame)"
        }
        return "preferredStyle=\(NSScroller.preferredScrollerStyle.rawValue) legacyWidth=\(macSmokeLegacyScrollerGutter) \(details.joined(separator: " | "))"
    }

    /// Applies only the narrow edge-anchored sidebar scroll view in explicit
    /// overlay or legacy modes; detail and control scroll views stay untouched.
    @discardableResult
    private func applySidebarScrollerStyle() -> Bool {
        guard let sidebarScrollerMode else { return false }
        var scrollViews: [NSScrollView] = []
        sidebarScrollerViews(in: hosting, into: &scrollViews)
        var changed = false
        for scrollView in scrollViews {
            if scrollView.scrollerStyle != sidebarScrollerMode.style {
                scrollView.scrollerStyle = sidebarScrollerMode.style
                changed = true
            }
            // Legacy mode must exercise a real visible scroll bar and its
            // reserved gutter, not just a style flag on a scrollerless view.
            if sidebarScrollerMode == .legacy, !scrollView.hasVerticalScroller {
                scrollView.hasVerticalScroller = true
                changed = true
            }
        }
        return changed
    }

    private func layoutHosting() {
        applySidebarScrollerStyle()
        for _ in 0..<2 {
            hosting.layoutSubtreeIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            if !applySidebarScrollerStyle() {
                break
            }
        }
    }

    func layout() {
        layoutHosting()
    }

    func layoutWindow() {
        applySidebarScrollerStyle()
        window.updateConstraintsIfNeeded()
        window.layoutIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        if applySidebarScrollerStyle() {
            layoutHosting()
        }
    }

    func bitmap() throws -> MacSmokeBitmap {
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
        return MacSmokeBitmap(
            pixelWidth: representation.pixelsWide,
            pixelHeight: representation.pixelsHigh,
            png: png,
            distinctColors: colors.count
        )
    }

    func tearDown() {
        window.close()
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

private enum MacSmokeTimeout: Error, CustomStringConvertible {
    case unmet(String)

    var description: String {
        switch self {
        case let .unmet(description):
            "Timed out waiting for \(description)"
        }
    }
}

@MainActor
private func macSmokeWait(
    _ description: String,
    timeout: Duration = .seconds(4),
    _ condition: @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    if condition() { return }
    throw MacSmokeTimeout.unmet(description)
}

@MainActor
private func macSmokeSettle(_ host: MacSmokeHost) async throws {
    try await Task.sleep(for: .milliseconds(140))
    host.layout()
}

private func macSmokeAssertAuthenticated(
    _ request: MacSmokeRequest,
    baseURL: URL,
    token: String,
    deviceToken: String? = nil
) {
    #expect(request.host == baseURL.host)
    #expect(request.header("Authorization") == "Bearer \(token)")
    if let deviceToken {
        #expect(request.header("X-Mariner-Device") == deviceToken)
    }
}

private func macSmokeAssertRendered(_ bitmap: MacSmokeBitmap, size: CGSize) {
    #expect(bitmap.pixelWidth >= Int(size.width))
    #expect(bitmap.pixelHeight >= Int(size.height))
    #expect(!bitmap.png.isEmpty)
    #expect(bitmap.distinctColors >= 16)
}

private struct MacSmokeSidebarScrollerMetrics: CustomStringConvertible {
    let style: NSScroller.Style
    let hasVerticalScroller: Bool
    let verticalVisible: Bool
    let verticalWidth: CGFloat
    let verticalControlSize: NSControl.ControlSize?
    let gutter: CGFloat
    let reservedGutter: CGFloat

    var description: String {
        "style=\(style.rawValue) hasVertical=\(hasVerticalScroller) verticalVisible=\(verticalVisible) verticalWidth=\(verticalWidth) control=\(String(describing: verticalControlSize?.rawValue)) gutter=\(gutter) reserved=\(reservedGutter)"
    }
}

@MainActor
private var macSmokeLegacyScrollerGutter: CGFloat {
    NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
}

@MainActor
private func macSmokeAssertSidebarScrollerState(
    _ host: MacSmokeHost,
    expectedStyle: NSScroller.Style,
    expectedVerticalVisible: Bool,
    expectedGutter: CGFloat,
    context: String
) {
    let metrics = host.sidebarScrollerMetrics()
    #expect(metrics.count == 1, "\(context) sidebar scroller count metrics=\(metrics) \(host.sidebarScrollerDiagnostics())")
    guard let metric = metrics.first else { return }
    #expect(metric.style == expectedStyle, "\(context) sidebar scroller style \(metric.description) \(host.sidebarScrollerDiagnostics())")
    #expect(metric.hasVerticalScroller == expectedVerticalVisible, "\(context) sidebar vertical scroller presence \(metric.description) \(host.sidebarScrollerDiagnostics())")
    #expect(metric.verticalVisible == expectedVerticalVisible, "\(context) sidebar vertical scroller visibility \(metric.description) \(host.sidebarScrollerDiagnostics())")
    #expect(metric.gutter == expectedGutter, "\(context) sidebar scroller gutter \(metric.description) \(host.sidebarScrollerDiagnostics())")
    #expect(abs(metric.reservedGutter - expectedGutter) <= 1, "\(context) sidebar reserved gutter \(metric.description) \(host.sidebarScrollerDiagnostics())")
    if expectedVerticalVisible {
        #expect(metric.verticalWidth > 0, "\(context) sidebar visible scroller width \(metric.description)")
        if let controlSize = metric.verticalControlSize {
            let measured = NSScroller.scrollerWidth(for: controlSize, scrollerStyle: expectedStyle)
            #expect(metric.verticalWidth == measured, "\(context) sidebar scroller width matches AppKit \(metric.description) measured=\(measured)")
        }
    }
}

private func macSmokeAssertPopulatedHomeAccessibility(
    _ snapshot: MacSmokeAccessibilitySnapshot,
    displayName: String,
    username: String,
    strings: AppStrings,
    context: String
) {
    #expect(snapshot.contains(strings.welcome(displayName)), "\(context): welcome masthead")
    #expect(snapshot.contains(strings.tabs.home), "\(context): Home destination")
    #expect(snapshot.contains(strings.libraries.title), "\(context): Libraries destination")
    #expect(snapshot.contains(strings.libraryTypes.movie), "\(context): Movies destination")
    #expect(snapshot.contains(strings.libraryTypes.tv), "\(context): TV destination")
    #expect(snapshot.contains(strings.favorites.title), "\(context): Favorites destination")
    #expect(snapshot.contains(strings.tabs.account), "\(context): Account destination")
    #expect(snapshot.contains("@\(username)"), "\(context): account username")
    #expect(snapshot.contains(strings.home.continueWatching), "\(context): spotlight label")
    #expect(snapshot.contains(strings.home.featured), "\(context): Featured heading")
    #expect(snapshot.contains(strings.home.myFavorites), "\(context): favorites heading")
    #expect(snapshot.contains(strings.home.upNext), "\(context): Up next heading")
    #expect(snapshot.contains("The Long Voyage"), "\(context): spotlight title")
    #expect(snapshot.contains(strings.openDetails("The Long Voyage")), "\(context): spotlight details")
    #expect(snapshot.contains("Beacon"), "\(context): featured and favorite title")
    #expect(snapshot.contains("Harbor Lights"), "\(context): show title")
    #expect(snapshot.contains("Episode 2"), "\(context): up next title")
    #expect(!snapshot.contains(strings.home.couldNotLoad), "\(context): Home must not show an error")
}

@MainActor
private func macSmokeRunRootScenario(
    name: String,
    size: CGSize,
    locale: AppLocale,
    easyReading: Bool
) async throws -> MacSmokeScenarioResult {
    let baseURL = try #require(URL(string: macSmokeBaseURLString))
    let log = MacSmokeRequestLog()
    let fixture = MacSmokeFixture(
        profileLanguage: locale.rawValue,
        meUser: macSmokeRefreshedUser,
        loginUser: macSmokeLoginUser
    )
    let stub = MacSmokeStubSession(handler: macSmokeHandler(log: log, fixture: fixture))
    defer { await stub.invalidate() }
    let persistence = InMemorySessionPersistence(
        initial: PersistedSession(
            serverURL: baseURL,
            token: "smoke-restored-token",
            deviceToken: "smoke-restored-device",
            user: macSmokeRestoredUser.user
        )
    )
    let model = macSmokeModel(persistence: persistence, stub: stub, deviceLanguage: "en")
    let direction: LayoutDirection = locale.direction == .rtl ? .rightToLeft : .leftToRight
    let host = MacSmokeHost(
        root: macSmokeRootView(
            model: model,
            easyReading: easyReading,
            direction: direction,
            locale: locale.foundationLocale
        ),
        size: size
    )
    defer { host.tearDown() }
    host.layout()

    try await macSmokeWait("\(name) root requests and stores") {
        log.count(path: "/api/v1/auth/me") == 1
            && log.count(path: "/api/v1/theme/boot.js") == 1
            && log.count(path: "/api/v1/locale/boot.js") == 1
            && log.count(path: "/api/v1/home") == 1
            && log.count(path: "/api/v1/parties") == 1
            && log.count(path: "/api/v1/me/preferences") == 1
            && model.theme.isBootSettled
            && model.theme.resolvedTheme?.id == "harbor"
            && model.language.current.locale == locale
            && model.session.currentSession?.user.effectiveDisplayName == "Ada Lovelace"
    }
    try await macSmokeSettle(host)

    #expect(host.frameSize == size, "\(name)")
    #expect(host.fittingSize.width > 0 && host.fittingSize.height > 0, "\(name)")
    #expect(log.requests.count == 6, "\(name) unexpected requests: \(log.requests.map(\.path))")
    let allowedPaths = Set([
        "/api/v1/auth/me",
        "/api/v1/theme/boot.js",
        "/api/v1/locale/boot.js",
        "/api/v1/home",
        "/api/v1/parties",
        "/api/v1/me/preferences",
    ])
    for request in log.requests {
        #expect(allowedPaths.contains(request.path), "\(name)")
        macSmokeAssertAuthenticated(
            request,
            baseURL: baseURL,
            token: "smoke-restored-token",
            deviceToken: ["/api/v1/auth/me", "/api/v1/home", "/api/v1/parties", "/api/v1/me/preferences"].contains(request.path)
                ? "smoke-restored-device"
                : nil
        )
    }
    let isRTL = model.language.current.direction == .rtl
    #expect(isRTL == (locale == .ar), "\(name)")
    #expect(persistence.load()?.user.effectiveDisplayName == "Ada Lovelace", "\(name)")

    let strings = AppStrings.forLocale(locale)
    try await macSmokeWait("\(name) rendered accessibility") {
        host.accessibilitySnapshot().contains(strings.welcome("Ada Lovelace"))
    }
    macSmokeAssertPopulatedHomeAccessibility(
        host.accessibilitySnapshot(),
        displayName: "Ada Lovelace",
        username: "ada",
        strings: strings,
        context: name
    )

    let bitmap = try host.bitmap()
    macSmokeAssertRendered(bitmap, size: size)
    return MacSmokeScenarioResult(bitmap: bitmap, frameSize: host.frameSize, isRTL: isRTL)
}

@MainActor
private func macSmokeRunShellScenario(
    name: String,
    size: CGSize,
    locale: AppLocale,
    easyReading: Bool
) async throws -> MacSmokeScenarioResult {
    let baseURL = try #require(URL(string: macSmokeBaseURLString))
    let log = MacSmokeRequestLog()
    let fixture = MacSmokeFixture(
        profileLanguage: locale.rawValue,
        meUser: macSmokeRefreshedUser,
        loginUser: macSmokeLoginUser
    )
    let stub = MacSmokeStubSession(handler: macSmokeHandler(log: log, fixture: fixture))
    defer { await stub.invalidate() }
    let persistence = InMemorySessionPersistence(
        initial: PersistedSession(
            serverURL: baseURL,
            token: "smoke-restored-token",
            deviceToken: "smoke-restored-device",
            user: macSmokeRestoredUser.user
        )
    )
    let model = macSmokeModel(persistence: persistence, stub: stub, deviceLanguage: "en")
    let active = try #require(model.session.currentSession)

    await model.theme.load(client: active.client)
    await model.language.load(client: active.client)
    #expect(model.theme.resolvedTheme?.id == "harbor")
    #expect(model.language.current.locale == locale)

    let direction: LayoutDirection = locale.direction == .rtl ? .rightToLeft : .leftToRight
    let host = MacSmokeHost(
        root: macSmokeShellView(
            model: model,
            session: active,
            easyReading: easyReading,
            direction: direction,
            locale: locale.foundationLocale
        ),
        size: size
    )
    defer { host.tearDown() }
    host.layout()

    try await macSmokeWait("\(name) shell Home request") {
        log.count(path: "/api/v1/home") == 1
            && log.count(path: "/api/v1/parties") == 1
            && log.count(path: "/api/v1/me/preferences") == 1
    }
    try await macSmokeSettle(host)

    #expect(host.frameSize == size, "\(name)")
    #expect(host.fittingSize.width > 0 && host.fittingSize.height > 0, "\(name)")
    #expect(log.requests.count == 5, "\(name) unexpected requests: \(log.requests.map(\.path))")
    for request in log.requests {
        macSmokeAssertAuthenticated(
            request,
            baseURL: baseURL,
            token: "smoke-restored-token",
            deviceToken: ["/api/v1/home", "/api/v1/parties", "/api/v1/me/preferences"].contains(request.path)
                ? "smoke-restored-device"
                : nil
        )
    }
    #expect(
        log.count(path: "/api/v1/theme/boot.js") == 1
            && log.count(path: "/api/v1/locale/boot.js") == 1
            && log.count(path: "/api/v1/home") == 1
            && log.count(path: "/api/v1/parties") == 1
            && log.count(path: "/api/v1/me/preferences") == 1,
        "\(name)"
    )
    let strings = AppStrings.forLocale(locale)
    let displayName = active.user.effectiveDisplayName
    try await macSmokeWait("\(name) rendered accessibility") {
        host.accessibilitySnapshot().contains(strings.welcome(displayName))
    }
    macSmokeAssertPopulatedHomeAccessibility(
        host.accessibilitySnapshot(),
        displayName: displayName,
        username: active.user.username,
        strings: strings,
        context: name
    )

    let bitmap = try host.bitmap()
    macSmokeAssertRendered(bitmap, size: size)
    return MacSmokeScenarioResult(
        bitmap: bitmap,
        frameSize: host.frameSize,
        isRTL: model.language.current.direction == .rtl
    )
}

@MainActor
private func macSmokeAssertSidebarSplit(
    host: MacSmokeHost,
    strings: AppStrings,
    locale: AppLocale,
    displayName: String,
    expectedWindowWidth: CGFloat,
    sidebarWidth: CGFloat = MacLibraryLayout.sidebarIdealWidth,
    scrollerGutter: CGFloat = 0,
    layoutScale: CGFloat = 1
) {
    let nodes = host.accessibilityNodes()
    let window = nodes.first { $0.role == "AXWindow" }
    let home = nodes.first { $0.role == "AXButton" && $0.description == strings.tabs.home }
    let welcome = nodes.first {
        $0.role == "AXHeading" && $0.description.contains(displayName)
    }
    let divider = nodes.first { $0.identifier == "macLibrarySidebarDivider" }
    let account = nodes.first {
        $0.role == "AXButton"
            && $0.description.contains(strings.tabs.account)
            && $0.description.contains(displayName)
    }
    let toggleTitle = strings.tabs.hideSidebar
    let toggle = nodes.first {
        $0.role == "AXButton" && $0.description == toggleTitle
    }
    #expect(window != nil, "\(locale.rawValue) window")
    #expect(home != nil, "\(locale.rawValue) Home destination")
    #expect(welcome != nil, "\(locale.rawValue) detail heading")
    #expect(divider != nil, "\(locale.rawValue) accessible divider")
    #expect(account != nil, "\(locale.rawValue) account footer label")
    #expect(toggle != nil, "\(locale.rawValue) toolbar sidebar toggle")
    guard let window, let home, let welcome, let divider, let toggle else { return }

    let diagnostics = host.sidebarScrollerDiagnostics()
    let scaledSidebarWidth = sidebarWidth * layoutScale
    let expectedRowWidth = (sidebarWidth - 20 - scrollerGutter) * layoutScale
    #expect(abs(window.frame.width - expectedWindowWidth) <= 1, "\(locale.rawValue) window width \(window.frame) expected \(expectedWindowWidth) \(diagnostics)")
    #expect(
        abs(home.frame.width - expectedRowWidth) <= 1,
        "\(locale.rawValue) sidebar row width follows sidebar width home=\(home.frame) sidebarWidth=\(sidebarWidth) gutter=\(scrollerGutter) layoutScale=\(layoutScale) \(diagnostics)"
    )
    let isRTL = locale.direction == .rtl
    if isRTL {
        #expect(home.frame.midX > window.frame.midX, "\(locale.rawValue) sidebar on trailing edge")
        #expect(home.frame.maxX <= window.frame.maxX, "\(locale.rawValue) sidebar within window")
        #expect(home.frame.minX >= window.frame.minX, "\(locale.rawValue) sidebar within window")
        #expect(
            welcome.frame.maxX <= home.frame.minX,
            "\(locale.rawValue) detail sits to the visual left of the sidebar"
        )
        #expect(
            abs(divider.frame.maxX - (window.frame.maxX - scaledSidebarWidth)) <= 1,
            "\(locale.rawValue) divider hugs the sidebar trailing edge divider=\(divider.frame) window=\(window.frame) sidebarWidth=\(sidebarWidth) layoutScale=\(layoutScale) \(diagnostics)"
        )
        #expect(
            nodes.contains { $0.role == "AXButton" && $0.description == strings.libraries.title },
            "\(locale.rawValue) localized Libraries label"
        )
        #expect(
            nodes.contains { $0.role == "AXButton" && $0.description == strings.libraryTypes.movie },
            "\(locale.rawValue) localized Movies label"
        )
        #expect(
            !nodes.contains { $0.role == "AXButton" && $0.description == "Home" },
            "\(locale.rawValue) stale English Home label"
        )
    } else {
        #expect(home.frame.midX < window.frame.midX, "\(locale.rawValue) sidebar on leading edge")
        #expect(home.frame.minX >= window.frame.minX, "\(locale.rawValue) sidebar within window")
        #expect(home.frame.maxX <= window.frame.midX, "\(locale.rawValue) sidebar within window")
        #expect(
            welcome.frame.minX >= home.frame.maxX,
            "\(locale.rawValue) detail sits to the visual right of the sidebar"
        )
        #expect(
            abs(divider.frame.minX - (window.frame.minX + scaledSidebarWidth)) <= 1,
            "\(locale.rawValue) divider hugs the sidebar leading edge divider=\(divider.frame) window=\(window.frame) sidebarWidth=\(sidebarWidth) layoutScale=\(layoutScale) \(diagnostics)"
        )
    }
    #expect(
        divider.description == strings.tabs.sidebarWidth,
        "\(locale.rawValue) divider accessibility label"
    )
    #expect(
        divider.value == "\(Int(sidebarWidth.rounded()))",
        "\(locale.rawValue) divider accessibility value"
    )
    #expect(toggle.description == toggleTitle, "\(locale.rawValue) toggle accessibility label")
    #expect(account?.value == "@ada", "\(locale.rawValue) account footer value")
}

// MARK: - Integration smoke suite

@Suite("Mac shell integration smoke", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacShellSmokeTests {
    private let desktop = CGSize(width: 1280, height: 820)
    private let minimum = CGSize(width: 760, height: 520)

    @Test("restored session validates once and renders authenticated populated Home")
    func restoredSessionPopulatedHome() async throws {
        let baseURL = try #require(URL(string: macSmokeBaseURLString))
        let log = MacSmokeRequestLog()
        let fixture = MacSmokeFixture(
            meUser: macSmokeRefreshedUser,
            loginUser: macSmokeLoginUser
        )
        let stub = MacSmokeStubSession(handler: macSmokeHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let persistence = InMemorySessionPersistence(
            initial: PersistedSession(
                serverURL: baseURL,
                token: "smoke-restored-token",
                deviceToken: "smoke-restored-device",
                user: macSmokeRestoredUser.user
            )
        )
        let model = macSmokeModel(persistence: persistence, stub: stub, deviceLanguage: "en")
        let host = MacSmokeHost(
            root: macSmokeRootView(
                model: model,
                easyReading: false,
                direction: .leftToRight,
                locale: Locale(identifier: "en")
            ),
            size: desktop
        )
        defer { host.tearDown() }
        host.layout()

        try await macSmokeWait("restored root populated Home") {
            log.count(path: "/api/v1/auth/me") == 1
                && log.count(path: "/api/v1/theme/boot.js") == 1
                && log.count(path: "/api/v1/locale/boot.js") == 1
                && log.count(path: "/api/v1/home") == 1
                && log.count(path: "/api/v1/parties") == 1
                && log.count(path: "/api/v1/me/preferences") == 1
                && model.theme.isBootSettled
                && model.theme.resolvedTheme?.id == "harbor"
                && model.language.current.locale == .en
                && model.session.currentSession?.user.effectiveDisplayName == "Ada Lovelace"
        }
        try await macSmokeSettle(host)

        #expect(log.requests.count == 6)
        #expect(log.count(path: "/api/v1/auth/me") == 1)
        #expect(log.count(path: "/api/v1/theme/boot.js") == 1)
        #expect(log.count(path: "/api/v1/locale/boot.js") == 1)
        #expect(log.count(path: "/api/v1/home") == 1)
        #expect(log.count(path: "/api/v1/parties") == 1)
        #expect(log.count(path: "/api/v1/me/preferences") == 1)
        #expect(log.count(path: "/api/v1/auth/login") == 0)
        for request in log.requests {
            macSmokeAssertAuthenticated(
                request,
                baseURL: baseURL,
                token: "smoke-restored-token",
                deviceToken: ["/api/v1/auth/me", "/api/v1/home", "/api/v1/parties", "/api/v1/me/preferences"].contains(request.path)
                    ? "smoke-restored-device"
                    : nil
            )
        }
        #expect(model.session.currentSession?.token == "smoke-restored-token")
        #expect(model.session.currentSession?.deviceToken == "smoke-restored-device")
        #expect(persistence.load()?.user.effectiveDisplayName == "Ada Lovelace")
        #expect(host.frameSize == desktop)

        let strings = AppStrings.forLocale(.en)
        try await macSmokeWait("restored root accessibility") {
            host.accessibilitySnapshot().contains(strings.welcome("Ada Lovelace"))
        }
        let accessibility = host.accessibilitySnapshot()
        macSmokeAssertPopulatedHomeAccessibility(
            accessibility,
            displayName: "Ada Lovelace",
            username: "ada",
            strings: strings,
            context: "restored root"
        )
        #expect(!accessibility.contains("login.connect"))
        #expect(!accessibility.contains("login.server"))

        let bitmap = try host.bitmap()
        macSmokeAssertRendered(bitmap, size: desktop)
    }

    @Test("sign-in and expired-session transition between login and authenticated Home")
    func signInAndExpiredSessionTransition() async throws {
        let baseURL = try #require(URL(string: macSmokeBaseURLString))
        let log = MacSmokeRequestLog()
        let fixture = MacSmokeFixture(
            meUser: macSmokeLoginUser,
            loginUser: macSmokeLoginUser,
            loginToken: "smoke-login-token",
            loginDeviceToken: "smoke-login-device"
        )
        let stub = MacSmokeStubSession(handler: macSmokeHandler(log: log, fixture: fixture))
        defer { await stub.invalidate() }
        let persistence = InMemorySessionPersistence()
        let model = macSmokeModel(persistence: persistence, stub: stub, deviceLanguage: "en")
        let host = MacSmokeHost(
            root: macSmokeRootView(
                model: model,
                easyReading: false,
                direction: .leftToRight,
                locale: Locale(identifier: "en")
            ),
            size: desktop
        )
        defer { host.tearDown() }
        host.layout()
        try await macSmokeSettle(host)

        let strings = AppStrings.forLocale(.en)
        #expect(model.session.currentSession == nil)
        if case .signedOut = model.session.state {
            // Expected signed-out state before sign-in.
        } else {
            Issue.record("Expected signedOut before sign-in")
        }
        #expect(log.requests.isEmpty)
        try await macSmokeWait("initial sign-in accessibility") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("login.server")
                && snapshot.contains("login.username")
                && snapshot.contains("login.password")
                && snapshot.contains("login.connect")
        }
        let loginAccessibility = host.accessibilitySnapshot()
        #expect(loginAccessibility.contains(strings.login.server))
        #expect(loginAccessibility.contains(strings.login.serverPlaceholder))
        #expect(loginAccessibility.contains(strings.login.username))
        #expect(loginAccessibility.contains(strings.login.password))
        #expect(loginAccessibility.contains(strings.login.connect))
        #expect(!loginAccessibility.contains(strings.welcome("Grace Hopper")))
        #expect(!loginAccessibility.contains("The Long Voyage"))
        let loginBitmap = try host.bitmap()
        macSmokeAssertRendered(loginBitmap, size: desktop)

        let signedInUser = try await model.session.signIn(
            serverAddress: macSmokeBaseURLString,
            username: "grace",
            password: "smoke-password"
        )
        #expect(signedInUser.effectiveDisplayName == "Grace Hopper")
        #expect(model.session.currentSession?.token == "smoke-login-token")
        #expect(model.session.currentSession?.deviceToken == "smoke-login-device")
        #expect(persistence.load()?.user.effectiveDisplayName == "Grace Hopper")

        try await macSmokeWait("sign-in shell requests") {
            log.count(path: "/api/v1/auth/login", method: "POST") == 1
                && log.count(path: "/api/v1/theme/boot.js") == 1
                && log.count(path: "/api/v1/locale/boot.js") == 1
                && log.count(path: "/api/v1/home") == 1
                && log.count(path: "/api/v1/parties") == 1
                && log.count(path: "/api/v1/me/preferences") == 1
                && model.theme.isBootSettled
                && model.theme.resolvedTheme?.id == "harbor"
                && model.language.current.locale == .en
        }
        try await macSmokeSettle(host)

        #expect(log.requests.count == 6, "Sign-in requests: \(log.requests.map(\.path))")
        let loginRequest = try #require(
            log.first(path: "/api/v1/auth/login", method: "POST")
        )
        #expect(loginRequest.host == baseURL.host)
        #expect(loginRequest.header("Authorization") == nil)
        #expect(loginRequest.header("X-Mariner-Device") == nil)
        let loginBody = try #require(
            JSONSerialization.jsonObject(with: loginRequest.body) as? [String: Any]
        )
        #expect(loginBody["username"] as? String == "grace")
        #expect(loginBody["password"] as? String == "smoke-password")
        for path in [
            "/api/v1/theme/boot.js",
            "/api/v1/locale/boot.js",
            "/api/v1/home",
            "/api/v1/parties",
            "/api/v1/me/preferences",
        ] {
            let request = try #require(log.first(path: path))
            macSmokeAssertAuthenticated(
                request,
                baseURL: baseURL,
                token: "smoke-login-token",
                deviceToken: ["/api/v1/home", "/api/v1/parties", "/api/v1/me/preferences"].contains(path)
                    ? "smoke-login-device"
                    : nil
            )
        }
        #expect(log.count(path: "/api/v1/auth/me") == 0)

        try await macSmokeWait("signed-in root accessibility") {
            host.accessibilitySnapshot().contains(strings.welcome("Grace Hopper"))
        }
        let homeAccessibility = host.accessibilitySnapshot()
        macSmokeAssertPopulatedHomeAccessibility(
            homeAccessibility,
            displayName: "Grace Hopper",
            username: "grace",
            strings: strings,
            context: "signed-in root"
        )
        #expect(!homeAccessibility.contains("login.connect"))
        #expect(!homeAccessibility.contains("login.server"))

        let homeBitmap = try host.bitmap()
        macSmokeAssertRendered(homeBitmap, size: desktop)
        #expect(homeBitmap.png != loginBitmap.png)

        // Expiry returns to login with a notice and makes no logout request.
        let client = try #require(model.session.currentSession?.client)
        model.session.handleUnauthorized(for: client)
        #expect(model.session.currentSession == nil)
        #expect(persistence.load() == nil)
        let notice = try #require(model.session.notice)
        #expect(!notice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(model.theme.current == .marinerDark)
        #expect(model.theme.resolvedTheme == nil)
        #expect(model.theme.isBootSettled == false)
        #expect(model.language.profileLanguage.isEmpty)
        #expect(model.language.current.locale == .en)
        #expect(log.requests.count == 6, "Requests at expiry: \(log.requests.map(\.path))")

        try await macSmokeSettle(host)
        try await macSmokeWait("expired-session sign-in accessibility") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(notice) && snapshot.contains("login.connect")
        }
        let signedOutAccessibility = host.accessibilitySnapshot()
        #expect(signedOutAccessibility.contains("login.server"))
        #expect(signedOutAccessibility.contains("login.username"))
        #expect(signedOutAccessibility.contains("login.password"))
        #expect(signedOutAccessibility.contains(notice))
        #expect(!signedOutAccessibility.contains(strings.welcome("Grace Hopper")))
        #expect(!signedOutAccessibility.contains("The Long Voyage"))
        #expect(log.requests.count == 6, "Requests after expiry: \(log.requests.map(\.path))")
        #expect(host.frameSize == desktop)
        let signedOutBitmap = try host.bitmap()
        macSmokeAssertRendered(signedOutBitmap, size: desktop)
        #expect(signedOutBitmap.png != homeBitmap.png)
    }

    @Test("live language toggle between English and Arabic keeps a right-side sidebar without crashing")
    func liveLanguageToggleMirrorsSidebar() async throws {
        let baseURL = try #require(URL(string: macSmokeBaseURLString))
        let log = MacSmokeRequestLog()
        let languageState = MacSmokeLiveLanguage("en")
        let stub = MacSmokeStubSession(
            handler: macSmokeLiveHandler(log: log, language: languageState)
        )
        defer { await stub.invalidate() }
        let persistence = InMemorySessionPersistence(
            initial: PersistedSession(
                serverURL: baseURL,
                token: "smoke-restored-token",
                deviceToken: "smoke-restored-device",
                user: macSmokeRestoredUser.user
            )
        )
        let model = macSmokeModel(persistence: persistence, stub: stub, deviceLanguage: "en")
        let active = try #require(model.session.currentSession)
        let host = MacSmokeHost(
            root: MacSmokeLiveRootView(
                model: model,
                easyReading: false,
                viewerEventConfiguration: macSmokeQuietViewerConfiguration()
            ),
            size: desktop,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            addsToolbar: true,
            sidebarScrollerMode: .overlay
        )
        defer { host.tearDown() }
        host.layout()

        let stringsEn = AppStrings.forLocale(.en)
        try await macSmokeWait("live root initial English shell") {
            log.count(path: "/api/v1/auth/me") == 1
                && log.count(path: "/api/v1/theme/boot.js") == 1
                && log.count(path: "/api/v1/locale/boot.js") == 1
                && log.count(path: "/api/v1/home") == 1
                && log.count(path: "/api/v1/parties") == 1
                && log.count(path: "/api/v1/me/preferences") == 1
                && model.theme.isBootSettled
                && model.session.currentSession?.user.effectiveDisplayName == "Ada Lovelace"
                && host.accessibilitySnapshot().contains(stringsEn.welcome("Ada Lovelace"))
        }
        try await macSmokeSettle(host)
        host.layoutWindow()
        macSmokeAssertSidebarScrollerState(
            host,
            expectedStyle: .overlay,
            expectedVerticalVisible: false,
            expectedGutter: 0,
            context: "live overlay"
        )
        #expect(host.frameSize.width == desktop.width)
        _ = try host.bitmap()
        let displayName = "Ada Lovelace"
        macSmokeAssertSidebarSplit(
            host: host,
            strings: stringsEn,
            locale: .en,
            displayName: displayName,
            expectedWindowWidth: desktop.width
        )

        let stringsAr = AppStrings.forLocale(.ar)
        let resizedWidth = MacLibraryLayout.sidebarIdealWidth + MacLibraryLayout.sidebarResizeStep
        for cycle in 1...3 {
            let toArabic = await MacAccountActions.selectLanguage(
                .ar,
                language: model.language,
                store: model.session,
                client: active.client
            )
            #expect(toArabic == .applied)
            #expect(model.language.current.locale == .ar)
            #expect(model.language.current.direction == .rtl)
            try await macSmokeWait("cycle \(cycle) Arabic shell") {
                host.accessibilitySnapshot().contains(stringsAr.welcome(displayName))
            }
            try await macSmokeSettle(host)
            host.layoutWindow()
            _ = try host.bitmap()
            macSmokeAssertSidebarSplit(
                host: host,
                strings: stringsAr,
                locale: .ar,
                displayName: displayName,
                expectedWindowWidth: desktop.width
            )

            if cycle == 1 {
                #expect(host.perform(
                    action: "AXIncrement",
                    onIdentifier: "macLibrarySidebarDivider"
                ))
                try await macSmokeWait("accessible divider increment") {
                    host.accessibilityNodes().first {
                        $0.identifier == "macLibrarySidebarDivider"
                    }?.value == "\(Int(resizedWidth.rounded()))"
                }
                try await macSmokeSettle(host)
                host.layoutWindow()
                macSmokeAssertSidebarScrollerState(
                    host,
                    expectedStyle: .overlay,
                    expectedVerticalVisible: false,
                    expectedGutter: 0,
                    context: "live overlay resized"
                )
                macSmokeAssertSidebarSplit(
                    host: host,
                    strings: stringsAr,
                    locale: .ar,
                    displayName: displayName,
                    expectedWindowWidth: desktop.width,
                    sidebarWidth: resizedWidth
                )
                #expect(host.perform(
                    action: "AXDecrement",
                    onIdentifier: "macLibrarySidebarDivider"
                ))
                try await macSmokeWait("accessible divider decrement") {
                    host.accessibilityNodes().first {
                        $0.identifier == "macLibrarySidebarDivider"
                    }?.value == "\(Int(MacLibraryLayout.sidebarIdealWidth.rounded()))"
                }
                try await macSmokeSettle(host)
                host.layoutWindow()
                macSmokeAssertSidebarSplit(
                    host: host,
                    strings: stringsAr,
                    locale: .ar,
                    displayName: displayName,
                    expectedWindowWidth: desktop.width
                )

                #expect(host.press(label: stringsAr.tabs.hideSidebar))
                try await macSmokeWait("Arabic sidebar collapsed") {
                    let nodes = host.accessibilityNodes()
                    return !nodes.contains {
                        $0.role == "AXButton" && $0.description == stringsAr.tabs.home
                    } && nodes.contains {
                        $0.role == "AXButton"
                            && $0.description == stringsAr.tabs.showSidebar
                    }
                }
                try await Task.sleep(for: .milliseconds(260))
                host.layoutWindow()
                let collapsedNodes = host.accessibilityNodes()
                #expect(!collapsedNodes.contains { $0.identifier == "macLibrarySidebarDivider" })
                #expect(collapsedNodes.contains {
                    $0.role == "AXButton"
                        && $0.description == stringsAr.tabs.showSidebar
                })
                #expect(collapsedNodes.contains {
                    $0.role == "AXHeading" && $0.description.contains(displayName)
                })

                #expect(host.press(label: stringsAr.tabs.showSidebar))
                try await macSmokeWait("Arabic sidebar restored") {
                    let nodes = host.accessibilityNodes()
                    return nodes.contains {
                        $0.role == "AXButton" && $0.description == stringsAr.tabs.home
                    } && nodes.contains {
                        $0.role == "AXButton"
                            && $0.description == stringsAr.tabs.hideSidebar
                    }
                }
                try await Task.sleep(for: .milliseconds(260))
                try await macSmokeSettle(host)
                host.layoutWindow()
                macSmokeAssertSidebarScrollerState(
                    host,
                    expectedStyle: .overlay,
                    expectedVerticalVisible: false,
                    expectedGutter: 0,
                    context: "live overlay restored"
                )
                macSmokeAssertSidebarSplit(
                    host: host,
                    strings: stringsAr,
                    locale: .ar,
                    displayName: displayName,
                    expectedWindowWidth: desktop.width
                )
            }

            let toEnglish = await MacAccountActions.selectLanguage(
                .en,
                language: model.language,
                store: model.session,
                client: active.client
            )
            #expect(toEnglish == .applied)
            #expect(model.language.current.locale == .en)
            #expect(model.language.current.direction == .ltr)
            try await macSmokeWait("cycle \(cycle) English shell") {
                host.accessibilitySnapshot().contains(stringsEn.welcome(displayName))
            }
            try await macSmokeSettle(host)
            host.layoutWindow()
            _ = try host.bitmap()
            macSmokeAssertSidebarSplit(
                host: host,
                strings: stringsEn,
                locale: .en,
                displayName: displayName,
                expectedWindowWidth: desktop.width
            )
        }

        #expect(host.press(label: stringsEn.libraries.title))
        try await macSmokeWait("Libraries destination selected in English") {
            let nodes = host.accessibilityNodes()
            return nodes.contains {
                $0.role == "AXHeading" && $0.description == stringsEn.libraries.title
            } && !nodes.contains {
                $0.role == "AXHeading" && $0.description.contains(displayName)
            }
        }
        try await macSmokeSettle(host)

        let librariesToArabic = await MacAccountActions.selectLanguage(
            .ar,
            language: model.language,
            store: model.session,
            client: active.client
        )
        #expect(librariesToArabic == .applied)
        try await macSmokeWait("Libraries destination preserved in Arabic") {
            let nodes = host.accessibilityNodes()
            return nodes.contains {
                $0.role == "AXHeading" && $0.description == stringsAr.libraries.title
            } && !nodes.contains {
                $0.role == "AXHeading" && $0.description.contains(displayName)
            }
        }
        try await macSmokeSettle(host)
        host.layoutWindow()
        let preservedArabicNodes = host.accessibilityNodes()
        let preservedHome = preservedArabicNodes.first {
            $0.role == "AXButton" && $0.description == stringsAr.tabs.home
        }
        let preservedWindow = preservedArabicNodes.first { $0.role == "AXWindow" }
        #expect(preservedHome != nil)
        if let preservedHome, let preservedWindow {
            #expect(preservedHome.frame.midX > preservedWindow.frame.midX)
        }

        let librariesToEnglish = await MacAccountActions.selectLanguage(
            .en,
            language: model.language,
            store: model.session,
            client: active.client
        )
        #expect(librariesToEnglish == .applied)
        try await macSmokeWait("Libraries destination preserved in English") {
            let nodes = host.accessibilityNodes()
            return nodes.contains {
                $0.role == "AXHeading" && $0.description == stringsEn.libraries.title
            } && !nodes.contains {
                $0.role == "AXHeading" && $0.description.contains(displayName)
            }
        }
    }

    @Test("legacy sidebar scroller mode uses the measured gutter across locales and resized width")
    func legacyScrollerSidebarGeometry() async throws {
        let legacySize = CGSize(width: desktop.width, height: minimum.height)
        let preferredScrollerStyle = NSScroller.preferredScrollerStyle
        let harness = try await macSmokeMakeLiveHarness(
            size: legacySize,
            easyReading: false,
            sidebarScrollerMode: .legacy
        )
        defer { harness.host.tearDown() }
        defer { await harness.stub.invalidate() }
        let host = harness.host
        let model = harness.model
        let active = harness.active
        let displayName = "Ada Lovelace"
        let stringsEn = AppStrings.forLocale(.en)
        let stringsAr = AppStrings.forLocale(.ar)
        try await macSmokeWait("legacy root initial English shell") {
            macSmokeLiveRootReady(harness, strings: stringsEn)
        }
        try await macSmokeSettle(host)
        host.layoutWindow()
        let legacyGutter = macSmokeLegacyScrollerGutter
        #expect(NSScroller.preferredScrollerStyle == preferredScrollerStyle)
        macSmokeAssertSidebarScrollerState(
            host,
            expectedStyle: .legacy,
            expectedVerticalVisible: true,
            expectedGutter: legacyGutter,
            context: "legacy en"
        )
        #expect(host.frameSize.width == desktop.width)
        #expect(host.frameSize.height == minimum.height)
        macSmokeAssertSidebarSplit(
            host: host,
            strings: stringsEn,
            locale: .en,
            displayName: displayName,
            expectedWindowWidth: desktop.width,
            scrollerGutter: legacyGutter
        )

        let resizedWidth = MacLibraryLayout.sidebarIdealWidth + MacLibraryLayout.sidebarResizeStep
        #expect(host.perform(action: "AXIncrement", onIdentifier: "macLibrarySidebarDivider"))
        try await macSmokeWait("legacy divider increment") {
            host.accessibilityNodes().first {
                $0.identifier == "macLibrarySidebarDivider"
            }?.value == "\(Int(resizedWidth.rounded()))"
        }
        try await macSmokeSettle(host)
        host.layoutWindow()
        macSmokeAssertSidebarScrollerState(
            host,
            expectedStyle: .legacy,
            expectedVerticalVisible: true,
            expectedGutter: legacyGutter,
            context: "legacy resized"
        )
        macSmokeAssertSidebarSplit(
            host: host,
            strings: stringsEn,
            locale: .en,
            displayName: displayName,
            expectedWindowWidth: desktop.width,
            sidebarWidth: resizedWidth,
            scrollerGutter: legacyGutter
        )
        #expect(host.perform(action: "AXDecrement", onIdentifier: "macLibrarySidebarDivider"))
        try await macSmokeWait("legacy divider decrement") {
            host.accessibilityNodes().first {
                $0.identifier == "macLibrarySidebarDivider"
            }?.value == "\(Int(MacLibraryLayout.sidebarIdealWidth.rounded()))"
        }
        try await macSmokeSettle(host)
        host.layoutWindow()
        macSmokeAssertSidebarScrollerState(
            host,
            expectedStyle: .legacy,
            expectedVerticalVisible: true,
            expectedGutter: legacyGutter,
            context: "legacy restored width"
        )
        macSmokeAssertSidebarSplit(
            host: host,
            strings: stringsEn,
            locale: .en,
            displayName: displayName,
            expectedWindowWidth: desktop.width,
            scrollerGutter: legacyGutter
        )

        let toArabic = await MacAccountActions.selectLanguage(
            .ar,
            language: model.language,
            store: model.session,
            client: active.client
        )
        #expect(toArabic == .applied)
        #expect(model.language.current.locale == .ar)
        #expect(model.language.current.direction == .rtl)
        try await macSmokeWait("legacy Arabic shell") {
            host.accessibilitySnapshot().contains(stringsAr.welcome(displayName))
        }
        try await macSmokeSettle(host)
        host.layoutWindow()
        macSmokeAssertSidebarScrollerState(
            host,
            expectedStyle: .legacy,
            expectedVerticalVisible: true,
            expectedGutter: legacyGutter,
            context: "legacy ar"
        )
        macSmokeAssertSidebarSplit(
            host: host,
            strings: stringsAr,
            locale: .ar,
            displayName: displayName,
            expectedWindowWidth: desktop.width,
            scrollerGutter: legacyGutter
        )

        #expect(host.press(label: stringsAr.tabs.hideSidebar))
        try await macSmokeWait("legacy Arabic sidebar collapsed") {
            let nodes = host.accessibilityNodes()
            return !nodes.contains {
                $0.role == "AXButton" && $0.description == stringsAr.tabs.home
            } && nodes.contains {
                $0.role == "AXButton" && $0.description == stringsAr.tabs.showSidebar
            }
        }
        try await Task.sleep(for: .milliseconds(260))
        host.layoutWindow()
        let collapsedNodes = host.accessibilityNodes()
        #expect(!collapsedNodes.contains { $0.identifier == "macLibrarySidebarDivider" })
        #expect(collapsedNodes.contains {
            $0.role == "AXButton" && $0.description == stringsAr.tabs.showSidebar
        })
        #expect(collapsedNodes.contains {
            $0.role == "AXHeading" && $0.description.contains(displayName)
        })

        #expect(host.press(label: stringsAr.tabs.showSidebar))
        try await macSmokeWait("legacy Arabic sidebar restored") {
            let nodes = host.accessibilityNodes()
            return nodes.contains {
                $0.role == "AXButton" && $0.description == stringsAr.tabs.home
            } && nodes.contains {
                $0.role == "AXButton" && $0.description == stringsAr.tabs.hideSidebar
            }
        }
        try await Task.sleep(for: .milliseconds(260))
        try await macSmokeSettle(host)
        host.layoutWindow()
        macSmokeAssertSidebarScrollerState(
            host,
            expectedStyle: .legacy,
            expectedVerticalVisible: true,
            expectedGutter: legacyGutter,
            context: "legacy ar restored"
        )
        macSmokeAssertSidebarSplit(
            host: host,
            strings: stringsAr,
            locale: .ar,
            displayName: displayName,
            expectedWindowWidth: desktop.width,
            scrollerGutter: legacyGutter
        )
        #expect(NSScroller.preferredScrollerStyle == preferredScrollerStyle)
    }

    @Test("legacy scroller mode keeps constrained Arabic Easy Reading sidebar accessible without clipping")
    func legacyScrollerConstrainedArabicEasyReading() async throws {
        let preferredScrollerStyle = NSScroller.preferredScrollerStyle
        let harness = try await macSmokeMakeLiveHarness(
            size: minimum,
            easyReading: true,
            sidebarScrollerMode: .legacy
        )
        defer { harness.host.tearDown() }
        defer { await harness.stub.invalidate() }
        let host = harness.host
        let model = harness.model
        let active = harness.active
        let displayName = "Ada Lovelace"
        let stringsEn = AppStrings.forLocale(.en)
        let stringsAr = AppStrings.forLocale(.ar)
        try await macSmokeWait("legacy constrained root initial English shell") {
            macSmokeLiveRootReady(harness, strings: stringsEn)
        }
        let toArabic = await MacAccountActions.selectLanguage(
            .ar,
            language: model.language,
            store: model.session,
            client: active.client
        )
        #expect(toArabic == .applied)
        #expect(model.language.current.locale == .ar)
        #expect(model.language.current.direction == .rtl)
        try await macSmokeWait("legacy constrained Arabic shell") {
            host.accessibilitySnapshot().contains(stringsAr.welcome(displayName))
        }
        try await macSmokeSettle(host)
        host.layoutWindow()
        let legacyGutter = macSmokeLegacyScrollerGutter
        let layoutScale = MacAppearancePolicy.layoutScale(
            systemSize: .large,
            easyReadingEnabled: true,
            typeScale: .standard
        )
        macSmokeAssertSidebarScrollerState(
            host,
            expectedStyle: .legacy,
            expectedVerticalVisible: true,
            expectedGutter: legacyGutter,
            context: "legacy constrained ar easy"
        )
        #expect(host.frameSize == minimum)
        macSmokeAssertSidebarSplit(
            host: host,
            strings: stringsAr,
            locale: .ar,
            displayName: displayName,
            expectedWindowWidth: minimum.width,
            scrollerGutter: legacyGutter,
            layoutScale: layoutScale
        )
        macSmokeAssertPopulatedHomeAccessibility(
            host.accessibilitySnapshot(),
            displayName: displayName,
            username: "ada",
            strings: stringsAr,
            context: "legacy constrained ar easy"
        )
        let nodes = host.accessibilityNodes()
        let home = try #require(nodes.first {
            $0.role == "AXButton" && $0.description == stringsAr.tabs.home
        })
        #expect(home.frame.height >= 44, "legacy constrained ar easy home row touch height")
        let bitmap = try host.bitmap()
        macSmokeAssertRendered(bitmap, size: minimum)
        #expect(NSScroller.preferredScrollerStyle == preferredScrollerStyle)
    }

    @Test("real MacRootView lays out at desktop and minimum sizes with Arabic RTL and Easy Reading")
    func rootLayoutMatrix() async throws {
        let desktopEnglish = try await macSmokeRunRootScenario(
            name: "root-desktop-en",
            size: desktop,
            locale: .en,
            easyReading: false
        )
        let desktopEasy = try await macSmokeRunRootScenario(
            name: "root-desktop-en-easy",
            size: desktop,
            locale: .en,
            easyReading: true
        )
        let minimumEnglish = try await macSmokeRunRootScenario(
            name: "root-min-en",
            size: minimum,
            locale: .en,
            easyReading: false
        )
        let minimumArabic = try await macSmokeRunRootScenario(
            name: "root-min-ar",
            size: minimum,
            locale: .ar,
            easyReading: false
        )
        let minimumArabicEasy = try await macSmokeRunRootScenario(
            name: "root-min-ar-easy",
            size: minimum,
            locale: .ar,
            easyReading: true
        )

        #expect(!desktopEnglish.isRTL)
        #expect(desktopEasy.frameSize == desktop)
        #expect(desktopEasy.bitmap.png != desktopEnglish.bitmap.png)
        #expect(MacEasyReadingPolicy.resolvedSize(systemSize: .large, enabled: true) == .xxLarge)
        #expect(minimumEnglish.frameSize == minimum)
        #expect(minimumArabic.isRTL)
        #expect(minimumArabic.bitmap.png != minimumEnglish.bitmap.png)
        #expect(minimumArabicEasy.isRTL)
        #expect(minimumArabicEasy.frameSize == minimum)
        #expect(minimumArabicEasy.bitmap.png != minimumArabic.bitmap.png)
    }

    @Test("real MacLibraryShell lays out at desktop and minimum sizes with Arabic RTL and Easy Reading")
    func shellLayoutMatrix() async throws {
        let desktopEnglish = try await macSmokeRunShellScenario(
            name: "shell-desktop-en",
            size: desktop,
            locale: .en,
            easyReading: false
        )
        let desktopEasy = try await macSmokeRunShellScenario(
            name: "shell-desktop-en-easy",
            size: desktop,
            locale: .en,
            easyReading: true
        )
        let minimumEnglish = try await macSmokeRunShellScenario(
            name: "shell-min-en",
            size: minimum,
            locale: .en,
            easyReading: false
        )
        let minimumArabic = try await macSmokeRunShellScenario(
            name: "shell-min-ar",
            size: minimum,
            locale: .ar,
            easyReading: false
        )
        let minimumArabicEasy = try await macSmokeRunShellScenario(
            name: "shell-min-ar-easy",
            size: minimum,
            locale: .ar,
            easyReading: true
        )

        #expect(!desktopEnglish.isRTL)
        #expect(desktopEasy.frameSize == desktop)
        #expect(desktopEasy.bitmap.png != desktopEnglish.bitmap.png)
        #expect(MacEasyReadingPolicy.resolvedSize(systemSize: .large, enabled: true) == .xxLarge)
        #expect(minimumEnglish.frameSize == minimum)
        #expect(minimumArabic.isRTL)
        #expect(minimumArabic.bitmap.png != minimumEnglish.bitmap.png)
        #expect(minimumArabicEasy.isRTL)
        #expect(minimumArabicEasy.frameSize == minimum)
        #expect(minimumArabicEasy.bitmap.png != minimumArabic.bitmap.png)
    }
}
