import CryptoKit
import Foundation
@testable import MarinerKit
import SwiftUI
import Testing
import UIKit
@testable import Mariner

// MARK: - Local network stub

private struct HomeTestStubResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data

    init(
        status: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"],
        json: String
    ) {
        self.status = status
        self.headers = headers
        body = Data(json.utf8)
    }
}

private typealias HomeTestStubHandler = @Sendable (URLRequest) throws -> HomeTestStubResponse

private final class HomeTestStubRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: HomeTestStubHandler] = [:]

    func register(_ handler: @escaping HomeTestStubHandler, for token: String) {
        lock.withLock { handlers[token] = handler }
    }

    func handler(for token: String?) -> HomeTestStubHandler? {
        guard let token else { return nil }
        return lock.withLock { handlers[token] }
    }

    func unregister(_ token: String) {
        lock.withLock { handlers[token] = nil }
    }
}

private final class HomeTestStubURLProtocol: URLProtocol {
    static let tokenHeader = "X-Mariner-Home-Test-Stub"
    private static let registry = HomeTestStubRegistry()

    static func register(_ handler: @escaping HomeTestStubHandler, for token: String) {
        registry.register(handler, for: token)
    }

    static func unregister(_ token: String) {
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

private final class HomeTestStubBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: HomeTestStubHandler

    init(_ handler: @escaping HomeTestStubHandler) {
        self.handler = handler
    }

    func set(_ handler: @escaping HomeTestStubHandler) {
        lock.withLock { self.handler = handler }
    }

    func call(_ request: URLRequest) throws -> HomeTestStubResponse {
        let current = lock.withLock { handler }
        return try current(request)
    }
}

private final class HomeTestStubSession: @unchecked Sendable {
    let session: URLSession
    private let token: String
    private let box: HomeTestStubBox

    init(handler: @escaping HomeTestStubHandler) {
        let token = UUID().uuidString
        self.token = token
        let box = HomeTestStubBox(handler)
        self.box = box
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HomeTestStubURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [HomeTestStubURLProtocol.tokenHeader: token]
        session = URLSession(configuration: configuration)
        HomeTestStubURLProtocol.register({ try box.call($0) }, for: token)
    }

    func setHandler(_ handler: @escaping HomeTestStubHandler) {
        box.set(handler)
    }

    func invalidate() async {
        HomeTestStubURLProtocol.unregister(token)
        for _ in 0..<40 {
            let tasks = await session.allTasks
            if tasks.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        session.invalidateAndCancel()
    }
}

private final class HomeTestBlockingGate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var released = false

    func wait() {
        semaphore.wait()
    }

    func release() {
        lock.lock()
        if released {
            lock.unlock()
            return
        }
        released = true
        lock.unlock()
        semaphore.signal()
    }
}

private final class HomeTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}

private final class HomeTestRequestPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func record(_ path: String) {
        lock.withLock { storage.append(path) }
    }

    func contains(_ path: String) -> Bool {
        lock.withLock { storage.contains(path) }
    }

    func firstIndex(of path: String) -> Int? {
        lock.withLock { storage.firstIndex(of: path) }
    }
}

// MARK: - Fixtures

private let homeTestBaseURL = URL(string: "http://mariner.home.test:7797")!
private let homeTestEmptyJSON = """
{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}
"""

private func homeTestDigest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

