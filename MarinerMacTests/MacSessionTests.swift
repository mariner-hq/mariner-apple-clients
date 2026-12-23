import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Isolated URLProtocol stub

private final class MacSessionURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            json: String = ""
        ) {
            self.status = status
            self.headers = headers
            self.body = Data(json.utf8)
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub
    static let sessionHeader = "X-Mariner-Mac-Test-Stub"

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

    static func register(_ handler: @escaping Handler, for token: String) {
        registry.register(handler, for: token)
    }

    static func unregister(_ token: String) {
        registry.unregister(token)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: Self.sessionHeader),
              let handler = Self.registry.handler(for: token)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let stub = try handler(request)
            let url = request.url ?? URL(fileURLWithPath: "/")
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            ) else {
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

private final class MacSessionStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping MacSessionURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacSessionURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = [MacSessionURLProtocol.sessionHeader: token]
        session = URLSession(configuration: configuration)
        MacSessionURLProtocol.register(handler, for: token)
    }

    func invalidate() async {
        MacSessionURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacSessionURLProtocol.unregister(token)
    }
}

private final class MacSessionRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        lock.withLock { storage.append(request) }
    }

    func count(path: String, method: String? = nil) -> Int {
        lock.withLock {
            storage.filter { request in
                guard request.url?.path == path else { return false }
                if let method {
                    return request.httpMethod == method
                }
                return true
            }.count
        }
    }

    func first(path: String, method: String? = nil) -> URLRequest? {
        lock.withLock {
            storage.first { request in
                guard request.url?.path == path else { return false }
                if let method {
                    return request.httpMethod == method
                }
                return true
            }
        }
    }
}

private final class MacSessionBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.withLock { value }
    }

    func set(_ newValue: Value) {
        lock.withLock { value = newValue }
    }
}

