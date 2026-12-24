import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
@testable import MarinerKit
import SwiftUI
import Synchronization
import Testing
@testable import MarinerMac

// MARK: - Stub session teardown

/// Drains main-actor cancellation work and in-flight stub URLSession tasks
/// before cancelling a test session. Creating a task in an invalidated
/// URLSession raises an Objective-C exception that Swift cannot catch, so
/// hosted SwiftUI hosts must finish tearing down and cancelling their view
/// tasks before a test stub session is invalidated.
@MainActor
enum MacTestTeardown {
    static func drainAndInvalidate(
        _ session: URLSession,
        timeout: Duration = .seconds(2)
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        // Let SwiftUI process host removal and cancel its view tasks.
        do {
            try await Task.sleep(for: .milliseconds(20))
        } catch {
            session.invalidateAndCancel()
            return
        }
        var quietSamples = 0
        while clock.now < deadline {
            let tasks = await session.allTasks
            if tasks.isEmpty {
                quietSamples += 1
                if quietSamples >= 3 { break }
            } else {
                quietSamples = 0
            }
            do {
                try await Task.sleep(for: .milliseconds(15))
            } catch {
                break
            }
        }
        session.invalidateAndCancel()
    }
}

// MARK: - Isolated synthetic session storage

private struct MacSyntheticSessionStorage: Sendable {
    let root: URL
    let defaultsSuiteName: String
}

private let macSyntheticSessionStorages = Mutex<[MacSyntheticSessionStorage]>([])

private func macSyntheticSessionCleanupAtExit() {
    let storages = macSyntheticSessionStorages.withLock { storage in
        defer { storage.removeAll() }
        return storage
    }
    for storage in storages {
        UserDefaults(suiteName: storage.defaultsSuiteName)?
            .removePersistentDomain(forName: storage.defaultsSuiteName)
        try? FileManager.default.removeItem(at: storage.root)
    }
}

private let macSyntheticSessionCleanupRegistration: Void = {
    atexit(macSyntheticSessionCleanupAtExit)
}()

/// Builds a synthetic session store with in-memory persistence, a throwaway
/// offline downloads root and an isolated defaults suite, so sign-out and
/// restore tests never touch the real downloads tree or standard defaults.
/// Each store gets unique temporary storage that is removed at process exit.
@MainActor
enum MacSyntheticSessionFactory {
    static func makeStore(
        persistence: any SessionPersistence,
        session: URLSession,
        userAgent: String = MarinerClient.defaultUserAgent,
        enrichmentPolicy: LocalItemEnrichmentStore.Policy = .standard
    ) -> SessionStore {
        _ = macSyntheticSessionCleanupRegistration
        let identifier = UUID().uuidString
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mariner-mac-synthetic-\(identifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suiteName = "com.marinerhq.marinermac.tests.synthetic.\(identifier)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("Could not create isolated synthetic test defaults suite")
        }
        defaults.removePersistentDomain(forName: suiteName)
        macSyntheticSessionStorages.withLock { storage in
            storage.append(MacSyntheticSessionStorage(root: root, defaultsSuiteName: suiteName))
        }
        let offline = SessionDownloads(root: root, defaults: defaults)
        return SessionStore(
            persistence: persistence,
            session: session,
            userAgent: userAgent,
            offline: offline,
            enrichmentPolicy: enrichmentPolicy
        )
    }
}

// MARK: - Isolated local network stubs

final class MacPartyURLProtocol: URLProtocol {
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
            headers: [String: String] = ["Content-Type": "text/event-stream"],
            text: String
        ) {
            self.status = status
            self.headers = headers
            body = Data(text.utf8)
        }

        init(status: Int) {
            self.status = status
            headers = [:]
            body = Data()
        }

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/octet-stream"],
            body: Data
        ) {
            self.status = status
            self.headers = headers
            self.body = body
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Response
    private static let tokenHeader = "X-Mariner-Mac-Party-Stub"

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

private final class MacPartyHandlerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: MacPartyURLProtocol.Handler

    init(_ handler: @escaping MacPartyURLProtocol.Handler) {
        self.handler = handler
    }

    func set(_ handler: @escaping MacPartyURLProtocol.Handler) {
        lock.withLock { self.handler = handler }
    }

    func call(_ request: URLRequest) throws -> MacPartyURLProtocol.Response {
        let current = lock.withLock { handler }
        return try current(request)
    }
}

final class MacPartyStubSession: @unchecked Sendable {
    let session: URLSession
    private let token: String
    private let box: MacPartyHandlerBox