@discardableResult
private func seedHomeStoredCopy(
    root: URL,
    itemID: String = "local-film",
    downloadID: String = "d1",
    title: String = "Offline Film",
    userID: String = "u1",
    container: String = "wav",
    original: Bool = false,
    data: Data
) throws -> URL {
    let folder = root.appendingPathComponent(itemID, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let item = try decoder.decode(DownloadItem.self, from: Data("""
    {"id":"\(downloadID)","user_id":"\(userID)","media_item_id":"\(itemID)",\
    "title":"\(title)","status":"ready","tier_name":"\(original ? "original" : "720p")",\
    "job_id":\(original ? "\"local-original\"" : "null"),"container":"\(container)",\
    "video_codec":"h264","audio_codec":"aac","estimated_bytes":\(data.count),\
    "file_size":\(data.count),"created_at":1700000000}
    """.utf8))
    let diskName = "copy_\(homeTestDigest(downloadID))"
    let mediaURL = folder.appendingPathComponent("\(diskName).\(item.fileExtension)")
    try data.write(to: mediaURL)
    struct DiskRecord: Codable {
        let item: DownloadItem
        let bytes: Int
    }
    try JSONEncoder().encode(DiskRecord(item: item, bytes: data.count))
        .write(to: folder.appendingPathComponent("\(diskName).json"))
    return mediaURL
}

@MainActor
private final class HomeTestSessionFixture {
    let store: SessionStore
    let session: SessionStore.Session
    let downloads: DownloadsStore
    let player: PlayerSession
    private let root: URL
    private let suiteName: String
    private let defaults: UserDefaults

    init(
        stub: HomeTestStubSession,
        userID: String = "u1",
        kind: String = "standard"
    ) throws {
        let persistence = InMemorySessionPersistence(
            initial: PersistedSession(
                serverURL: homeTestBaseURL,
                token: "home-token",
                deviceToken: "home-device",
                user: User(
                    id: userID,
                    username: "ada",
                    isAdmin: false,
                    profile: UserProfile(
                        id: "profile-\(userID)",
                        displayName: "Ada",
                        kind: kind
                    )
                )
            )
        )
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mariner-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "com.marinerhq.mariner.tests.home.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw HomeTestFixtureError.defaults
        }
        self.defaults = defaults
        defaults.removePersistentDomain(forName: suiteName)
        let offline = SessionDownloads(root: root, defaults: defaults)
        let store = SessionStore(
            persistence: persistence,
            session: stub.session,
            userAgent: "MarinerTests/1.0",
            offline: offline
        )
        guard let session = store.currentSession, let downloads = store.downloads else {
            throw HomeTestFixtureError.session
        }
        self.store = store
        self.session = session
        self.downloads = downloads
        player = PlayerSession(downloads: downloads)
    }

    func tearDown() {
        player.tearDown()
        downloads.invalidate()
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }
}

private enum HomeTestFixtureError: Error {
    case defaults
    case session
}

@MainActor
private func homeTestWaitUntil(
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
    throw HomeTestTimeout()
}

private struct HomeTestTimeout: Error, CustomStringConvertible {
    var description: String { "Timed out waiting for Home offline downloads state" }
}

// MARK: - Route policy