private func macRequestBody(_ request: URLRequest) -> Data {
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

private func macBootScript(
    id: String,
    engineEnabled: Bool = true,
    colorScheme: String = "dark"
) -> String {
    let engine = engineEnabled ? "true" : "false"
    return """
    (function(){var t={"schema":1,"id":"\(id)","name":"Paper","tokens":{"background":"#123456","color-scheme":"\(colorScheme)"},"layout":{"nav":"top","navSet":"full","targets":"standard","density":"comfortable","content":"wide","hero":"cinema","cards":"poster","motion":"full","chrome":"glass","focus":"subtle","typeScale":"standard"},"capabilities":{"showRatingText":true}};var r=document.documentElement;window.__MARINER_THEME_ENGINE__=\(engine);window.__MARINER_THEME__=t;})();
    """
}

private func macLocaleScript(profileLanguage: String) -> String {
    """
    window.__MARINER_LOCALE__={"serverDefault":"en","acceptLanguage":"en","profileLanguage":"\(profileLanguage)"};
    """
}

private func macProfileJSON(themeId: String?) -> String {
    if let themeId {
        return #"{"id":"p1","display_name":"Nour","kind":"standard","theme_id":"\#(themeId)"}"#
    }
    return #"{"id":"p1","display_name":"Nour","kind":"standard"}"#
}

private let macStoredUser = User(
    id: "u1",
    username: "nour",
    displayName: "Nour",
    isAdmin: false,
    profile: UserProfile(id: "p1", displayName: "Nour", kind: "standard")
)

private func macPersistedSession(user: User = macStoredUser) throws -> PersistedSession {
    PersistedSession(
        serverURL: try #require(URL(string: "https://media.example.com")),
        token: "token-1",
        deviceToken: "dev-1",
        user: user
    )
}

@MainActor
private func macModel(
    persistence: InMemorySessionPersistence,
    stub: MacSessionStubSession,
    language: LanguageStore? = nil
) -> MacAppModel {
    let store = MacSyntheticSessionFactory.makeStore(
        persistence: persistence,
        session: stub.session,
        userAgent: "MacTests/1.0"
    )
    return MacAppModel(
        session: store,
        theme: ThemeStore(),
        language: language ?? LanguageStore(deviceLanguage: "en")
    )
}

// MARK: - Window and appearance policy

@Suite("Mac window and appearance policy")
struct MacAppPolicyTests {
    @Test("Single library window uses a 1280x820 default and 760x520 floor")
    func windowMetrics() {
        #expect(MacWindowMetrics.title == "Mariner")
        #expect(MacWindowMetrics.libraryWindowID == "library")
        #expect(MacWindowMetrics.defaultWidth == 1280)
        #expect(MacWindowMetrics.defaultHeight == 820)
        #expect(MacWindowMetrics.minWidth == 760)
        #expect(MacWindowMetrics.minHeight == 520)
        #expect(MacWindowMetrics.defaultWidth >= MacWindowMetrics.minWidth)
        #expect(MacWindowMetrics.defaultHeight >= MacWindowMetrics.minHeight)
        #expect(MacAppStorageKeys.easyReading == "mariner.easyReading")
        #expect(MacAppModel.defaultUserAgent().hasPrefix("Mariner-macOS/"))
    }

    @Test("Easy Reading raises only the floor and never clamps larger macOS text")
    func easyReadingFloor() {
        let sizes: [DynamicTypeSize] = [
            .xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge,
            .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5,
        ]
        for size in sizes {
            #expect(MacEasyReadingPolicy.resolvedSize(systemSize: size, enabled: false) == size)
            let resolved = MacEasyReadingPolicy.resolvedSize(systemSize: size, enabled: true)
            #expect(resolved >= size)
            if size < .xxLarge {
                #expect(resolved == .xxLarge)
            } else {
                #expect(resolved == size)
            }
        }
        #expect(MacEasyReadingPolicy.floor == .xxLarge)
    }

    @Test("Theme large type scale advances upward without reducing system size")
    func typeScaleFloor() {
        let sizes: [DynamicTypeSize] = [.xSmall, .large, .xxLarge, .xxxLarge, .accessibility5]
        for size in sizes {
            #expect(MacTypeScalePolicy.resolvedSize(systemSize: size, scale: .standard) == size)
            let large = MacTypeScalePolicy.resolvedSize(systemSize: size, scale: .large)
            #expect(large >= size)
        }
        #expect(MacTypeScalePolicy.resolvedSize(systemSize: .large, scale: .large) == .xLarge)
        #expect(MacTypeScalePolicy.resolvedSize(systemSize: .accessibility5, scale: .large) == .accessibility5)
        #expect(MacTypeScalePolicy.layoutScale(systemSize: .large, scale: .standard) == 1)
        #expect(MacTypeScalePolicy.layoutScale(systemSize: .large, scale: .large) > 1)
        #expect(MacTypeScalePolicy.layoutScale(systemSize: .accessibility5, scale: .large) == 1)
    }

    @Test("macOS fallback scale enlarges to the floor and never shrinks larger sizes")
    func fallbackScale() {
        #expect(MacEasyReadingPolicy.layoutScale(systemSize: .large, enabled: false) == 1)
        #expect(MacEasyReadingPolicy.layoutScale(systemSize: .large, enabled: true) > 1)
        #expect(MacEasyReadingPolicy.layoutScale(systemSize: .xxLarge, enabled: true) == 1)
        #expect(MacEasyReadingPolicy.layoutScale(systemSize: .accessibility3, enabled: true) == 1)
        #expect(MacAppearancePolicy.resolvedSize(
            systemSize: .large,
            easyReadingEnabled: true,
            typeScale: .large
        ) == .xxLarge)
        #expect(MacAppearancePolicy.resolvedSize(
            systemSize: .xxLarge,
            easyReadingEnabled: true,
            typeScale: .large
        ) == .xxxLarge)
        #expect(MacAppearancePolicy.resolvedSize(
            systemSize: .accessibility5,
            easyReadingEnabled: true,
            typeScale: .large
        ) == .accessibility5)
        #expect(MacAppearancePolicy.layoutScale(
            systemSize: .large,
            easyReadingEnabled: false,
            typeScale: .large
        ) > 1)
    }
}