    init(handler: @escaping MacPartyURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let box = MacPartyHandlerBox(handler)
        self.box = box
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacPartyURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [Self.tokenHeader: token]
        session = URLSession(configuration: configuration)
        MacPartyURLProtocol.register(box.call, for: token)
    }

    private static let tokenHeader = "X-Mariner-Mac-Party-Stub"

    func setHandler(_ handler: @escaping MacPartyURLProtocol.Handler) {
        box.set(handler)
    }

    func invalidate() async {
        MacPartyURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacPartyURLProtocol.unregister(token)
    }
}

struct MacPartyRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    init(_ request: URLRequest) {
        method = request.httpMethod ?? "GET"
        path = request.url?.path ?? ""
        var fields = request.allHTTPHeaderFields ?? [:]
        fields = fields.filter {
            $0.key.caseInsensitiveCompare("X-Mariner-Mac-Party-Stub") != .orderedSame
        }
        headers = fields
        body = macPartyRequestBody(request)
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    var jsonObject: [String: Any]? {
        try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    }
}

final class MacPartyRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MacPartyRequest] = []

    var requests: [MacPartyRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        let recorded = MacPartyRequest(request)
        lock.withLock { storage.append(recorded) }
    }

    func requests(path: String, method: String? = nil) -> [MacPartyRequest] {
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

func macPartyRequestBody(_ request: URLRequest) -> Data {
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

let macPartyBaseURLString = "http://mariner.party.test:7797"

func macPartyUser(
    id: String = "u1",
    username: String = "ada",
    displayName: String = "Ada",
    kind: String = "standard"
) -> User {
    User(
        id: id,
        username: username,
        displayName: displayName,
        isAdmin: false,
        profile: UserProfile(id: "profile-\(id)", displayName: displayName, kind: kind)
    )
}

func macPartyUserJSON(
    id: String = "u1",
    username: String = "ada",
    displayName: String = "Ada",
    kind: String = "standard"
) -> String {
    #"{"id":"\#(id)","username":"\#(username)","display_name":"\#(displayName)","is_admin":false,"profile":{"id":"profile-\#(id)","display_name":"\#(displayName)","kind":"\#(kind)"}}"#
}

@MainActor
func macPartyMakeSession(
    stub: MacPartyStubSession,
    user: User = macPartyUser(),
    token: String = "party-token",
    deviceToken: String? = "party-device",
    enrichmentPolicy: LocalItemEnrichmentStore.Policy = .standard
) throws -> (SessionStore, SessionStore.Session) {
    let baseURL = try #require(URL(string: macPartyBaseURLString))
    let persistence = InMemorySessionPersistence(
        initial: PersistedSession(
            serverURL: baseURL,
            token: token,
            deviceToken: deviceToken,
            user: user
        )
    )
    let store = MacSyntheticSessionFactory.makeStore(
        persistence: persistence,
        session: stub.session,
        userAgent: "MarinerMacPartyTests/1.0",
        enrichmentPolicy: enrichmentPolicy
    )
    let active = try #require(store.currentSession)
    return (store, active)
}

func macPartyJSONString(_ object: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
}

func macPartyMemberObject(
    userId: String = "u-host",
    displayName: String = "Nora",
    avatarKey: String? = nil
) -> [String: Any] {
    var object: [String: Any] = ["user_id": userId, "display_name": displayName]
    object["avatar_key"] = avatarKey ?? NSNull()
    return object
}

func macPartySeatObject(
    userId: String = "u-host",
    displayName: String = "Nora",
    ready: Bool = true,
    connected: Bool = true,
    avatarKey: String? = nil
) -> [String: Any] {
    var object: [String: Any] = [
        "user_id": userId,
        "display_name": displayName,
        "ready": ready,
        "connected": connected,
    ]
    object["avatar_key"] = avatarKey ?? NSNull()
    return object
}

func macPartyChatObject(
    id: Int,
    kind: String = "text",
    userId: String = "u-host",
    displayName: String = "Nora",
    body: String = "Hi",
    avatarKey: String? = nil
) -> [String: Any] {
    var object: [String: Any] = [
        "id": id,
        "kind": kind,
        "user_id": userId,
        "display_name": displayName,
        "body": body,
    ]
    object["avatar_key"] = avatarKey ?? NSNull()
    return object
}

func macPartySessionObject(
    id: String = "s1",
    startSeconds: Double = 0,
    tierNames: [String] = ["720p"],
    subtitleTrackId: String? = nil
) -> [String: Any] {
    [
        "session_id": id,
        "session_start_seconds": startSeconds,
        "tier_names": tierNames,
        "subtitle_track_id": subtitleTrackId ?? NSNull(),
    ]
}

func macPartyTransportObject(
    playing: Bool = true,
    positionSeconds: Double = 0,
    pausedBy: [String: Any]? = nil,
    session: [String: Any]? = nil
) -> [String: Any] {
    [
        "playing": playing,
        "position_seconds": positionSeconds,
        "paused_by": pausedBy ?? NSNull(),
        "session": session ?? NSNull(),
    ]
}

func macPartyDetailObject(
    id: String = "p1",
    itemId: String = "m1",
    itemTitle: String = "Arrival",
    posterUrl: String = "/api/v1/items/m1/images/poster",
    state: String = "lobby",
    createdBy: [String: Any] = macPartyMemberObject(),
    seats: [[String: Any]] = [macPartySeatObject()],
    durationSeconds: Double = 600,
    recentChat: [[String: Any]] = [],
    transport: [String: Any]? = nil
) -> [String: Any] {
    [
        "id": id,
        "item_id": itemId,
        "item_title": itemTitle,
        "poster_url": posterUrl,
        "state": state,
        "created_by": createdBy,
        "seats": seats,
        "duration_seconds": durationSeconds,
        "recent_chat": recentChat,
        "transport": transport ?? NSNull(),
    ]
}

func macPartySummaryObject(
    id: String = "p1",
    itemId: String = "m1",
    itemTitle: String = "Arrival",
    posterUrl: String = "/api/v1/items/m1/images/poster",
    state: String = "lobby",
    seatCount: Int = 2,
    createdByName: String = "Nora",
    createdByAvatarKey: String? = nil
) -> [String: Any] {
    [
        "id": id,
        "item_id": itemId,
        "item_title": itemTitle,
        "poster_url": posterUrl,
        "state": state,
        "seat_count": seatCount,
        "created_by_name": createdByName,
        "created_by_avatar_key": createdByAvatarKey ?? NSNull(),
    ]
}

func macPartyDetailJSON(
    id: String = "p1",
    itemId: String = "m1",
    itemTitle: String = "Arrival",
    posterUrl: String = "/api/v1/items/m1/images/poster",
    state: String = "lobby",
    createdBy: [String: Any] = macPartyMemberObject(),
    seats: [[String: Any]] = [macPartySeatObject()],
    durationSeconds: Double = 600,
    recentChat: [[String: Any]] = [],
    transport: [String: Any]? = nil
) throws -> String {
    try macPartyJSONString(
        macPartyDetailObject(
            id: id,
            itemId: itemId,
            itemTitle: itemTitle,
            posterUrl: posterUrl,
            state: state,
            createdBy: createdBy,
            seats: seats,
            durationSeconds: durationSeconds,
            recentChat: recentChat,
            transport: transport
        )
    )
}

func macPartySummariesJSON(_ summaries: [[String: Any]]) throws -> String {
    try macPartyJSONString(summaries)
}

func macPartySSEEvent(_ event: [String: Any]) throws -> String {
    "data: \(try macPartyJSONString(event))\n\n"
}

func macPartyMovieJSON(
    id: String = "m1",
    title: String = "Arrival",
    libraryId: String = "movies",
    missing: Int? = nil
) throws -> String {
    var object: [String: Any] = [
        "id": id,
        "library_id": libraryId,
        "title": title,
        "year": 2016,
        "favorited": false,
        "runtime": 116,
    ]
    if let missing { object["missing_since"] = missing }
    return try macPartyJSONString(object)
}

let macPartyTechnicalJSON = #"{"probe_state":"ok","audio_tracks":[],"summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":600}}"#

func macPartyHomeJSON(
    libraries: [[String: Any]] = [
        [
            "id": "movies",
            "name": "Movies",
            "type": "movie",
            "path": "/media/movies",
            "scan_status": "idle",
            "item_count": 2,
        ],
    ],
    featured: [[String: Any]] = [],
    continueWatching: [[String: Any]] = [],
    upNext: [[String: Any]] = [],
    favorites: [[String: Any]] = [],
    recentlyAdded: [[String: Any]] = []
) throws -> String {
    try macPartyJSONString([
        "libraries": libraries,
        "featured": featured,
        "continue_watching": continueWatching,
        "up_next": upNext,
        "favorites": favorites,
        "recently_added": recentlyAdded,
    ])
}

func macPartyMovieObject(
    id: String = "m1",
    title: String = "Arrival",
    libraryId: String = "movies",
    year: Int? = 2016,
    position: Double? = nil,
    duration: Double? = nil,
    missing: Int? = nil
) -> [String: Any] {
    var object: [String: Any] = [
        "id": id,
        "library_id": libraryId,
        "title": title,
        "favorited": false,
    ]
    if let year { object["year"] = year }
    if let position { object["position_seconds"] = position }
    if let duration { object["duration_seconds"] = duration }
    if let missing { object["missing_since"] = missing }
    return object
}

// MARK: - Playback engine doubles

@MainActor
final class MacPartyFakePlayer: PlaybackPlayer {
    var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    var currentTimeSeconds: Double = 0
    var itemDurationSeconds: Double = 0
    var hasItem = false
    var isExternalPlaybackAllowed = false
    var supportsPlaybackRate = true
    var supportsPlaybackQualityPreference = true
    var supportsAudioTrackSelection = true
    var installed: [(url: URL, headers: [String: String])] = []
    var playCalls = 0
    var pauseCalls = 0
    var clearCalls = 0
    var seekCalls: [Double] = []
    var seekNowCalls: [Double] = []
    var volumeCalls: [Float] = []
    var setRateCalls: [Double] = []

    func install(url: URL, headers: [String: String]) {
        hasItem = true
        installed.append((url, headers))
    }

    func clearItem() {
        hasItem = false
        clearCalls += 1
    }

    func play() {
        playCalls += 1
    }

    func pause() {
        pauseCalls += 1
    }

    func seek(toSeconds seconds: Double) async {
        seekCalls.append(seconds)
        currentTimeSeconds = seconds
    }

    func seekNow(toSeconds seconds: Double) {
        seekNowCalls.append(seconds)
        currentTimeSeconds = seconds
    }

    func setVolume(_ volume: Float) {
        volumeCalls.append(volume)
    }

    func setPlaybackRate(_ rate: Double) {
        setRateCalls.append(rate)
    }

    func applyPlaybackQualityPreference(_ cap: PlaybackQualityCap?) {}

    func loadAudioOptions() async -> PlaybackAudioSelection? { nil }

    func selectAudioOption(_ id: String) -> PlaybackAudioApplyOutcome { .unavailable }

    func assetDurationSeconds(for url: URL) async -> Double? { nil }
}

@MainActor
final class MacPartyFakeService: PlaybackService {
    var headers: [String: String] = [:]
    var waitPaths: [String] = []
    var waitError: Error?
    var resolvedBaseURL: URL? = URL(string: "http://mariner.party.test")
    var endCalls: [(sessionId: String, clientSessionId: String)] = []
    var savedStates: [(itemId: String, position: Double, duration: Double)] = []

    func streamURL(itemId: String) -> URL? { nil }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        throw MarinerError.invalidResponse
    }

    func waitForPlaylist(path: String) async throws {
        waitPaths.append(path)
        if let waitError { throw waitError }
    }

    func resolvedURL(forPath path: String) -> URL? {
        guard let resolvedBaseURL else { return nil }
        return URL(string: path, relativeTo: resolvedBaseURL)?.absoluteURL
    }

    func mediaRequestHeaders() -> [String: String] {
        headers
    }

    func endHlsSession(sessionId: String, clientSessionId: String) async throws {
        endCalls.append((sessionId, clientSessionId))
    }

    func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws {
        savedStates.append((itemId, position, duration))
    }
}

// MARK: - Hosted view and rendering helpers

struct MacPartyAXSnapshot {
    let strings: [String]

    func contains(_ text: String) -> Bool {
        strings.contains { $0.contains(text) }
    }
}

private func macPartyAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macPartyAXCollectStrings(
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
        if let text = macPartyAXAttribute(element, attribute) as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                strings.append(trimmed)
            }
        }
    }
    if let children = macPartyAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macPartyAXCollectStrings(child, depth: depth + 1, into: &strings)
        }
    }
}

