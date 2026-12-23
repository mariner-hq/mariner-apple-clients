import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Isolated in-memory transport

final class MacAccountURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
        var beforeDelivery: (@Sendable () async -> Void)?

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            json: String = ""
        ) {
            self.status = status
            self.headers = headers
            body = Data(json.utf8)
            beforeDelivery = nil
        }

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            body: Data
        ) {
            self.status = status
            self.headers = headers
            self.body = body
            beforeDelivery = nil
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub
    static let sessionHeader = "X-Mariner-Mac-Account-Test-Stub"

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

    private final class PendingResponse: @unchecked Sendable {
        let runLoop = RunLoop.current
        weak var owner: MacAccountURLProtocol?

        init(_ owner: MacAccountURLProtocol) {
            self.owner = owner
        }

        func schedule(_ stub: Stub) {
            runLoop.perform {
                guard let owner = self.owner, owner.delivery?.isCancelled == false else { return }
                owner.deliver(stub)
            }
        }
    }

    private static let registry = Registry()
    private var delivery: Task<Void, Never>?

    fileprivate static func register(_ handler: @escaping Handler, for token: String) {
        registry.register(handler, for: token)
    }

    fileprivate static func unregister(_ token: String) {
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
            var handlerRequest = request
            handlerRequest.setValue(nil, forHTTPHeaderField: Self.sessionHeader)
            let stub = try handler(handlerRequest)
            if let beforeDelivery = stub.beforeDelivery {
                let pending = PendingResponse(self)
                delivery = Task {
                    await beforeDelivery()
                    guard !Task.isCancelled else { return }
                    pending.schedule(stub)
                }
            } else {
                deliver(stub)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func deliver(_ stub: Stub) {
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
    }

    override func stopLoading() {
        delivery?.cancel()
    }
}

final class MacAccountStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping MacAccountURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacAccountURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [
            MacAccountURLProtocol.sessionHeader: token,
        ]
        session = URLSession(configuration: configuration)
        MacAccountURLProtocol.register(handler, for: token)
    }

    func setHandler(_ handler: @escaping MacAccountURLProtocol.Handler) {
        MacAccountURLProtocol.register(handler, for: token)
    }

    func invalidate() async {
        MacAccountURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacAccountURLProtocol.unregister(token)
    }
}

final class MacAccountRequestLog: @unchecked Sendable {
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
                if let method {
                    return request.httpMethod == method
                }
                return true
            }
        }
    }

    func count(path: String, method: String? = nil) -> Int {
        requests(path: path, method: method).count
    }

    func first(path: String, method: String? = nil) -> URLRequest? {
        requests(path: path, method: method).first
    }
}

final class MacAccountBox<Value>: @unchecked Sendable {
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

struct MacAccountBarrier: Sendable {
    private let started = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()

    func hold(_ response: MacAccountURLProtocol.Stub) -> MacAccountURLProtocol.Stub {
        var stub = response
        stub.beforeDelivery = {
            started.continuation.finish()
            for await _ in released.stream {}
        }
        return stub
    }

    func waitForRequest() async {
        for await _ in started.stream {}
    }