@Suite("Downloads list refresh", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct DownloadsListRefreshTests {
    @Test("Only the selected generation shows export progress until cancellation",
          arguments: [AppLocale.en, .ar])
    func savedExport(locale: AppLocale) async throws {
        let stub = HomeTestStubSession { _ in .init(json: "[]") }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let downloads = fixture.downloads
        let bytes = Data("saved original".utf8)
        try seedHomeStoredCopy(root: downloads.directory, original: true, data: bytes)
        try seedHomeStoredCopy(
            root: downloads.directory, itemID: "other", downloadID: "d2", original: true, data: bytes
        )
        await downloads.restoreLocalCopies()
        let first = try #require(downloads.items.first { $0.id == "d1" })
        let other = try #require(downloads.items.first { $0.id == "d2" })
        let token = try #require(downloads.localCopyToken(for: first))
        let otherToken = try #require(downloads.localCopyToken(for: other))
        await downloads.validatePlaybackIfNeeded(for: first)
        await downloads.validatePlaybackIfNeeded(for: other)
        let attempts = HomeTestCounter()
        let gate = HomeTestBlockingGate()
        defer { gate.release() }
        let system = OriginalStaging.system
        let staging = OriginalStaging(
            root: system.root, prepare: system.prepare, protect: system.protect,
            copy: { source, destination in
                attempts.increment()
                if attempts.value == 1 { gate.wait() }
                try system.copy(source, destination)
            },
            remove: system.remove, inspect: system.inspect
        )
        let export = SavedOriginalExport(store: DownloadOptionsStore(
            staging: staging, cleanup: StagedOriginalCleanup(root: staging.root)
        ))
        defer { export.discard() }
        let size = CGSize(width: locale == .ar ? 1024 : 390, height: 844)
        let host = HostedRenderHost(
            root: HostedRenderHarness.prepared(
                DownloadsView(client: fixture.session.client, export: export)
                    .miniPlayerInset(
                        presentation: .minimized, model: fixture.player.model,
                        onExpand: {}, onClose: {}
                    )
                    .environment(fixture.store)
                    .environment(downloads)
                    .environment(\.horizontalSizeClass, locale == .ar ? .regular : .compact),
                locale: locale, easyReading: locale == .ar,
                typeSize: locale == .ar ? .accessibility2 : .large
            ).frame(width: size.width, height: size.height),
            size: size
        )
        defer { host.tearDown() }
        try await host.settle()
        let scroll = try #require(scrollView(in: host.controller.view))
        let anchor = scroll.contentOffset
        let inset = scroll.adjustedContentInset.bottom
        let indicators = host.activityIndicatorCount()
        #expect(inset > 0)
        func start() { export.start(first, generation: token, in: downloads) }
        export.start(first, generation: otherToken, in: downloads)
        #expect(!export.busy)
        start()
        #expect(export.preparing(token))
        #expect(!export.preparing(otherToken))
        try await homeTestWaitUntil { attempts.value == 1 }
        try await host.settle()
        #expect(host.activityIndicatorCount() == indicators + 1)
        #expect(scroll.contentOffset == anchor)
        #expect(scroll.adjustedContentInset.bottom == inset)
        export.start(other, generation: otherToken, in: downloads)
        #expect(export.preparing(token))
        export.cancel(token)
        #expect(export.busy)
        export.start(other, generation: otherToken, in: downloads)
        gate.release()
        try await homeTestWaitUntil { !export.busy }
        #expect(attempts.value == 1)
        #expect(export.shareURL(in: downloads) == nil)
        try await host.settle()
        #expect(host.activityIndicatorCount() == indicators)
        #expect(scroll.contentOffset == anchor)
    }

    @Test("Stale dismissal cannot remove a newer share and invalidation revokes access")
    func savedExportDismissal() async throws {
        let stub = HomeTestStubSession { _ in throw URLError(.notConnectedToInternet) }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let downloads = fixture.downloads
        let bytes = Data("saved original".utf8)
        let source = try seedHomeStoredCopy(root: downloads.directory, original: true, data: bytes)
        await downloads.restoreLocalCopies()
        let first = try #require(downloads.items.first)
        let token = try #require(downloads.localCopyToken(for: first))
        let export = SavedOriginalExport()
        defer { export.discard() }
        func start() { export.start(first, generation: token, in: downloads) }
        start()
        try await homeTestWaitUntil { export.shareURL(in: downloads) != nil }
        let old = try #require(export.shareURL(in: downloads))
        start()
        #expect(export.shareURL(in: downloads) == old)
        export.finish(old, failed: true)
        #expect(export.failure(token) == AppLanguage.strings.downloads.shareFailed)
        start()
        #expect(export.failure(token) == nil)
        try await homeTestWaitUntil { export.shareURL(in: downloads) != nil }
        let new = try #require(export.shareURL(in: downloads))
        export.finish(old)
        #expect(export.shareURL(in: downloads) == new)
        #expect(try Data(contentsOf: new) == bytes)
        downloads.invalidate()
        #expect(export.shareURL(in: downloads) == nil)
        export.discard()
        start()
        #expect(!export.busy)
        try await homeTestWaitUntil { !FileManager.default.fileExists(atPath: new.path) }
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test("Manager keeps a storage failure on the saved copy until retry")
    func savedExportStorageFailure() async throws {
        let stub = HomeTestStubSession { _ in throw URLError(.notConnectedToInternet) }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let downloads = fixture.downloads
        try seedHomeStoredCopy(root: downloads.directory, original: true, data: Data([1]))
        await downloads.restoreLocalCopies()
        let item = try #require(downloads.items.first)
        let token = try #require(downloads.localCopyToken(for: item))
        let staging = OriginalStaging.system
        let attempts = HomeTestCounter()
        let store = DownloadOptionsStore(
            staging: staging, cleanup: StagedOriginalCleanup(root: staging.root),
            stageExport: { source, name, size in
                attempts.increment()
                if attempts.value == 1 { throw CocoaError(.fileWriteOutOfSpace) }
                return try MarinerClient.stageOriginalExport(
                    from: source, filename: name, expectedBytes: size, staging: staging
                )
            }
        )
        let export = SavedOriginalExport(store: store)
        export.start(item, generation: token, in: downloads)
        try await homeTestWaitUntil { !export.busy }
        #expect(export.failure(token) == AppLanguage.strings.downloads.storageFull)
        export.start(item, generation: token, in: downloads)
        #expect(export.preparing(token))
        #expect(export.failure(token) == nil)
        try await homeTestWaitUntil { export.shareURL(in: downloads) != nil }
        #expect(attempts.value == 2)
        export.discard()
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        for child in view.subviews {
            if let scroll = scrollView(in: child) { return scroll }
        }
        return nil
    }

    @Test("In-flight refresh leaves the populated list and its scroll anchor alone",
          arguments: [390, 1024], [AppLocale.en, .ar])
    func stableRefresh(width: Int, locale: AppLocale) async throws {
        let rows = (1...12).map { index in
            """
            {"id":"d\(index)","user_id":"u1","media_item_id":"m\(index)","title":"Film \(index)",
             "status":"preparing","tier_name":"720p","container":"mp4","video_codec":"h264",
             "audio_codec":"aac","estimated_bytes":1048576,"created_at":1700000000,
             "progress":{"done":20,"unit":"percent","percent":20}}
            """
        }
        let listing = "[\(rows.joined(separator: ","))]"
        let stub = HomeTestStubSession { _ in .init(json: listing) }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let client = fixture.session.client
        let store = DownloadsStore(
            directory: fixture.downloads.directory, userID: "u1", automaticallySavesReadyCopies: false
        )
        defer { store.invalidate() }
        let size = CGSize(width: width, height: 844)
        let host = HostedRenderHost(
            root: HostedRenderHarness.prepared(
                DownloadsView(client: client)
                    .miniPlayerInset(
                        presentation: .minimized, model: fixture.player.model,
                        onExpand: {}, onClose: {}
                    )
                    .environment(fixture.store)
                    .environment(store)
                    .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular),
                locale: locale, easyReading: locale == .ar,
                typeSize: locale == .ar ? .accessibility3 : .large
            ).frame(width: size.width, height: size.height),
            size: size
        )
        defer { host.tearDown() }
        try await homeTestWaitUntil { store.items.count == rows.count && !store.isLoading }
        try await host.settle()
        let scroll = try #require(scrollView(in: host.controller.view))
        try #require(scroll.contentSize.height > scroll.bounds.height + 350)

        for offset in [0, 320] {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            try await host.settle()
            let anchor = scroll.contentOffset
            let height = scroll.contentSize.height
            let bottom = scroll.adjustedContentInset.bottom
            #expect(bottom > 0)
            let indicators = host.activityIndicatorCount()
            let gate = HomeTestBlockingGate()
            defer { gate.release() }
            stub.setHandler { _ in
                gate.wait()
                return .init(json: listing)
            }
            let refresh = Task { await store.refreshIfActive(client: client) }
            try await homeTestWaitUntil { store.isRefreshing }
            try await host.settle()
            #expect(host.activityIndicatorCount() == indicators)
            #expect(scroll.contentSize.height == height)
            #expect(scroll.contentOffset == anchor)
            gate.release()
            await refresh.value
            try await host.settle()
            #expect(scroll.contentSize.height == height)
            #expect(scroll.contentOffset == anchor)

            stub.setHandler { _ in
                .init(status: 404, json: #"{"code":"not_found","message":"gone"}"#)
            }
            for _ in 0..<2 {
                await store.refreshIfActive(client: client)
                try await host.settle()
                #expect(store.errorMessage != nil)
                #expect(scroll.adjustedContentInset.bottom > bottom)
                #expect(scroll.contentSize.height == height)
                #expect(scroll.contentOffset == anchor)
            }
            stub.setHandler { _ in .init(json: listing) }
            await store.refreshIfActive(client: client)
            try await host.settle()
            #expect(store.errorMessage == nil)
            #expect(scroll.adjustedContentInset.bottom == bottom)
            #expect(scroll.contentSize.height == height)
            #expect(scroll.contentOffset == anchor)
        }
        for status in ["ready", "failed", "cancelled"] {
            let updated = listing.replacingOccurrences(of: "preparing", with: status)
            stub.setHandler { _ in .init(json: updated) }
            await store.refreshIfActive(client: client)
            try await host.settle()
            #expect(store.items.first?.status == status)
            #expect(scroll.contentOffset.y == 320)
        }
    }
}

@Suite("Home offline downloads route")
@MainActor
struct HomeOfflineDownloadsRouteTests {
    @Test("route policy requires the current viewer and validated local copies")
    func routePolicy() {
        for navigation in MarinerNavSet.allCases {
            #expect(
                HomeOfflineDownloadsRoutePolicy.showsRoute(
                    navigation: navigation,
                    isCurrentViewer: true,
                    hasValidatedLocalCopies: true
                )
            )
            #expect(
                !HomeOfflineDownloadsRoutePolicy.showsRoute(
                    navigation: navigation,
                    isCurrentViewer: false,
                    hasValidatedLocalCopies: true
                )
            )
            #expect(
                !HomeOfflineDownloadsRoutePolicy.showsRoute(
                    navigation: navigation,
                    isCurrentViewer: true,
                    hasValidatedLocalCopies: false
                )
            )
        }
    }
}