// MARK: - Rendered appearance metrics

@MainActor
@Suite("Mac Easy Reading rendered text metrics")
struct MacEasyReadingRenderingTests {
    private struct TextProbe: View {
        var body: some View {
            Text("Easy Reading sample text 123")
                .font(MarinerTypography.body)
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private func inkSize<V: View>(_ view: V) throws -> CGSize {
        let renderer = ImageRenderer(
            content: view
                .frame(width: 420, height: 120)
                .background(Color.black)
        )
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let luminance = Int(pixels[offset]) + Int(pixels[offset + 1]) + Int(pixels[offset + 2])
                if luminance > 60 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
        }
        #expect(maxX >= minX && maxY >= minY)
        return CGSize(width: maxX - minX + 1, height: maxY - minY + 1)
    }

    @Test("Easy Reading visibly enlarges macOS text metrics and preserves larger sizes")
    func easyReadingEnlargesRenderedText() throws {
        let off = try inkSize(
            TextProbe().modifier(MacEasyReadingModifier(enabled: false))
        )
        let on = try inkSize(
            TextProbe().modifier(MacEasyReadingModifier(enabled: true))
        )
        #expect(on.width > off.width * 1.15)
        #expect(on.height > off.height)

        let largerOff = try inkSize(
            TextProbe()
                .modifier(MacEasyReadingModifier(enabled: false))
                .dynamicTypeSize(.accessibility3)
        )
        let largerOn = try inkSize(
            TextProbe()
                .modifier(MacEasyReadingModifier(enabled: true))
                .dynamicTypeSize(.accessibility3)
        )
        #expect(largerOn == largerOff)
    }

    @Test("Theme type scale renders larger and does not compound with Easy Reading")
    func themeScaleAndComposition() throws {
        let standard = try inkSize(
            TextProbe()
                .modifier(MacTypeScaleModifier())
                .environment(\.marinerLayout, MarinerThemeLayout(typeScale: .standard))
        )
        let large = try inkSize(
            TextProbe()
                .modifier(MacTypeScaleModifier())
                .environment(\.marinerLayout, MarinerThemeLayout(typeScale: .large))
        )
        #expect(large.width > standard.width)
        #expect(large.height > standard.height)

        // Theme large alone advances once; Easy Reading raises to its floor
        // once, rather than multiplying both scales together.
        let easyOnly = try inkSize(
            TextProbe()
                .modifier(MacTypeScaleModifier())
                .modifier(MacEasyReadingModifier(enabled: true))
                .environment(\.marinerLayout, MarinerThemeLayout(typeScale: .standard))
        )
        let both = try inkSize(
            TextProbe()
                .modifier(MacTypeScaleModifier())
                .modifier(MacEasyReadingModifier(enabled: true))
                .environment(\.marinerLayout, MarinerThemeLayout(typeScale: .large))
        )
        #expect(both == easyOnly)
    }
}

// MARK: - Login form

@Suite("Mac sign-in form")
struct MacLoginFormTests {
    @Test("Restores the last server address and starts other fields empty")
    func initialForm() {
        let empty = MacLoginForm(restoredAddress: nil)
        #expect(empty.serverAddress.isEmpty)
        #expect(empty.username.isEmpty)
        #expect(empty.password.isEmpty)
        #expect(!empty.canSubmit)

        let restored = MacLoginForm(restoredAddress: "https://media.example.com")
        #expect(restored.serverAddress == "https://media.example.com")
        #expect(restored.username.isEmpty)
        #expect(!restored.canSubmit)
    }