private func macPartyAXMatchesLabel(_ element: AXUIElement, label: String) -> Bool {
    let attributes = [
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
    ]
    for attribute in attributes {
        if let text = macPartyAXAttribute(element, attribute) as? String,
           text.trimmingCharacters(in: .whitespacesAndNewlines) == label
        {
            return true
        }
    }
    return false
}

private func macPartyAXFind(
    _ element: AXUIElement,
    label: String,
    depth: Int = 0
) -> AXUIElement? {
    guard depth < 18 else { return nil }
    if macPartyAXMatchesLabel(element, label: label) {
        return element
    }
    if let children = macPartyAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macPartyAXFind(child, label: label, depth: depth + 1) {
                return found
            }
        }
    }
    return nil
}

private func macPartyAXDialogs(in element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
    guard depth < 18 else { return [] }
    let role = macPartyAXAttribute(element, kAXRoleAttribute) as? String
    let subrole = macPartyAXAttribute(element, kAXSubroleAttribute) as? String
    if role == kAXSheetRole || subrole == kAXDialogSubrole || subrole == kAXSystemDialogSubrole {
        return [element]
    }
    guard let children = macPartyAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] else {
        return []
    }
    return children.flatMap { macPartyAXDialogs(in: $0, depth: depth + 1) }
}