    func release() {
        released.continuation.finish()
    }
}

func macAccountRequestBody(_ request: URLRequest) -> Data {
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

func macAccountJSONBody(_ request: URLRequest) -> [String: Any]? {
    guard let data = try? JSONSerialization.jsonObject(with: macAccountRequestBody(request))
        as? [String: Any]
    else { return nil }
    return data
}

// MARK: - Fixtures

let macAccountBaseURLString = "http://mariner.account.test:7797"

func macAccountBaseURL() throws -> URL {
    try #require(URL(string: macAccountBaseURLString))
}

func macAccountUser(
    id: String = "u1",
    username: String = "nour",
    displayName: String? = "Nour",
    isAdmin: Bool = false,
    profileID: String = "p1",
    profileDisplayName: String = "Nour",
    kind: String = "standard",
    avatarKey: String? = nil,
    maxContentRating: String? = nil,
    themeID: String? = nil
) -> User {
    User(
        id: id,
        username: username,
        displayName: displayName,
        isAdmin: isAdmin,
        profile: UserProfile(
            id: profileID,
            displayName: profileDisplayName,
            kind: kind,
            avatarKey: avatarKey,
            maxContentRating: maxContentRating,
            themeId: themeID
        )
    )
}

func macAccountProfileJSON(
    id: String = "p1",
    displayName: String,
    kind: String = "standard",
    avatarKey: String? = nil,
    maxContentRating: String? = nil,
    themeID: String? = nil
) -> String {
    var fields = [
        "\"id\":\"\(id)\"",
        "\"display_name\":\"\(displayName)\"",
        "\"kind\":\"\(kind)\"",
    ]
    if let avatarKey {
        fields.append("\"avatar_key\":\"\(avatarKey)\"")
    }
    if let maxContentRating {
        fields.append("\"max_content_rating\":\"\(maxContentRating)\"")
    }
    if let themeID {
        fields.append("\"theme_id\":\"\(themeID)\"")
    }
    return "{" + fields.joined(separator: ",") + "}"
}

func macAccountMeJSON(user: User = macAccountUser()) -> String {
    var fields = [
        "\"id\":\"\(user.id)\"",
        "\"username\":\"\(user.username)\"",
        "\"is_admin\":\(user.isAdmin ? "true" : "false")",
    ]
    if let displayName = user.displayName {
        fields.append("\"display_name\":\"\(displayName)\"")
    }
    let profile = macAccountProfileJSON(
        id: user.profile.id,
        displayName: user.profile.displayName,
        kind: user.profile.kind,
        avatarKey: user.profile.avatarKey,
        maxContentRating: user.profile.maxContentRating,
        themeID: user.profile.themeId
    )
    fields.append("\"profile\":\(profile)")
    return "{" + fields.joined(separator: ",") + "}"
}

func macAccountStatsJSON(
    completed: Int = 2,
    plays: Int = 3,
    watchedSeconds: Int = 7200,
    monthly: [(String, Int)] = [("2026-01", 3600), ("2026-02", 3600)]
) -> String {
    let entries = monthly.map { month, seconds in
        "{\"month\":\"\(month)\",\"watched_seconds\":\(seconds)}"
    }
    return """
    {"total_completed_items":\(completed),"total_plays":\(plays),"total_watched_seconds":\(watchedSeconds),"monthly":[\(entries.joined(separator: ","))]}
    """
}

func macAccountDeviceJSON(
    id: String,
    name: String?,
    platform: String? = "iOS",
    browser: String? = nil,
    activeSessions: Int = 1,
    sessions: Int = 1,
    lastSeen: Int = 1_700_000_000
) -> String {
    let nameValue = name.map { "\"\($0)\"" } ?? "null"
    let platformValue = platform.map { "\"\($0)\"" } ?? "null"
    let browserValue = browser.map { "\"\($0)\"" } ?? "null"
    return #"{"id":"\#(id)","kind":"web","label":null,"name":\#(nameValue),"platform":\#(platformValue),"browser":\#(browserValue),"active_session_count":\#(activeSessions),"session_count":\#(sessions),"last_seen_at":\#(lastSeen)}"#
}

func macAccountDeviceListJSON(_ entries: [String]) -> String {
    "[" + entries.joined(separator: ",") + "]"
}

func macAccountPreferenceJSON(
    key: String,
    value: String,
    source: String = "default",
    kind: String = "bool",
    section: String = "playback",
    options: [String] = [],
    hidden: Bool = false,
    min: Int? = nil,
    max: Int? = nil
) -> String {
    let minValue = min.map(String.init) ?? "null"
    let maxValue = max.map(String.init) ?? "null"
    let optionsValue = options.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"key":"\#(key)","value":\#(value),"source":"\#(source)","kind":"\#(kind)","section":"\#(section)","options":[\#(optionsValue)],"hidden":\#(hidden),"min":\#(minValue),"max":\#(maxValue)}"#
}

func macAccountPreferencesJSON(_ entries: [String]) -> String {
    "{\"preferences\":[" + entries.joined(separator: ",") + "]}"
}

func macAccountAppliedJSON(key: String, valueJSON: String, source: String = "profile") -> String {
    #"{"key":"\#(key)","value":\#(valueJSON),"source":"\#(source)","applied":true}"#
}

// MARK: - Session rig

@MainActor
struct MacAccountRig {
    let app: MacAppModel
    let settings: MacSettingsModel
    let persistence: InMemorySessionPersistence

    var store: SessionStore { app.session }

    init(
        stub: MacAccountStubSession,
        user: User = macAccountUser(),
        language: LanguageStore? = nil
    ) throws {
        let baseURL = try macAccountBaseURL()
        let persistence = InMemorySessionPersistence(
            initial: PersistedSession(
                serverURL: baseURL,
                token: "token-1",
                deviceToken: "dev-1",
                user: user
            )
        )
        let session = MacSyntheticSessionFactory.makeStore(
            persistence: persistence,
            session: stub.session,
            userAgent: "MacTests/1.0"
        )
        let app = MacAppModel(
            session: session,
            theme: ThemeStore(),
            language: language ?? LanguageStore(deviceLanguage: "en")
        )
        let settings = MacSettingsModel(language: app.language)
        settings.bind(to: session.currentSession)
        let previousHandler = session.onSessionChange
        session.onSessionChange = { oldSession, nextSession in
            previousHandler?(oldSession, nextSession)
            settings.bind(to: nextSession)
        }
        self.persistence = persistence
        self.app = app
        self.settings = settings
    }

    var active: SessionStore.Session? {
        app.session.currentSession
    }
}

// MARK: - Account profile, security and device tests
@Suite("Mac account profile and security", .timeLimit(.minutes(1)))
@MainActor
struct MacAccountProfileAndSecurityTests {
    @Test("profile edits trim the name, preserve or change avatar and update the session")
    func profileEdits() async throws {
        let log = MacAccountRequestLog()
        let storedName = MacAccountBox("Nour")
        let storedAvatar = MacAccountBox<String?>(nil)
        let failWrites = MacAccountBox(false)
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/profile", request.httpMethod == "PUT" {
                if failWrites.get() {
                    return .init(
                        status: 422,
                        json: #"{"code":"validation_error","message":"Name not allowed"}"#
                    )
                }
                let body = macAccountJSONBody(request)
                let name = body?["display_name"] as? String ?? ""
                let avatar = body?["avatar_key"] as? String
                storedName.set(name)
                storedAvatar.set(avatar)
                return .init(json: macAccountProfileJSON(
                    displayName: name,
                    avatarKey: avatar
                ))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let account = AccountStore()

        let saved = await MacAccountActions.saveProfile(
            displayName: "  Nour Updated  ",
            avatarKey: "38",
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(saved == .applied)
        #expect(account.profileError == nil)
        #expect(storedName.get() == "Nour Updated")
        #expect(storedAvatar.get() == "38")
        #expect(rig.store.currentSession?.user.profile.displayName == "Nour Updated")
        #expect(rig.store.currentSession?.user.profile.avatarKey == "38")
        #expect(rig.persistence.load()?.user.profile.displayName == "Nour Updated")
        #expect(rig.persistence.load()?.user.profile.avatarKey == "38")
        let put = try #require(log.first(path: "/api/v1/me/profile", method: "PUT"))
        #expect(put.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
        #expect(put.value(forHTTPHeaderField: "X-Mariner-Device") == "dev-1")

        let renamed = await MacAccountActions.saveProfile(
            displayName: "Nour Again",
            avatarKey: rig.store.currentSession?.user.profile.avatarKey,
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(renamed == .applied)
        #expect(storedName.get() == "Nour Again")
        #expect(storedAvatar.get() == "38")
        #expect(rig.store.currentSession?.user.profile.avatarKey == "38")

        let cleared = await MacAccountActions.saveProfile(
            displayName: "Nour Again",
            avatarKey: nil,
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(cleared == .applied)
        #expect(storedAvatar.get() == nil)
        #expect(rig.store.currentSession?.user.profile.avatarKey == nil)
        #expect(rig.persistence.load()?.user.profile.avatarKey == nil)

        let writesBeforeValidation = log.count(path: "/api/v1/me/profile", method: "PUT")
        let empty = await MacAccountActions.saveProfile(
            displayName: "   ",
            avatarKey: nil,
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(empty == .ignored)
        #expect(log.count(path: "/api/v1/me/profile", method: "PUT") == writesBeforeValidation)

        let stale = MarinerClient(baseURL: try macAccountBaseURL(), token: "stale-token")
        let staleResult = await MacAccountActions.saveProfile(
            displayName: "Stale",
            avatarKey: nil,
            account: account,
            store: rig.store,
            client: stale
        )
        #expect(staleResult == .ignored)
        #expect(log.count(path: "/api/v1/me/profile", method: "PUT") == writesBeforeValidation)
        #expect(rig.store.currentSession?.user.profile.displayName == "Nour Again")

        failWrites.set(true)
        let failed = await MacAccountActions.saveProfile(
            displayName: "Blocked",
            avatarKey: nil,
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(failed == .failed(AppStrings.english.errors.requestRejected))
        #expect(account.profileError == AppStrings.english.errors.requestRejected)
        #expect(rig.store.currentSession?.user.profile.displayName == "Nour Again")
        #expect(rig.persistence.load()?.user.profile.displayName == "Nour Again")
        #expect(rig.store.notice == nil)
    }

    @Test("profile update 401 expires only the current session and clears settings")
    func profileExpiry() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/profile" {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let account = AccountStore()
        let result = await MacAccountActions.saveProfile(
            displayName: "Nour Updated",
            avatarKey: nil,
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(result == .unauthorized)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
        #expect(rig.store.notice != nil)
        #expect(rig.settings.store == nil)

        let stale = await MacAccountActions.saveProfile(
            displayName: "After",
            avatarKey: nil,
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(stale == .ignored)
        #expect(log.count(path: "/api/v1/me/profile") == 1)
    }

    @Test("password change separates wrong-current-password 401 from expired sessions")
    func passwordChangeAuthSemantics() async throws {
        let log = MacAccountRequestLog()
        let mode = MacAccountBox("wrong")
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/password", request.httpMethod == "PUT" {
                switch mode.get() {
                case "wrong":
                    return .init(
                        status: 401,
                        json: #"{"code":"unauthorized","message":"invalid username or password"}"#
                    )
                case "short":
                    return .init(
                        status: 422,
                        json: #"{"code":"unprocessable_entity","message":"new password too short"}"#
                    )
                case "expired":
                    return .init(
                        status: 401,
                        json: #"{"code":"unauthorized","message":"authentication required"}"#
                    )
                default:
                    return .init(json: #"{"status":"password_changed"}"#)
                }
            }
            if path == "/api/v1/auth/me" {
                if mode.get() == "expired" {
                    return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
                }
                return .init(json: macAccountMeJSON())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let account = AccountStore()

        let rejected = await MacAccountActions.changePassword(
            currentPassword: "wrong",
            newPassword: "new-password",
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(rejected == .failed("invalid username or password"))
        #expect(account.passwordError == "invalid username or password")
        #expect(account.passwordNotice == nil)
        #expect(!account.authExpired)
        #expect(rig.store.currentSession?.id == active.id)
        #expect(rig.persistence.load() != nil)
        #expect(log.count(path: "/api/v1/me/password", method: "PUT") == 1)
        #expect(log.count(path: "/api/v1/auth/me") == 1)
        let probe = try #require(log.first(path: "/api/v1/auth/me"))
        #expect(probe.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
        let rejectedRequest = try #require(log.first(path: "/api/v1/me/password", method: "PUT"))
        let rejectedBody = try #require(macAccountJSONBody(rejectedRequest))
        #expect(rejectedBody["current_password"] as? String == "wrong")
        #expect(rejectedBody["new_password"] as? String == "new-password")

        mode.set("short")
        let short = await MacAccountActions.changePassword(
            currentPassword: "old",
            newPassword: "short",
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(short == .failed(AppStrings.english.errors.requestRejected))
        #expect(account.passwordError == AppStrings.english.errors.requestRejected)
        #expect(account.passwordNotice == nil)
        #expect(rig.store.currentSession != nil)
        #expect(log.count(path: "/api/v1/auth/me") == 1)

        let stale = MarinerClient(baseURL: try macAccountBaseURL(), token: "stale-token")
        let staleResult = await MacAccountActions.changePassword(
            currentPassword: "old",
            newPassword: "new-password",
            account: account,
            store: rig.store,
            client: stale
        )
        #expect(staleResult == .ignored)
        #expect(log.count(path: "/api/v1/me/password", method: "PUT") == 2)

        mode.set("success")
        let changed = await MacAccountActions.changePassword(
            currentPassword: "old",
            newPassword: "new-password",
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(changed == .applied)
        #expect(account.passwordError == nil)
        #expect(account.passwordNotice == AppStrings.forLocale(.en).account.passwordChanged)
        #expect(rig.store.currentSession?.id == active.id)

        mode.set("expired")
        let passwordWrites = log.count(path: "/api/v1/me/password", method: "PUT")
        let expired = await MacAccountActions.changePassword(
            currentPassword: "old",
            newPassword: "new-password",
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(expired == .unauthorized)
        #expect(account.authExpired)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
        #expect(rig.store.notice != nil)
        #expect(rig.settings.store == nil)
        #expect(log.count(path: "/api/v1/me/password", method: "PUT") == passwordWrites + 1)
        #expect(log.count(path: "/api/v1/auth/me") == 2)

        let empty = await MacAccountActions.changePassword(
            currentPassword: "",
            newPassword: "",
            account: AccountStore(),
            store: rig.store,
            client: active.client
        )
        #expect(empty == .ignored)
    }

    @Test("PIN unlock keeps wrong-PIN rejection session-local and expires only on a confirmed 401")
    func pinAuthSemantics() async throws {
        let log = MacAccountRequestLog()
        let expireSession = MacAccountBox(false)
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/auth/pin-override", request.httpMethod == "POST" {
                let pin = macAccountJSONBody(request)?["pin"] as? String
                if pin == "4321" {
                    return .init(status: 200, json: "")
                }
                return .init(status: 401, json: #"{"code":"unauthorized","message":"incorrect PIN"}"#)
            }
            if path == "/api/v1/auth/me" {
                if expireSession.get() {
                    return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
                }
                return .init(json: macAccountMeJSON())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(
            stub: stub,
            user: macAccountUser(maxContentRating: "PG-13")
        )
        let active = try #require(rig.active)
        let account = AccountStore()
        let english = AppStrings.forLocale(.en)

        let wrong = await MacAccountActions.unlockPin(
            "0000",
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(wrong == .failed(english.account.pinError))
        #expect(account.pinError == english.account.pinError)
        #expect(!account.authExpired)
        #expect(rig.store.currentSession?.id == active.id)
        #expect(rig.persistence.load() != nil)
        #expect(log.count(path: "/api/v1/auth/pin-override", method: "POST") == 1)
        #expect(log.count(path: "/api/v1/auth/me") == 1)
        let probe = try #require(log.first(path: "/api/v1/auth/me"))
        #expect(probe.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")

        let accepted = await MacAccountActions.unlockPin(
            "4321",
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(accepted == .applied)
        #expect(account.pinNotice == english.account.pinUnlocked)
        #expect(account.pinError == nil)
        #expect(rig.store.currentSession?.id == active.id)

        expireSession.set(true)
        let rejected = await MacAccountActions.unlockPin(
            "9999",
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(rejected == .unauthorized)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
        #expect(rig.store.notice != nil)
        #expect(rig.settings.store == nil)
        #expect(log.count(path: "/api/v1/auth/pin-override", method: "POST") == 3)
        #expect(log.count(path: "/api/v1/auth/me") == 2)
    }

    @Test("watch stats load with loading, preserved error and retry states")
    func statsFlow() async throws {
        let log = MacAccountRequestLog()
        let mode = MacAccountBox("held")
        let barrier = MacAccountBarrier()
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/me/stats", request.httpMethod == "GET" {
                switch mode.get() {
                case "held":
                    return barrier.hold(.init(json: macAccountStatsJSON(plays: 3)))
                case "error":
                    return .init(status: 422, json: #"{"code":"invalid","message":"stats failed"}"#)
                case "ok":
                    return .init(json: macAccountStatsJSON(completed: 4, plays: 7, watchedSeconds: 5400))
                case "refresh_error":
                    return .init(status: 422, json: #"{"code":"invalid","message":"refresh failed"}"#)
                default:
                    return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
                }
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let account = AccountStore()

        let firstLoad = Task {
            await MacAccountActions.loadStats(
                account: account,
                store: rig.store,
                client: active.client
            )
        }
        await barrier.waitForRequest()
        #expect(account.isLoadingStats)
        #expect(account.stats == nil)
        barrier.release()
        let firstResult = await firstLoad.value
        #expect(firstResult == .applied)
        #expect(!account.isLoadingStats)
        #expect(account.stats?.totalPlays == 3)
        #expect(account.statsError == nil)

        mode.set("error")
        let failed = await MacAccountActions.loadStats(
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(failed == .failed(AppStrings.english.errors.requestRejected))
        #expect(account.statsError == AppStrings.english.errors.requestRejected)
        #expect(account.stats?.totalPlays == 3)
        #expect(rig.store.currentSession?.id == active.id)

        mode.set("ok")
        let recovered = await MacAccountActions.loadStats(
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(recovered == .applied)
        #expect(account.stats?.totalPlays == 7)
        #expect(account.stats?.totalCompletedItems == 4)
        #expect(account.statsError == nil)

        mode.set("refresh_error")
        let refreshFailed = await MacAccountActions.loadStats(
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(refreshFailed == .failed(AppStrings.english.errors.requestRejected))
        #expect(account.stats?.totalPlays == 7)
        #expect(account.statsError == AppStrings.english.errors.requestRejected)
        #expect(rig.store.currentSession?.id == active.id)

        let stale = MarinerClient(baseURL: try macAccountBaseURL(), token: "stale-token")
        let staleResult = await MacAccountActions.loadStats(
            account: account,
            store: rig.store,
            client: stale
        )
        #expect(staleResult == .ignored)
        #expect(log.count(path: "/api/v1/me/stats") == 4)

        mode.set("expired")
        let expired = await MacAccountActions.loadStats(
            account: account,
            store: rig.store,
            client: active.client
        )
        #expect(expired == .unauthorized)
        #expect(account.authExpired)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
        #expect(rig.store.notice != nil)
        #expect(rig.settings.store == nil)
    }
}

@Suite("Mac account device management", .timeLimit(.minutes(1)))
@MainActor
struct MacAccountDeviceTests {
    private nonisolated func initialDevices() -> String {
        macAccountDeviceListJSON([
            macAccountDeviceJSON(
                id: "d1",
                name: "Living Room",
                platform: "webOS",
                browser: "TV",
                activeSessions: 2
            ),
            macAccountDeviceJSON(id: "d2", name: "Phone", platform: "iOS"),
            macAccountDeviceJSON(id: "d3", name: "Apple TV", platform: "tvOS"),
        ])
    }

    @Test("device loads, rename, merge and revoke refresh the authoritative server list")
    func deviceManagementFlow() async throws {
        let log = MacAccountRequestLog()
        let mode = MacAccountBox("initial")
        let lastPatch = MacAccountBox<[String: Any]?>(nil)
        let lastMerge = MacAccountBox<[String: Any]?>(nil)
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path == "/api/v1/me/devices", method == "GET" {
                switch mode.get() {
                case "renamed":
                    return .init(json: macAccountDeviceListJSON([
                        macAccountDeviceJSON(id: "d1", name: "Living Room", platform: "webOS", browser: "TV", activeSessions: 2),
                        macAccountDeviceJSON(id: "d2", name: "My Phone", platform: "iOS"),
                        macAccountDeviceJSON(id: "d3", name: "Apple TV", platform: "tvOS"),
                    ]))
                case "cleared":
                    return .init(json: macAccountDeviceListJSON([
                        macAccountDeviceJSON(id: "d1", name: "Living Room", platform: "webOS", browser: "TV", activeSessions: 2),
                        macAccountDeviceJSON(id: "d2", name: nil, platform: "iOS"),
                        macAccountDeviceJSON(id: "d3", name: "Apple TV", platform: "tvOS"),
                    ]))
                case "merged":
                    return .init(json: macAccountDeviceListJSON([
                        macAccountDeviceJSON(id: "d2", name: "My Phone", platform: "iOS", activeSessions: 3),
                        macAccountDeviceJSON(id: "d3", name: "Apple TV", platform: "tvOS"),
                    ]))
                case "revoked":
                    return .init(json: macAccountDeviceListJSON([
                        macAccountDeviceJSON(id: "d2", name: "My Phone", platform: "iOS", activeSessions: 3),
                    ]))
                default:
                    return .init(json: initialDevices())
                }
            }
            if path == "/api/v1/me/devices/d2", method == "PATCH" {
                lastPatch.set(macAccountJSONBody(request))
                let name = macAccountJSONBody(request)?["name"] as? String
                mode.set(name == nil ? "cleared" : "renamed")
                return .init(status: 204, body: Data())
            }
            if path == "/api/v1/me/devices/d1/merge", method == "POST" {
                lastMerge.set(macAccountJSONBody(request))
                mode.set("merged")
                return .init(status: 204, body: Data())
            }
            if path == "/api/v1/me/devices/d3/revoke", method == "POST" {
                mode.set("revoked")
                return .init(status: 204, body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let devices = DevicesStore()

        let loaded = await MacAccountActions.loadDevices(
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(loaded == .applied)
        #expect(devices.hasLoaded)
        #expect(devices.devices.map(\.id) == ["d1", "d2", "d3"])
        #expect(devices.devices.first?.displayName == "Living Room")
        #expect(devices.devices.first?.platformBrowserText == "webOS · TV")
        #expect(devices.devices.first?.activeSessionCount == 2)

        let renamed = await MacAccountActions.renameDevice(
            id: "d2",
            name: "  My Phone  ",
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(renamed == .applied)
        #expect(devices.devices.map(\.displayName) == ["Living Room", "My Phone", "Apple TV"])
        #expect(lastPatch.get()?["name"] as? String == "My Phone")
        let patch = try #require(log.first(path: "/api/v1/me/devices/d2", method: "PATCH"))
        #expect(patch.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")

        let cleared = await MacAccountActions.renameDevice(
            id: "d2",
            name: "   ",
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(cleared == .applied)
        let clearedName = try #require(lastPatch.get())
        #expect(clearedName["name"] == nil || clearedName["name"] is NSNull)

        let beforeSelfMerge = log.count(path: "/api/v1/me/devices/d2/merge", method: "POST")
        let selfMerge = await MacAccountActions.mergeDevice(
            id: "d2",
            into: "d2",
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(selfMerge == .ignored)
        #expect(log.count(path: "/api/v1/me/devices/d2/merge", method: "POST") == beforeSelfMerge)

        let merged = await MacAccountActions.mergeDevice(
            id: "d1",
            into: "d2",
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(merged == .applied)
        #expect(lastMerge.get()?["target_id"] as? String == "d2")
        #expect(devices.devices.map(\.id) == ["d2", "d3"])
        #expect(devices.devices.first?.activeSessionCount == 3)

        let revoked = await MacAccountActions.revokeDevice(
            id: "d3",
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(revoked == .applied)
        #expect(devices.devices.map(\.id) == ["d2"])
        let revokeRequest = try #require(log.first(path: "/api/v1/me/devices/d3/revoke"))
        #expect(revokeRequest.httpMethod == "POST")
        #expect(devices.errorMessage == nil && !devices.authExpired)
    }

    @Test("active device status does not repeat Last active and keeps relative wording otherwise")
    func deviceActivityWording() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func decode(_ json: String) throws -> UserDevice {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(UserDevice.self, from: Data(json.utf8))
        }
        let active = try decode(macAccountDeviceJSON(
            id: "active",
            name: "Phone",
            platform: "iOS",
            lastSeen: Int(now.timeIntervalSince1970) - 30
        ))
        let inactive = try decode(macAccountDeviceJSON(
            id: "idle",
            name: "TV",
            platform: "webOS",
            lastSeen: Int(now.timeIntervalSince1970) - 7200
        ))
        let strings = AppStrings.english
        let activeLabel = MacAccountDeviceActivity.label(
            for: active,
            strings: strings,
            now: now,
            locale: Locale(identifier: "en")
        )
        #expect(activeLabel == strings.account.activeNow)
        #expect(!activeLabel.contains(strings.account.lastActive))
        let inactiveLabel = MacAccountDeviceActivity.label(
            for: inactive,
            strings: strings,
            now: now,
            locale: Locale(identifier: "en")
        )
        #expect(inactiveLabel == inactive.lastActiveText(
            strings: strings,
            now: now,
            locale: Locale(identifier: "en")
        ))
        #expect(inactiveLabel.hasPrefix(strings.account.lastActive))
        for locale in AppLocale.allCases {
            let localized = AppStrings.forLocale(locale)
            #expect(
                MacAccountDeviceActivity.label(
                    for: active,
                    strings: localized,
                    now: now,
                    locale: locale.foundationLocale
                ) == localized.account.activeNow
            )
        }
    }

    @Test("device failures preserve the list and confirmed 401 expires only current sessions")
    func deviceFailuresAndExpiry() async throws {
        let log = MacAccountRequestLog()
        let mode = MacAccountBox("initial")
        let stub = MacAccountStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/me/devices", request.httpMethod == "GET" {
                return .init(json: macAccountDeviceListJSON([
                    macAccountDeviceJSON(id: "d1", name: "Living Room"),
                ]))
            }
            if path == "/api/v1/me/devices/d1", request.httpMethod == "PATCH" {
                switch mode.get() {
                case "failure":
                    return .init(status: 422, json: #"{"code":"invalid","message":"rename rejected"}"#)
                default:
                    return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
                }
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let devices = DevicesStore()
        _ = await MacAccountActions.loadDevices(
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(devices.devices.map(\.displayName) == ["Living Room"])

        let stale = MarinerClient(baseURL: try macAccountBaseURL(), token: "stale-token")
        let staleResult = await MacAccountActions.renameDevice(
            id: "d1",
            name: "Ignored",
            devices: devices,
            store: rig.store,
            client: stale
        )
        #expect(staleResult == .ignored)
        #expect(log.count(path: "/api/v1/me/devices/d1", method: "PATCH") == 0)

        mode.set("failure")
        let failed = await MacAccountActions.renameDevice(
            id: "d1",
            name: "Renamed",
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(failed == .failed(AppStrings.english.errors.requestRejected))
        #expect(devices.errorMessage == AppStrings.english.errors.requestRejected)
        #expect(devices.devices.map(\.displayName) == ["Living Room"])
        #expect(rig.store.currentSession?.id == active.id)

        mode.set("expired")
        let patchCount = log.count(path: "/api/v1/me/devices/d1", method: "PATCH")
        let expired = await MacAccountActions.renameDevice(
            id: "d1",
            name: "Renamed",
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(expired == .unauthorized)
        #expect(devices.authExpired)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
        #expect(rig.store.notice != nil)
        #expect(rig.settings.store == nil)
        #expect(log.count(path: "/api/v1/me/devices/d1", method: "PATCH") == patchCount + 1)
        #expect(log.count(path: "/api/v1/me/devices", method: "GET") == 1)

        let afterExpiry = await MacAccountActions.revokeDevice(
            id: "d1",
            devices: devices,
            store: rig.store,
            client: active.client
        )
        #expect(afterExpiry == .ignored)
        #expect(log.count(path: "/api/v1/me/devices/d1/revoke") == 0)
    }
}
@Suite("Mac explicit sign-out confirmation", .timeLimit(.minutes(1)))
@MainActor
struct MacAccountSignOutConfirmationTests {
    @Test("sign-out waits for explicit confirmation, cancel preserves the session and confirm is fenced")
    func explicitSignOutSemantics() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/auth/logout" {
                return .init(status: 204, body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        #expect(rig.store.downloads?.items.isEmpty == true)

        var confirmation = MacAccountSignOutConfirmation()
        #expect(!confirmation.isPresented)
        let unrequestedConfirm = confirmation.confirm(for: active.client)
        #expect(!unrequestedConfirm)
        confirmation.request(for: active.client)
        #expect(confirmation.isPresented)
        #expect(rig.store.currentSession?.id == active.id)
        #expect(rig.persistence.load() != nil)

        confirmation.cancel()
        #expect(!confirmation.isPresented)
        let cancelledConfirm = confirmation.confirm(for: active.client)
        #expect(!cancelledConfirm)
        #expect(rig.store.currentSession?.id == active.id)
        #expect(rig.persistence.load() != nil)
        #expect(rig.persistence.load()?.token == "token-1")

        let stale = MarinerClient(baseURL: try macAccountBaseURL(), token: "stale-token")
        confirmation.request(for: stale)
        let replacementConfirm = confirmation.confirm(for: active.client)
        #expect(!replacementConfirm)
        #expect(!confirmation.isPresented)

        confirmation.request(for: active.client)
        let confirmed = confirmation.confirm(for: active.client)
        #expect(confirmed)
        #expect(!confirmation.isPresented)
        let repeatedConfirm = confirmation.confirm(for: active.client)
        #expect(!repeatedConfirm)

        MacAccountActions.signOut(store: rig.store, client: stale)
        #expect(rig.store.currentSession?.id == active.id)
        #expect(rig.persistence.load() != nil)

        MacAccountActions.signOut(store: rig.store, client: active.client)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
        #expect(rig.store.notice == nil)
        #expect(rig.settings.store == nil)
    }

    @Test("expiry stays separate from explicit sign-out confirmation")
    func expiryStaysSeparate() async throws {
        let log = MacAccountRequestLog()
        let stub = MacAccountStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/auth/logout" {
                return .init(status: 204, body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }

        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)
        let confirmation = MacAccountSignOutConfirmation()
        #expect(!confirmation.isPresented)

        rig.store.handleUnauthorized(for: active.client)
        #expect(rig.store.currentSession == nil)
        #expect(rig.persistence.load() == nil)
        #expect(rig.store.notice != nil)
        #expect(rig.settings.store == nil)
        #expect(log.count(path: "/api/v1/auth/logout") == 0)
    }
}


private struct MacAccountLayoutProbeView: View {
    let rig: MacAccountRig
    let session: SessionStore.Session
    let locale: AppLocale
    @State private var devices = DevicesStore()

    var body: some View {
        MacAccountView(session: session)
            .environment(devices)
            .environment(rig.app.session)
            .environment(rig.app.theme)
            .environment(rig.app.language)
            .environment(rig.settings)
            .tint(MarinerPalette.accent)
            .environment(\.locale, locale.foundationLocale)
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: false))
            .marinerThemeContext(.marinerDark)
            .frame(width: 1000, height: 1000)
            .background(MarinerPalette.background)
    }
}

@Suite("Mac account settings layout", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacAccountSettingsLayoutTests {
    @Test("Easy Reading switch aligns to the trailing edge in left-to-right and right-to-left")
    func easyReadingToggleAlignment() async throws {
        let stub = MacAccountStubSession { request in
            switch request.url?.path {
            case "/api/v1/me/stats":
                return .init(json: macAccountStatsJSON())
            case "/api/v1/me/devices":
                return .init(json: macAccountDeviceListJSON([
                    macAccountDeviceJSON(id: "d1", name: "Phone", platform: "iOS"),
                ]))
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let rig = try MacAccountRig(stub: stub)
        let active = try #require(rig.active)

        for locale in [AppLocale.en, .ar] {
            let host = MacHostedAXHost(
                root: MacAccountLayoutProbeView(rig: rig, session: active, locale: locale),
                size: CGSize(width: 1000, height: 1000)
            )
            defer { host.tearDown() }
            try await macHostedAXWait("Easy Reading switch \(locale.rawValue)") {
                host.frame(label: AppStrings.forLocale(locale).meta.easyReading, role: "AXCheckBox") != nil
            }
            try await host.settle()
            let windowFrame = try #require(host.windowFrame())
            let toggleFrame = try #require(
                host.frame(label: AppStrings.forLocale(locale).meta.easyReading, role: "AXCheckBox")
            )
            #expect(toggleFrame.width >= 44)
            let relativeMidX = toggleFrame.midX - windowFrame.minX
            if locale == .en {
                #expect(relativeMidX > 700)
            } else {
                #expect(relativeMidX < 300)
            }
        }
    }
}