    @Test("Submit requires trimmed server and username plus a non-empty password")
    func validation() {
        var form = MacLoginForm(restoredAddress: "https://media.example.com")
        form.username = "nour"
        form.password = "secret"
        #expect(form.canSubmit)

        form.serverAddress = "   "
        #expect(!form.canSubmit)
        form.serverAddress = "https://media.example.com"
        form.username = " \n "
        #expect(!form.canSubmit)
        form.username = " nour "
        form.password = ""
        #expect(!form.canSubmit)
    }

    @Test("Server placeholder comes from the catalog in all six locales")
    func serverPlaceholder() {
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            #expect(catalog.login.serverPlaceholder == "https://media.example.com", "\(locale.rawValue)")
            #expect(catalog.login.serverPlaceholder != catalog.login.server, "\(locale.rawValue)")
            #expect(
                !catalog.login.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(locale.rawValue)"
            )
        }
        #expect(AppStrings.english.login.server == "Server")
        #expect(AppStrings.french.login.server == "Serveur")
        #expect(AppStrings.english.login.usernamePlaceholder == "Your username")
        #expect(AppStrings.english.login.passwordPlaceholder == "Your password")
    }

    @Test("HTTP indicator follows effective scheme including inferred local hosts")
    func cleartextWarning() {
        var form = MacLoginForm(restoredAddress: "http://media.example.com")
        #expect(form.showsCleartextWarning)
        #expect(form.effectiveHTTPAddress == "http://media.example.com")
        form.serverAddress = "http://localhost:7797"
        #expect(form.showsCleartextWarning)
        #expect(form.effectiveHTTPAddress == "http://localhost:7797")
        form.serverAddress = "http://printer.local"
        #expect(form.showsCleartextWarning)
        form.serverAddress = "printer.local:7797/mount/"
        #expect(form.showsCleartextWarning)
        #expect(form.effectiveHTTPAddress == "http://printer.local:7797/mount")
        form.serverAddress = "192.168.1.20:7797"
        #expect(form.showsCleartextWarning)
        form.serverAddress = "[2001:db8::1]:7797/proxy/"
        #expect(form.showsCleartextWarning)
        #expect(form.effectiveHTTPAddress == "http://[2001:db8::1]:7797/proxy")
        form.serverAddress = "https://media.example.com"
        #expect(!form.showsCleartextWarning)
        #expect(form.effectiveHTTPAddress == nil)
        form.serverAddress = "ftp://media.example.com"
        #expect(!form.showsCleartextWarning)
        form.serverAddress = "https://printer.local"
        #expect(!form.showsCleartextWarning)
        form.serverAddress = ""
        #expect(!form.showsCleartextWarning)
    }

    @Test("Restoring a saved HTTP or inferred local host shows the effective HTTP address")
    func restoredHTTPIndicator() {
        let http = MacLoginForm(restoredAddress: "http://media.example.com:7797/mount")
        #expect(http.showsCleartextWarning)
        #expect(http.effectiveHTTPAddress == "http://media.example.com:7797/mount")
        let inferred = MacLoginForm(restoredAddress: "printer.local")
        #expect(inferred.showsCleartextWarning)
        #expect(inferred.effectiveHTTPAddress == "http://printer.local")
        let secure = MacLoginForm(restoredAddress: "https://media.example.com")
        #expect(!secure.showsCleartextWarning)
        #expect(secure.effectiveHTTPAddress == nil)
    }
}

@MainActor
@Suite("Mac login HTTP indicator rendering")
struct MacLoginHTTPIndicatorRenderingTests {
    @Test("Mac HTTP warning renders inferred local addresses across locales, RTL, Dynamic Type and Easy Reading")
    func warningRendering() throws {
        let address = "http://self-hosted-media-server-with-a-long-name.local:7797/very/long/mount/prefix"
        for locale in AppLocale.allCases {
            let image = try macPartyRender(
                MacLoginHTTPWarning(address: address, strings: AppStrings.forLocale(locale)),
                width: 360,
                locale: locale,
                easyReading: true,
                typeSize: .accessibility3
            )
            #expect(image.width == 360, "\(locale.rawValue)")
            #expect(image.height > 0, "\(locale.rawValue)")
        }
        let short = try macPartyRender(
            MacLoginHTTPWarning(address: "http://a.local", strings: .english),
            width: 360
        )
        let long = try macPartyRender(
            MacLoginHTTPWarning(address: address, strings: .english),
            width: 360
        )
        #expect(long.height > short.height)
    }
}