private func macPartyAXButtons(
    in element: AXUIElement,
    matching label: String,
    depth: Int = 0
) -> [AXUIElement] {
    guard depth < 18 else { return [] }
    var matches: [AXUIElement] = []
    let role = macPartyAXAttribute(element, kAXRoleAttribute) as? String
    if role == kAXButtonRole, macPartyAXMatchesLabel(element, label: label) {
        matches.append(element)
    }
    if let children = macPartyAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            matches.append(contentsOf: macPartyAXButtons(in: child, matching: label, depth: depth + 1))
        }
    }
    return matches
}

private func macPartyAXFrame(_ element: AXUIElement) -> CGRect? {
    guard let position = macPartyAXAttribute(element, kAXPositionAttribute),
          let size = macPartyAXAttribute(element, kAXSizeAttribute)
    else { return nil }
    var point = CGPoint.zero
    var dimensions = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
          AXValueGetValue(size as! AXValue, .cgSize, &dimensions)
    else { return nil }
    return CGRect(origin: point, size: dimensions)
}

private func macPartyAXIsEnabledAndVisible(_ element: AXUIElement) -> Bool {
    guard macPartyAXAttribute(element, kAXEnabledAttribute) as? Bool == true,
          let frame = macPartyAXFrame(element)
    else { return false }
    return frame.width > 0 && frame.height > 0
}