// MARK: - Hosted Home state

@Suite("Home offline downloads hosted Home", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct HomeOfflineDownloadsHostedTests {
    private let size = CGSize(width: 390, height: 844)
    private let strings = AppStrings.forLocale(.en)

    @Test("Restricted Home keeps one local rail while the feed stalls and after it arrives")
    func stalledHome() async throws {
        let gate = HomeTestBlockingGate()
        let requests = HomeTestCounter()
        let stub = HomeTestStubSession { request in
            if request.url?.path == "/api/v1/home" {
                requests.increment()
                gate.wait()
                return .init(json: homeTestEmptyJSON)
            }
            return .init(status: 404, json: "{}")
        }
        defer { await stub.invalidate() }
        defer { gate.release() }
        let fixture = try HomeTestSessionFixture(stub: stub, kind: "kid")
        defer { fixture.tearDown() }
        let downloads = fixture.downloads
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        for id in ["one", "two"] {
            try seedHomeStoredCopy(root: downloads.directory, itemID: id, downloadID: id, title: id, data: audio)
        }
        await downloads.restoreLocalCopies()
        for copy in downloads.localPlaybackCopies {
            try #require(await downloads.saveLocalResume(for: copy, position: 40, duration: 100))
        }
        let home = HomeStore()
        let host = makeHost(fixture: fixture, home: home, navigation: .kid)
        defer { host.tearDown() }
        func railCount(_ view: UIView) -> Int {
            if let scroll = view as? UIScrollView, scroll.bounds.width > 0,
               scroll.contentSize.width > scroll.bounds.width + 20 {
                return 1
            }
            return view.subviews.reduce(0) { $0 + railCount($1) }
        }
        try await homeTestWaitUntil {
            guard case .loading = home.state else { return false }
            return requests.value == 1 && railCount(host.controller.view) == 1
        }
        try await host.settle()
        Attachment.record(try host.snapshot().pngData, named: "home-stalled-kid.png")
        gate.release()
        try await homeTestWaitUntil {
            if case .loaded = home.state { return true }
            return false
        }
        try await host.settle()
        #expect(railCount(host.controller.view) == 1)
    }

    @Test("A local-only Home route opens the selected rendition and offers its saved position")
    func localResumeRoute() async throws {
        let stub = HomeTestStubSession { _ in
            Issue.record("Local Home resume must stay offline")
            throw URLError(.notConnectedToInternet)
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub, kind: "kid")
        defer { fixture.tearDown() }
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 100)
        let downloads = fixture.downloads
        for id in ["first", "selected"] {
            try seedHomeStoredCopy(root: downloads.directory, downloadID: id, data: audio)
        }
        await downloads.restoreLocalCopies()
        let copy = try #require(downloads.localPlaybackCopy(for: "local-film", downloadID: "selected"))
        try #require(await downloads.saveLocalResume(for: copy, position: 40, duration: 100))
        let local = HomeLocalContinueWatchingStore()
        await local.refresh(downloads: downloads) { fixture.store.isCurrent(fixture.session.client) }
        let entry = try #require(HomeContinueWatching.resolve(server: [], local: local.resolution).first)
        let route = try #require(entry.homePlayRoute)
        #expect(entry.progressFraction == 0.4)
        let host = HostedRenderHost(
            root: AppRouteView(route: route, client: fixture.session.client).environment(fixture.player),
            size: size
        )
        defer { host.tearDown() }
        try await homeTestWaitUntil { fixture.player.model.resumePromptPosition != nil }
        #expect(fixture.player.request == PlayerSession.Request(itemId: "local-film", downloadID: "selected"))
        #expect(fixture.player.model.resumePromptPosition == 40)
        #expect(fixture.player.model.isOfflinePlayback)
    }

    @Test("Enriched local-only card renders metadata and detail route loads the real library item")
    func enrichedLocalOnlyCardDetails() async throws {
        let paths = HomeTestRequestPaths()
        let itemJSON = """
        {"id":"local-film","library_id":"movies","title":"Library Film","year":2021,
         "overview":"Real library detail","runtime":100,"favorited":false}
        """
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/items/local-film" {
                return HomeTestStubResponse(json: itemJSON)
            }
            if path == "/api/v1/items/local-film/technical-info" {
                return HomeTestStubResponse(json: #"{"probe_state":"pending"}"#)
            }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let resume = HomeLocalContinueWatching(
            itemID: "local-film",
            downloadID: "selected",
            title: "Local File",
            resume: PlaybackState(
                mediaItemId: "local-film",
                positionSeconds: 40,
                durationSeconds: 100,
                completed: false,
                updatedAt: 20
            )
        )
        let metadata = LocalItemMetadata(
            id: "local-film",
            libraryId: "movies",
            title: "Library Film",
            year: 2021
        )
        let entry = HomeContinueWatchingEntry(localResume: resume, libraryItem: metadata)
        #expect(entry.canOpenDetails)
        #expect(entry.playbackTarget == .local(itemID: "local-film", downloadID: "selected"))
        let size = CGSize(width: 390, height: 844)
        let card = NavigationStack {
            HomeContinueWatchingCard(entry: entry, client: fixture.session.client)
        }
        .environment(fixture.store)
        .environment(fixture.downloads)
        .environment(fixture.player)
        .environment(PartyDiscoveryStore(client: fixture.session.client))
        .environment(\.scenePhase, .active)
        let cardHost = HostedRenderHost(
            root: HostedRenderHarness.prepared(card, locale: .en)
                .frame(width: size.width, height: size.height),
            size: size
        )
        defer { cardHost.tearDown() }
        try await cardHost.settle(milliseconds: 140)
        #expect(try cardHost.snapshot().hasVisibleContent)

        let detail = AppRouteView(route: .item("local-film"), client: fixture.session.client)
            .environment(fixture.store)
            .environment(fixture.downloads)
            .environment(fixture.player)
            .environment(PartyDiscoveryStore(client: fixture.session.client))
            .environment(\.scenePhase, .active)
        let detailHost = HostedRenderHost(
            root: HostedRenderHarness.prepared(detail, locale: .en)
                .frame(width: size.width, height: size.height),
            size: size
        )
        defer { detailHost.tearDown() }
        try await homeTestWaitUntil {
            paths.contains("/api/v1/items/local-film")
        }
        try await detailHost.settle(milliseconds: 120)
        #expect(try detailHost.snapshot().hasVisibleContent)
        #expect(paths.firstIndex(of: "/api/v1/items/local-film") != nil)
        #expect(fixture.player.request == nil)
        #expect(fixture.player.model.item == nil)
    }

    @Test("Enriched local-only card keeps the exact resume route independent of metadata")
    func enrichedLocalOnlyResumeControl() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let requests = HomeTestCounter()
        let stub = HomeTestStubSession { _ in
            requests.increment()
            throw URLError(.notConnectedToInternet)
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        try seedHomeStoredCopy(
            root: fixture.downloads.directory,
            itemID: "local-film",
            downloadID: "selected",
            title: "Local File",
            data: audio
        )
        await fixture.downloads.restoreLocalCopies()
        let copy = try #require(
            fixture.downloads.localPlaybackCopy(for: "local-film", downloadID: "selected")
        )
        try #require(
            await fixture.downloads.saveLocalResume(
                for: copy,
                position: 40,
                duration: 100
            )
        )
        let local = HomeLocalContinueWatchingStore()
        await local.refresh(downloads: fixture.downloads) { true }
        let metadata = LocalItemMetadata(
            id: "local-film",
            libraryId: "movies",
            title: "Library Film",
            year: 2021
        )
        let entry = try #require(
            HomeContinueWatching.resolve(
                server: [],
                local: local.resolution,
                libraryItems: ["local-film": metadata]
            ).first
        )
        #expect(entry.canOpenDetails)
        #expect(entry.playDownloadID == "selected")
        #expect(entry.homePlayRoute == .offlinePlayer(itemId: "local-film", downloadID: "selected"))
        let route = try #require(entry.homePlayRoute)
        let size = CGSize(width: 390, height: 844)
        let host = HostedRenderHost(
            root: HostedRenderHarness.prepared(
                AppRouteView(route: route, client: fixture.session.client)
                    .environment(fixture.player),
                locale: .en
            ).frame(width: size.width, height: size.height),
            size: size
        )
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            fixture.player.request == PlayerSession.Request(
                itemId: "local-film",
                downloadID: "selected"
            )
        }
        #expect(requests.value == 0)
        try await homeTestWaitUntil {
            fixture.player.model.isOfflinePlayback
        }
        #expect(fixture.player.model.resumePromptPosition == 40)
    }

    @Test("Offline enrichment failure keeps the local-only card renderable and resume reachable")
    func localOnlyOfflineEnrichmentFailure() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let requests = HomeTestCounter()
        let stub = HomeTestStubSession { _ in
            requests.increment()
            throw URLError(.notConnectedToInternet)
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        try seedHomeStoredCopy(
            root: fixture.downloads.directory,
            itemID: "local-film",
            downloadID: "selected",
            title: "Local File",
            data: audio
        )
        await fixture.downloads.restoreLocalCopies()
        let copy = try #require(
            fixture.downloads.localPlaybackCopy(for: "local-film", downloadID: "selected")
        )
        try #require(
            await fixture.downloads.saveLocalResume(
                for: copy,
                position: 40,
                duration: 100
            )
        )
        let local = HomeLocalContinueWatchingStore()
        await local.refresh(downloads: fixture.downloads) { true }
        let entry = try #require(
            HomeContinueWatching.resolve(server: [], local: local.resolution).first
        )
        #expect(!entry.canOpenDetails)
        #expect(entry.playDownloadID == "selected")
        #expect(entry.homePlayRoute == .offlinePlayer(itemId: "local-film", downloadID: "selected"))
        let size = CGSize(width: 390, height: 844)
        let card = HomeContinueWatchingCard(entry: entry, client: fixture.session.client)
            .environment(fixture.store)
            .environment(fixture.downloads)
            .environment(fixture.player)
            .environment(\.scenePhase, .active)
        let cardHost = HostedRenderHost(
            root: HostedRenderHarness.prepared(card, locale: .en)
                .frame(width: size.width, height: size.height),
            size: size
        )
        defer { cardHost.tearDown() }
        try await cardHost.settle(milliseconds: 140)
        #expect(try cardHost.snapshot().hasVisibleContent)
        try await homeTestWaitUntil { requests.value > 0 }
        let attemptsAfterEnrichment = requests.value

        let route = try #require(entry.homePlayRoute)
        let routeHost = HostedRenderHost(
            root: HostedRenderHarness.prepared(
                AppRouteView(route: route, client: fixture.session.client)
                    .environment(fixture.player),
                locale: .en
            ).frame(width: size.width, height: size.height),
            size: size
        )
        defer { routeHost.tearDown() }
        try await homeTestWaitUntil {
            fixture.player.request == PlayerSession.Request(
                itemId: "local-film",
                downloadID: "selected"
            )
        }
        try await homeTestWaitUntil { fixture.player.model.isOfflinePlayback }
        #expect(fixture.player.model.resumePromptPosition == 40)
        #expect(requests.value == attemptsAfterEnrichment)
    }

    private func makeHost(
        fixture: HomeTestSessionFixture,
        home: HomeStore,
        navigation: MarinerNavSet = .full
    ) -> HostedRenderHost<AnyView> {
        let root = AnyView(
            HostedRenderHarness.prepared(
                HomeView(
                    store: home,
                    client: fixture.session.client,
                    displayName: "Ada"
                )
                .environment(fixture.store)
                .environment(fixture.downloads)
                .environment(fixture.player)
                .environment(PartyDiscoveryStore(client: fixture.session.client))
                .environment(\.scenePhase, .active)
                .environment(\.viewerNavigation, navigation),
                locale: .en
            )
            .frame(width: size.width, height: size.height)
        )
        return HostedRenderHost(root: root, size: size)
    }

    private func failedSnapshot(
        fixture: HomeTestSessionFixture,
        home: HomeStore,
        seed: Data
    ) async throws -> RenderSnapshot {
        try seedHomeStoredCopy(root: fixture.downloads.directory, data: seed)
        let host = makeHost(fixture: fixture, home: home)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            guard case .failed = home.state else { return false }
            return fixture.downloads.localCopiesSnapshot.generation > 0
        }
        try await Task.sleep(for: .milliseconds(500))
        try await host.settle(milliseconds: 120)
        return try host.snapshot()
    }

    private func differingPixels(_ first: RenderSnapshot, _ second: RenderSnapshot) -> Int {
        let a = first.rgbaPixels()
        let b = second.rgbaPixels()
        guard first.pixelWidth == second.pixelWidth, first.pixelHeight == second.pixelHeight,
              a.count == b.count else { return Int.max }
        var count = 0
        for offset in stride(from: 0, to: a.count, by: 4) {
            if abs(Int(a[offset]) - Int(b[offset])) > 8
                || abs(Int(a[offset + 1]) - Int(b[offset + 1])) > 8
                || abs(Int(a[offset + 2]) - Int(b[offset + 2])) > 8 {
                count += 1
            }
        }
        return count
    }

    @Test("offline cold failure renders Retry and the local route only for a valid copy")
    func coldFailureAndLocalRoute() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)

        let validStub = HomeTestStubSession { _ in throw URLError(.notConnectedToInternet) }
        defer { await validStub.invalidate() }
        let validFixture = try HomeTestSessionFixture(stub: validStub)
        defer { validFixture.tearDown() }
        let valid = try await failedSnapshot(
            fixture: validFixture,
            home: HomeStore(),
            seed: audio
        )

        let corruptStub = HomeTestStubSession { _ in throw URLError(.notConnectedToInternet) }
        defer { await corruptStub.invalidate() }
        let corruptFixture = try HomeTestSessionFixture(stub: corruptStub)
        defer { corruptFixture.tearDown() }
        let corrupt = try await failedSnapshot(
            fixture: corruptFixture,
            home: HomeStore(),
            seed: Data(repeating: 0x43, count: 1024)
        )

        #expect(valid.hasVisibleContent)
        #expect(corrupt.hasVisibleContent)
        #expect(valid.pixelSize == size)
        #expect(corrupt.pixelSize == size)
        #expect(valid.sha256 != corrupt.sha256)
        #expect(differingPixels(valid, corrupt) > 100)
        #expect(validFixture.downloads.localPlaybackCopy(for: "local-film", downloadID: "d1") != nil)
        #expect(corruptFixture.downloads.localPlaybackCopy(for: "local-film", downloadID: "d1") != nil)
    }

    @Test("saved offline Play stays available while Downloads load is blocked and after failure")
    func savedPlayWhileDownloadsLoadBlocked() async throws {
        let gate = HomeTestBlockingGate()
        let downloadsRequests = HomeTestCounter()
        let stub = HomeTestStubSession { request in
            if request.url?.path == "/api/v1/downloads" {
                downloadsRequests.increment()
                gate.wait()
            }
            throw URLError(.notConnectedToInternet)
        }
        defer { await stub.invalidate() }
        defer { gate.release() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        try seedHomeStoredCopy(root: fixture.downloads.directory, data: audio)

        let loadTask = Task { await fixture.downloads.load(client: fixture.session.client) }
        try await homeTestWaitUntil {
            downloadsRequests.value == 1 && fixture.downloads.isLoading
        }
        #expect(fixture.downloads.localPlaybackCopy(for: "local-film", downloadID: "d1") != nil)
        fixture.player.play(itemId: "local-film", client: fixture.session.client, downloadID: "d1")
        #expect(fixture.player.request == PlayerSession.Request(itemId: "local-film", downloadID: "d1"))
        try await homeTestWaitUntil {
            fixture.player.model.item?.id == "local-film" && fixture.player.model.isOfflinePlayback
        }

        gate.release()
        await loadTask.value
        try await homeTestWaitUntil {
            !fixture.downloads.isLoading && fixture.downloads.errorMessage != nil
        }
        fixture.player.close()
        try await homeTestWaitUntil { fixture.player.request == nil }
        #expect(fixture.downloads.localPlaybackCopy(for: "local-film", downloadID: "d1") != nil)
        fixture.player.play(itemId: "local-film", client: fixture.session.client, downloadID: "d1")
        #expect(fixture.player.request == PlayerSession.Request(itemId: "local-film", downloadID: "d1"))
        try await homeTestWaitUntil {
            fixture.player.model.item?.id == "local-film" && fixture.player.model.isOfflinePlayback
        }
    }

    @Test("viewer expiry removes the validated local route")
    func viewerChangeHidesRoute() async throws {
        let stub = HomeTestStubSession { _ in throw URLError(.notConnectedToInternet) }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        try seedHomeStoredCopy(root: fixture.downloads.directory, data: audio)
        let home = HomeStore()
        let host = makeHost(fixture: fixture, home: home)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            guard case .failed = home.state else { return false }
            return fixture.downloads.localCopiesSnapshot.generation > 0
        }
        try await Task.sleep(for: .milliseconds(500))
        try await host.settle(milliseconds: 120)
        let beforeExpiry = try host.snapshot()
        fixture.store.handleUnauthorized(for: fixture.session.client)
        try await homeTestWaitUntil {
            fixture.downloads.isInvalidated && !fixture.store.isCurrent(fixture.session.client)
        }
        try await host.settle(milliseconds: 180)
        let afterExpiry = try host.snapshot()
        #expect(beforeExpiry.sha256 != afterExpiry.sha256)
        #expect(differingPixels(beforeExpiry, afterExpiry) > 100)
    }

    @Test("online retry recovers the feed and removes the failed-state route")
    func onlineRecovery() async throws {
        let stub = HomeTestStubSession { _ in throw URLError(.notConnectedToInternet) }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        try seedHomeStoredCopy(root: fixture.downloads.directory, data: audio)
        let home = HomeStore()
        let host = makeHost(fixture: fixture, home: home)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            guard case .failed = home.state else { return false }
            return fixture.downloads.localCopiesSnapshot.generation > 0
        }
        try await Task.sleep(for: .milliseconds(500))
        try await host.settle(milliseconds: 120)
        let failed = try host.snapshot()

        stub.setHandler { request in
            if request.url?.path == "/api/v1/home" {
                return HomeTestStubResponse(json: homeTestEmptyJSON)
            }
            return HomeTestStubResponse(status: 404, json: "{}")
        }
        await home.refresh(client: fixture.session.client)
        guard case .loaded = home.state else {
            Issue.record("Expected Home retry to load the feed")
            return
        }
        try await host.settle(milliseconds: 180)
        let recovered = try host.snapshot()
        #expect(recovered.hasVisibleContent)
        #expect(failed.sha256 != recovered.sha256)
        #expect(differingPixels(failed, recovered) > 100)
    }
}