// MARK: - Session and account lifecycle

@MainActor
@Suite("Mac session and account lifecycle", .serialized)
struct MacSessionLifecycleTests {
    @Test("Restored session binds theme and language and sign-out resets both")
    func restoredSessionLifecycle() async throws {
        let log = MacSessionRequestLog()
        let stub = MacSessionStubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/theme/boot.js":
                return .init(headers: ["Content-Type": "application/javascript"], json: macBootScript(id: "paper"))
            case "/api/v1/locale/boot.js":
                return .init(headers: ["Content-Type": "application/javascript"], json: macLocaleScript(profileLanguage: "ar"))
            case "/api/v1/auth/logout":
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"Not found"}"#)
            }
        }
        defer { await stub.invalidate() }

        let persistence = InMemorySessionPersistence(initial: try macPersistedSession())
        let model = macModel(persistence: persistence, stub: stub)
        let active = try #require(model.session.currentSession)
        #expect(active.client.userAgent == "MacTests/1.0")
        #expect(model.session.isCurrent(active.client))

        await model.theme.load(client: active.client)
        await model.language.load(client: active.client)
        #expect(model.theme.resolvedTheme?.id == "paper")
        #expect(model.theme.isBootSettled)
        #expect(model.language.current.locale == .ar)
        #expect(model.language.current.direction == .rtl)
        #expect(model.language.profileLanguage == "ar")

        MacAccountActions.signOut(store: model.session, client: active.client)
        #expect(model.session.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(model.session.notice == nil)
        #expect(model.theme.resolvedTheme == nil)
        #expect(model.theme.current == .marinerDark)
        #expect(!model.theme.isBootSettled)
        #expect(model.language.profileLanguage.isEmpty)
        #expect(model.language.current.locale == .en)
    }

    @Test("Restored session validation runs once and refreshes the profile")
    func validationRunsOnce() async throws {
        let meJSON = #"{"id":"u1","username":"nour","display_name":"Nour Refreshed","is_admin":false,"profile":{"id":"p1","display_name":"Nour Refreshed","kind":"standard"}}"#
        let log = MacSessionRequestLog()
        let stub = MacSessionStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/auth/me" {
                return .init(json: meJSON)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"Not found"}"#)
        }
        defer { await stub.invalidate() }

        let oldUser = User(
            id: "u1",
            username: "nour",
            displayName: "Old name",
            isAdmin: false,
            profile: UserProfile(id: "p1", displayName: "Old name", kind: "standard")
        )
        let persistence = InMemorySessionPersistence(initial: try macPersistedSession(user: oldUser))
        let model = macModel(persistence: persistence, stub: stub)

        await model.session.validateRestoredSession()
        await model.session.validateRestoredSession()

        #expect(log.count(path: "/api/v1/auth/me") == 1)
        #expect(model.session.currentSession?.user.effectiveDisplayName == "Nour Refreshed")
        #expect(persistence.load()?.user.displayName == "Nour Refreshed")
        let meRequest = try #require(log.first(path: "/api/v1/auth/me"))
        #expect(meRequest.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
        #expect(meRequest.value(forHTTPHeaderField: "X-Mariner-Device") == "dev-1")
    }

    @Test("Expired restoration signs out and resets theme and language")
    func expiredRestorationResetsStores() async throws {
        let stub = MacSessionStubSession { request in
            switch request.url?.path {
            case "/api/v1/theme/boot.js":
                return .init(headers: ["Content-Type": "application/javascript"], json: macBootScript(id: "paper"))
            case "/api/v1/locale/boot.js":
                return .init(headers: ["Content-Type": "application/javascript"], json: macLocaleScript(profileLanguage: "ar"))
            case "/api/v1/auth/me":
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"Not found"}"#)
            }
        }
        defer { await stub.invalidate() }

        let persistence = InMemorySessionPersistence(initial: try macPersistedSession())
        let model = macModel(persistence: persistence, stub: stub)
        let active = try #require(model.session.currentSession)
        await model.theme.load(client: active.client)
        await model.language.load(client: active.client)
        #expect(model.theme.resolvedTheme?.id == "paper")
        #expect(model.language.current.locale == .ar)

        await model.session.validateRestoredSession()

        #expect(model.session.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(model.session.notice != nil)
        #expect(model.theme.resolvedTheme == nil)
        #expect(model.theme.current == .marinerDark)
        #expect(model.language.profileLanguage.isEmpty)
        #expect(model.language.current.locale == .en)
    }

    @Test("Theme actions wait for boot and selections apply to the session")
    func themeSelectionAndBootGating() async throws {
        let log = MacSessionRequestLog()
        let stub = MacSessionStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/theme/boot.js":
                return .init(headers: ["Content-Type": "application/javascript"], json: macBootScript(id: "paper"))
            case "/api/v1/themes":
                let catalog = #"[{"id":"paper","name":"Paper","description":"Warm paper","source":"upload","active":true}]"#
                return .init(json: catalog)
            case "/api/v1/me/theme":
                let data = macRequestBody(request)
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let themeId = object?["theme_id"] as? String
                return .init(json: macProfileJSON(themeId: themeId))
            case "/api/v1/auth/logout":
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"Not found"}"#)
            }
        }
        defer { await stub.invalidate() }

        let persistence = InMemorySessionPersistence(initial: try macPersistedSession())
        let model = macModel(persistence: persistence, stub: stub)
        let active = try #require(model.session.currentSession)

        #expect(!MacAccountActions.showsAppearanceSection(
            isBootSettled: model.theme.isBootSettled,
            isEngineEnabled: model.theme.isEngineEnabled
        ))
        let early = await MacAccountActions.selectTheme(
            id: "paper",
            theme: model.theme,
            store: model.session,
            client: active.client
        )
        #expect(early == .ignored)
        #expect(log.count(path: "/api/v1/me/theme", method: "PUT") == 0)
        await MacAccountActions.loadAppearanceCatalog(
            theme: model.theme,
            store: model.session,
            client: active.client
        )
        #expect(log.count(path: "/api/v1/themes") == 0)

        await model.theme.load(client: active.client)
        #expect(model.theme.isBootSettled)
        #expect(MacAccountActions.showsAppearanceSection(
            isBootSettled: model.theme.isBootSettled,
            isEngineEnabled: model.theme.isEngineEnabled
        ))
        await MacAccountActions.loadAppearanceCatalog(
            theme: model.theme,
            store: model.session,
            client: active.client
        )
        #expect(model.theme.catalog.map(\.id) == ["paper"])
        let catalogRequest = try #require(log.first(path: "/api/v1/themes"))
        #expect(catalogRequest.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
        #expect(model.theme.selection(profileThemeID: nil) == .serverDefault)

        let selected = await MacAccountActions.selectTheme(
            id: "paper",
            theme: model.theme,
            store: model.session,
            client: active.client
        )
        #expect(selected == .applied)
        #expect(model.session.currentSession?.user.profile.themeId == "paper")
        #expect(persistence.load()?.user.profile.themeId == "paper")
        #expect(model.theme.resolvedTheme?.id == "paper")
        let putRequest = try #require(log.first(path: "/api/v1/me/theme", method: "PUT"))
        let payload = try #require(
            try JSONSerialization.jsonObject(with: macRequestBody(putRequest)) as? [String: Any]
        )
        #expect(payload["theme_id"] as? String == "paper")
        #expect(log.count(path: "/api/v1/theme/boot.js") == 2)

        let cleared = await MacAccountActions.selectTheme(
            id: nil,
            theme: model.theme,
            store: model.session,
            client: active.client
        )
        #expect(cleared == .applied)
        #expect(model.session.currentSession?.user.profile.themeId == nil)
        let clearRequests = log.requests.filter {
            $0.url?.path == "/api/v1/me/theme" && $0.httpMethod == "PUT"
        }
        #expect(clearRequests.count == 2)
        let lastClear = try #require(clearRequests.last)
        let clearPayload = try #require(
            try JSONSerialization.jsonObject(with: macRequestBody(lastClear)) as? [String: Any]
        )
        #expect(clearPayload["theme_id"] is NSNull)
    }

    @Test("Disabled theme engine hides appearance and ignores selection")
    func themeEngineDisabled() async throws {
        let log = MacSessionRequestLog()
        let stub = MacSessionStubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/theme/boot.js":
                return .init(
                    headers: ["Content-Type": "application/javascript"],
                    json: macBootScript(id: "mariner-dark", engineEnabled: false)
                )
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"Not found"}"#)
            }
        }
        defer { await stub.invalidate() }

        let persistence = InMemorySessionPersistence(initial: try macPersistedSession())
        let model = macModel(persistence: persistence, stub: stub)
        let active = try #require(model.session.currentSession)
        await model.theme.load(client: active.client)
        #expect(model.theme.isBootSettled)
        #expect(!model.theme.isEngineEnabled)
        #expect(!MacAccountActions.showsAppearanceSection(
            isBootSettled: model.theme.isBootSettled,
            isEngineEnabled: model.theme.isEngineEnabled
        ))

        await MacAccountActions.loadAppearanceCatalog(
            theme: model.theme,
            store: model.session,
            client: active.client
        )
        let result = await MacAccountActions.selectTheme(
            id: "paper",
            theme: model.theme,
            store: model.session,
            client: active.client
        )
        #expect(result == .ignored)
        #expect(log.count(path: "/api/v1/themes") == 0)
        #expect(log.count(path: "/api/v1/me/theme") == 0)
        #expect(model.session.currentSession != nil)
    }

    @Test("Theme selection failure keeps the session while 401 expires it")
    func themeSelectionErrors() async throws {
        let log = MacSessionRequestLog()
        let box = MacSessionBox(0)
        let stub = MacSessionStubSession { request in
            log.append(request)
            switch request.url?.path {
            case "/api/v1/theme/boot.js":
                return .init(headers: ["Content-Type": "application/javascript"], json: macBootScript(id: "paper"))
            case "/api/v1/me/theme":
                let attempt = box.get()
                box.set(attempt + 1)
                if attempt == 0 {
                    return .init(status: 422, json: #"{"code":"validation_error","message":"Theme not allowed"}"#)
                }
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            case "/api/v1/auth/logout":
                return .init(status: 204)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"Not found"}"#)
            }
        }
        defer { await stub.invalidate() }

        let persistence = InMemorySessionPersistence(initial: try macPersistedSession())
        let model = macModel(persistence: persistence, stub: stub)
        let active = try #require(model.session.currentSession)
        await model.theme.load(client: active.client)

        let failed = await MacAccountActions.selectTheme(
            id: "paper",
            theme: model.theme,
            store: model.session,
            client: active.client
        )
        #expect(failed == .failed(AppStrings.english.errors.requestRejected))
        #expect(model.session.currentSession != nil)
        #expect(persistence.load() != nil)
        #expect(model.session.currentSession?.user.profile.themeId == nil)

        let expired = await MacAccountActions.selectTheme(
            id: "paper",
            theme: model.theme,
            store: model.session,
            client: active.client
        )
        #expect(expired == .unauthorized)
        #expect(model.session.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(model.session.notice != nil)
        #expect(model.theme.current == .marinerDark)
    }

    @Test("Language selection writes preferences and resolves RTL, with honest failure")
    func languageSelection() async throws {
        let log = MacSessionRequestLog()
        let profileLanguage = MacSessionBox("")
        let shouldFail = MacSessionBox(false)
        let stub = MacSessionStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/locale/boot.js":
                return .init(
                    headers: ["Content-Type": "application/javascript"],
                    json: macLocaleScript(profileLanguage: profileLanguage.get())
                )
            case "/api/v1/me/preferences/interface.language":
                if shouldFail.get() {
                    return .init(status: 422, json: #"{"code":"validation_error","message":"Language locked"}"#)
                }
                if request.httpMethod == "DELETE" {
                    profileLanguage.set("")
                    return .init(status: 204)
                }
                let object = try? JSONSerialization.jsonObject(
                    with: macRequestBody(request)
                ) as? [String: Any]
                let value = object?["value"] as? String ?? ""
                profileLanguage.set(value)
                let applied = #"{"key":"interface.language","value":"\#(value)","source":"profile","applied":true}"#
                return .init(json: applied)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"Not found"}"#)
            }
        }
        defer { await stub.invalidate() }

        let persistence = InMemorySessionPersistence(initial: try macPersistedSession())
        let language = LanguageStore(deviceLanguage: "en")
        let model = macModel(persistence: persistence, stub: stub, language: language)
        let active = try #require(model.session.currentSession)

        let applied = await MacAccountActions.selectLanguage(
            .ar,
            language: language,
            store: model.session,
            client: active.client
        )
        #expect(applied == .applied)
        #expect(language.profileLanguage == "ar")
        #expect(language.current.locale == .ar)
        #expect(language.current.direction == .rtl)
        #expect(language.metadataRevision == 1)
        let putRequest = try #require(
            log.first(path: "/api/v1/me/preferences/interface.language", method: "PUT")
        )
        let payload = try #require(
            try JSONSerialization.jsonObject(with: macRequestBody(putRequest)) as? [String: Any]
        )
        #expect(payload["value"] as? String == "ar")
        #expect(putRequest.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")

        let cleared = await MacAccountActions.selectLanguage(
            nil,
            language: language,
            store: model.session,
            client: active.client
        )
        #expect(cleared == .applied)
        #expect(language.profileLanguage.isEmpty)
        #expect(language.current.locale == .en)
        #expect(log.count(path: "/api/v1/me/preferences/interface.language", method: "DELETE") == 1)

        shouldFail.set(true)
        let failed = await MacAccountActions.selectLanguage(
            .fr,
            language: language,
            store: model.session,
            client: active.client
        )
        #expect(failed == .failed(AppStrings.english.errors.requestRejected))
        #expect(language.current.locale == .en)
        #expect(model.session.currentSession != nil)
    }

    @Test("Stale account clients cannot sign out and local sign-out clears first")
    func staleSignOutGuard() async throws {
        let log = MacSessionRequestLog()
        let stub = MacSessionStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/auth/logout" {
                return .init(status: 204)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"Not found"}"#)
        }
        defer { await stub.invalidate() }

        let persistence = InMemorySessionPersistence(initial: try macPersistedSession())
        let model = macModel(persistence: persistence, stub: stub)
        let active = try #require(model.session.currentSession)
        let stale = MarinerClient(baseURL: active.serverURL)
        let downloads = try #require(model.session.downloads)
        let folder = downloads.directory.appendingPathComponent("movie", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let localFile = folder.appendingPathComponent("copy.mp4")
        try Data("movie".utf8).write(to: localFile)

        MacAccountActions.signOut(store: model.session, client: stale)
        #expect(model.session.currentSession?.id == active.id)
        #expect(persistence.load() != nil)
        #expect(FileManager.default.fileExists(atPath: localFile.path))

        MacAccountActions.signOut(store: model.session, client: active.client)
        #expect(model.session.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(model.session.notice == nil)
        #expect(model.session.downloads == nil)
        #expect(downloads.isInvalidated)
        #expect(FileManager.default.fileExists(atPath: localFile.path))
    }
}