private func macPartyAXFindIdentifier(
    _ element: AXUIElement,
    identifier: String,
    depth: Int = 0
) -> AXUIElement? {
    guard depth < 18 else { return nil }
    if let value = macPartyAXAttribute(element, kAXIdentifierAttribute) as? String,
       value == identifier
    {
        return element
    }
    if let children = macPartyAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macPartyAXFindIdentifier(
                child,
                identifier: identifier,
                depth: depth + 1
            ) {
                return found
            }
        }
    }
    return nil
}

struct MacPartyTimeout: Error, CustomStringConvertible {
    let description: String

    var body: String { description }
}

extension MacPartyTimeout: LocalizedError {
    var errorDescription: String? { description }
}

@MainActor
func macPartyWait(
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
    throw MacPartyTimeout(description: "Timed out waiting for \(description)")
}

struct MacPartyBitmap {
    let pixelWidth: Int
    let pixelHeight: Int
    let png: Data
    let distinctColors: Int
}

@MainActor
final class MacPartyHost<Content: View> {
    private let window: NSWindow
    private let hosting: NSHostingView<Content>
    private let identifier: String

    init(root: Content, size: CGSize, acceptsKeyboard: Bool = false) {
        let identifier = "MarinerMacParty-\(UUID().uuidString)"
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: acceptsKeyboard ? [.titled] : [.borderless],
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
        if acceptsKeyboard { window.makeKey() }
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

    func scrollViews() -> [NSScrollView] {
        var found: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView {
                found.append(scroll)
            }
            for subview in view.subviews {
                visit(subview)
            }
        }
        visit(hosting)
        return found
    }

    /// Scrolls the tallest vertical scroll view to a fraction of its range
    /// (0 = top, 1 = bottom), preserving direction for flipped document views.
    @discardableResult
    func scrollVertically(toFraction fraction: CGFloat) -> Bool {
        let vertical = scrollViews()
            .filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 20 }
            .max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        guard let vertical, let document = vertical.documentView else { return false }
        let maxOffset = max(0, document.frame.height - vertical.contentView.bounds.height)
        let clamped = min(max(fraction, 0), 1)
        let offset = maxOffset * clamped
        let target = document.isFlipped ? offset : maxOffset - offset
        let clip = vertical.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        vertical.reflectScrolledClipView(clip)
        layout()
        return true
    }

    func horizontalScrollViews() -> [NSScrollView] {
        scrollViews().filter {
            ($0.documentView?.frame.width ?? 0) > $0.contentView.bounds.width + 20
        }
    }

    @discardableResult
    func scrollHorizontally(at index: Int, toFraction fraction: CGFloat) -> Bool {
        let rails = horizontalScrollViews()
        guard rails.indices.contains(index),
              let document = rails[index].documentView
        else { return false }
        let scroll = rails[index]
        let maxOffset = max(0, document.frame.width - scroll.contentView.bounds.width)
        let clamped = min(max(fraction, 0), 1)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: maxOffset * clamped, y: clip.bounds.origin.y))
        scroll.reflectScrolledClipView(clip)
        layout()
        return true
    }

    private func applicationWindow() -> AXUIElement? {
        let application = AXUIElementCreateApplication(getpid())
        guard let windows = macPartyAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]
        else { return nil }
        for window in windows {
            let windowIdentifier = macPartyAXAttribute(window, kAXIdentifierAttribute) as? String
            let windowTitle = macPartyAXAttribute(window, kAXTitleAttribute) as? String
            if windowIdentifier == identifier || windowTitle == identifier {
                return window
            }
        }
        return nil
    }

    private func applicationRoots() -> [AXUIElement] {
        let application = AXUIElementCreateApplication(getpid())
        guard let windows = macPartyAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]
        else { return [] }
        var roots = windows
        for window in windows {
            if let sheets = macPartyAXAttribute(window, "AXSheets") as? [AXUIElement] {
                roots.append(contentsOf: sheets)
            }
        }
        return roots
    }

    func accessibilitySnapshotIncludingSheets() -> MacPartyAXSnapshot {
        var strings: [String] = []
        for root in applicationRoots() {
            macPartyAXCollectStrings(root, into: &strings)
        }
        return MacPartyAXSnapshot(strings: strings)
    }

    /// The presenting Account button and its confirmation share the same label.
    /// macOS exposes the confirmation sheet inside the presenting window tree
    /// rather than at the top level, so scope the match to the current dialog
    /// and require exactly one enabled, visible confirmation button.
    func pressInConfirmation(label: String) -> Bool {
        var dialogs: [AXUIElement] = []
        for root in applicationRoots() {
            for dialog in macPartyAXDialogs(in: root)
            where !dialogs.contains(where: { CFEqual($0, dialog) }) {
                dialogs.append(dialog)
            }
        }
        guard !dialogs.isEmpty else { return false }
        let focused = dialogs.filter {
            macPartyAXAttribute($0, kAXFocusedAttribute) as? Bool == true
        }
        let current: AXUIElement
        if focused.count == 1 {
            current = focused[0]
        } else if dialogs.count == 1 {
            current = dialogs[0]
        } else {
            return false
        }
        let candidates = macPartyAXButtons(in: current, matching: label)
            .filter(macPartyAXIsEnabledAndVisible)
        guard candidates.count == 1 else { return false }
        return AXUIElementPerformAction(candidates[0], kAXPressAction as CFString) == .success
    }

    func pressInApplication(label: String) -> Bool {
        for root in applicationRoots() {
            guard let element = macPartyAXFind(root, label: label) else { continue }
            if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
                return true
            }
        }
        return false
    }

    func isEnabledInApplication(label: String) -> Bool? {
        for root in applicationRoots() {
            guard let element = macPartyAXFind(root, label: label),
                  let value = macPartyAXAttribute(element, kAXEnabledAttribute) as? Bool
            else { continue }
            return value
        }
        return nil
    }

    var firstResponder: NSResponder? {
        window.firstResponder
    }

    var hasAccessibilityWindow: Bool {
        applicationWindow() != nil
    }

    func accessibilitySnapshot() -> MacPartyAXSnapshot {
        guard let window = applicationWindow() else {
            return MacPartyAXSnapshot(strings: [])
        }
        var strings: [String] = []
        macPartyAXCollectStrings(window, into: &strings)
        return MacPartyAXSnapshot(strings: strings)
    }

    func focus(label: String) -> Bool {
        guard let root = applicationWindow(),
              let element = macPartyAXFind(root, label: label) else { return false }
        return AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    func isFocused(label: String) -> Bool {
        guard let root = applicationWindow(),
              let element = macPartyAXFind(root, label: label) else { return false }
        return macPartyAXAttribute(element, kAXFocusedAttribute) as? Bool == true
    }

    func sendKey(_ characters: String, code: UInt16) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try #require(NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: code == 125 ? [.function, .numericPad] : [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            ))
            window.sendEvent(event)
        }
    }

    func press(label: String) -> Bool {
        guard let window = applicationWindow(),
              let element = macPartyAXFind(window, label: label)
        else { return false }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    func press(identifier: String) -> Bool {
        guard let window = applicationWindow(),
              let element = macPartyAXFindIdentifier(window, identifier: identifier)
        else { return false }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    func exists(identifier: String) -> Bool {
        guard let window = applicationWindow() else { return false }
        return macPartyAXFindIdentifier(window, identifier: identifier) != nil
    }

    func isEnabled(label: String) -> Bool? {
        guard let window = applicationWindow(),
              let element = macPartyAXFind(window, label: label),
              let value = macPartyAXAttribute(element, kAXEnabledAttribute) as? Bool
        else { return nil }
        return value
    }

    func frame(label: String) -> CGRect? {
        guard let axWindow = applicationWindow(),
              let element = macPartyAXFind(axWindow, label: label),
              let position = macPartyAXAttribute(element, kAXPositionAttribute),
              let size = macPartyAXAttribute(element, kAXSizeAttribute)
        else { return nil }
        return macPartyAXRect(position: position, size: size)
    }

    func frame(identifier: String) -> CGRect? {
        guard let axWindow = applicationWindow(),
              let element = macPartyAXFindIdentifier(axWindow, identifier: identifier),
              let position = macPartyAXAttribute(element, kAXPositionAttribute),
              let size = macPartyAXAttribute(element, kAXSizeAttribute)
        else { return nil }
        return macPartyAXRect(position: position, size: size)
    }

    func windowAXFrame() -> CGRect? {
        guard let axWindow = applicationWindow(),
              let position = macPartyAXAttribute(axWindow, kAXPositionAttribute),
              let size = macPartyAXAttribute(axWindow, kAXSizeAttribute)
        else { return nil }
        return macPartyAXRect(position: position, size: size)
    }

    private func macPartyAXRect(position: Any, size: Any) -> CGRect? {
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions)
        else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    /// Sends a real left click through the window's hit testing, so tests can
    /// verify decorative subviews do not intercept button or card actions.
    func click(at point: NSPoint) {
        sendClick(at: point, clickCount: 1, eventStart: 1, timestamp: ProcessInfo.processInfo.systemUptime)
    }

    /// Sends a real double click through the window's hit testing.
    func doubleClick(at point: NSPoint) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        sendClick(at: point, clickCount: 1, eventStart: 1, timestamp: timestamp)
        sendClick(at: point, clickCount: 2, eventStart: 3, timestamp: timestamp + 0.05)
    }

    private func sendClick(
        at point: NSPoint,
        clickCount: Int,
        eventStart: Int,
        timestamp: TimeInterval
    ) {
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: point,
            modifierFlags: [],
            timestamp: timestamp,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: eventStart,
            clickCount: clickCount,
            pressure: 1
        ), let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: point,
            modifierFlags: [],
            timestamp: timestamp + 0.01,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: eventStart + 1,
            clickCount: clickCount,
            pressure: 0
        ) else { return }
        window.sendEvent(down)
        window.sendEvent(up)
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

/// Verifies the compact volume panel sits above the timeline and time labels,
/// clears every transport control and stays inside the window bounds.
@MainActor
func macAssertVolumePanelGeometry<Content: View>(
    host: MacPartyHost<Content>,
    strings: AppStrings,
    locale: AppLocale,
    elapsedText: String,
    totalText: String,
    transportLabels: [String],
    volumeButtonFrame: CGRect,
    configuration: String
) throws {
    let window = try #require(host.windowAXFrame(), "\(configuration): missing window frame")
    let panel = try #require(
        host.frame(identifier: MacPlayerVolumePanel.accessibilityIdentifier),
        "\(configuration): missing volume panel frame"
    )
    let seek = try #require(
        host.frame(label: strings.player.seek),
        "\(configuration): missing timeline seek frame"
    )
    let elapsed = try #require(
        host.frame(label: elapsedText),
        "\(configuration): missing elapsed time frame"
    )
    let total = try #require(
        host.frame(label: totalText),
        "\(configuration): missing total time frame"
    )
    let minimumGap: CGFloat = 8
    #expect(
        panel.maxY <= seek.minY - minimumGap,
        "\(configuration): panel \(panel) does not clear timeline \(seek) with comfortable spacing"
    )
    for (name, frame) in [
        ("timeline", seek),
        ("elapsed time", elapsed),
        ("total time", total),
        ("volume button", volumeButtonFrame),
    ] {
        #expect(
            !panel.intersects(frame),
            "\(configuration): panel \(panel) intersects \(name) \(frame)"
        )
    }
    for label in transportLabels {
        let frame = try #require(
            host.frame(label: label),
            "\(configuration): missing transport control \(label)"
        )
        #expect(
            !panel.intersects(frame),
            "\(configuration): panel \(panel) intersects transport \(label) \(frame)"
        )
        #expect(
            panel.maxY <= frame.minY,
            "\(configuration): panel \(panel) sits above transport \(label) \(frame)"
        )
    }
    let leadingDelta = locale.direction == .rtl
        ? abs(panel.maxX - volumeButtonFrame.maxX)
        : abs(panel.minX - volumeButtonFrame.minX)
    #expect(
        leadingDelta <= 2,
        "\(configuration): panel \(panel) does not align with volume leading \(volumeButtonFrame)"
    )
    #expect(
        panel.minX >= window.minX - 1,
        "\(configuration): panel \(panel) overflows window leading \(window)"
    )
    #expect(
        panel.maxX <= window.maxX + 1,
        "\(configuration): panel \(panel) overflows window trailing \(window)"
    )
    #expect(
        panel.minY >= window.minY - 1,
        "\(configuration): panel \(panel) overflows window top \(window)"
    )
    #expect(
        panel.maxY <= window.maxY + 1,
        "\(configuration): panel \(panel) overflows window bottom \(window)"
    )
}

/// Shared offscreen `NSHostingView` renderer for SwiftUI snapshot checks.
/// Hosting the view in a real (off-screen) window establishes a view body
/// context, unlike `ImageRenderer`, so views with `@FocusState` render
/// without constant-binding runtime warnings. The bitmap uses the requested
/// pixel `scale` with one point per pixel by default.
@MainActor
func macTestRenderImage<Content: View>(
    _ content: Content,
    scale: CGFloat = 1
) throws -> CGImage {
    let hosting = NSHostingView(rootView: content)
    hosting.layoutSubtreeIfNeeded()
    let size = hosting.fittingSize
    guard size.width > 0, size.height > 0 else {
        throw MacTestRenderError.emptyContent
    }
    let pixelWidth = max(1, Int((size.width * scale).rounded()))
    let pixelHeight = max(1, Int((size.height * scale).rounded()))
    let window = NSWindow(
        contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = hosting
    hosting.frame = NSRect(origin: .zero, size: size)
    window.orderFrontRegardless()
    defer {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
    hosting.layoutSubtreeIfNeeded()
    hosting.displayIfNeeded()
    guard let representation = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelWidth,
        pixelsHigh: pixelHeight,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw MacTestRenderError.unrenderable
    }
    representation.size = size
    hosting.cacheDisplay(in: NSRect(origin: .zero, size: size), to: representation)
    guard let image = representation.cgImage else {
        throw MacTestRenderError.unrenderable
    }
    return image
}

private enum MacTestRenderError: Error, CustomStringConvertible {
    case emptyContent
    case unrenderable

    var description: String {
        switch self {
        case .emptyContent:
            "SwiftUI content produced an empty fitting size"
        case .unrenderable:
            "Could not rasterize the hosted SwiftUI view"
        }
    }
}

@MainActor
func macPartyRender<Content: View>(
    _ view: Content,
    width: CGFloat,
    locale: AppLocale = .en,
    easyReading: Bool = false,
    typeSize: DynamicTypeSize = .large
) throws -> CGImage {
    let content = view
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .modifier(MacEasyReadingModifier(enabled: easyReading))
        .marinerThemeContext(.marinerDark)
        .environment(\.dynamicTypeSize, typeSize)
        .frame(width: width)
        .background(MarinerPalette.background)
    return try macTestRenderImage(content)
}

@Suite("Mac party synthetic fixtures")
struct MacPartyFixtureTests {
    @Test("synthetic party fixtures encode snake_case payloads for local stubs")
    func fixtureEncoding() throws {
        let detail = try macPartyDetailJSON(
            id: "p1",
            state: "lobby",
            seats: [macPartySeatObject(userId: "u1", displayName: "Ada")]
        )
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(detail.utf8)) as? [String: Any]
        )
        #expect(object["item_id"] as? String == "m1")
        #expect(object["created_by"] is [String: Any])
        let seat = try #require((object["seats"] as? [[String: Any]])?.first)
        #expect(seat["user_id"] as? String == "u1")
        #expect(seat["display_name"] as? String == "Ada")

        let envelope = try macPartySSEEvent(["event": "party.ended", "reason": "stream_failed"])
        #expect(envelope.hasPrefix("data: "))
        #expect(envelope.hasSuffix("\n\n"))
    }
}
