import Combine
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

    func count(_ path: String) -> Int {
        lock.withLock { storage.filter { $0 == path }.count }
    }
}

// MARK: - Fixtures

private let homeTestBaseURL = URL(string: "http://mariner.home.test:7797")!
private let homeTestEmptyJSON = """
{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}
"""

private func homeTestItemJSON(
    id: String = "local-film",
    libraryId: String = "movies",
    title: String = "Library Film",
    overview: String = "Real library detail",
    poster: String? = nil,
    backdrop: String? = nil
) -> String {
    var fields = [
        #""id":"\#(id)""#,
        #""library_id":"\#(libraryId)""#,
        #""title":"\#(title)""#,
        #""year":2021"#,
        #""runtime":100"#,
        #""overview":"\#(overview)""#,
        #""favorited":false"#,
    ]
    if let poster { fields.append(#""poster_url":"\#(poster)""#) }
    if let backdrop { fields.append(#""backdrop_url":"\#(backdrop)""#) }
    return "{" + fields.joined(separator: ",") + "}"
}

private func homeTestPNGData(
    size: CGSize = CGSize(width: 16, height: 24),
    red: CGFloat = 0.08,
    green: CGFloat = 0.54,
    blue: CGFloat = 0.62
) -> Data {
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.pngData { context in
        UIColor(red: red, green: green, blue: blue, alpha: 1).setFill()
        context.fill(CGRect(origin: .zero, size: size))
    }
}

@MainActor
private func homeTestMagentaPixelCount(_ snapshot: RenderSnapshot) -> Int {
    snapshot.pixelCount { red, green, blue in
        red > 210 && green < 70 && blue > 140
    }
}

private func homeTestAuthJSON(
    userID: String = "u2",
    username: String = "bob",
    displayName: String = "Bob"
) -> String {
    """
    {"token":"home-token-two","user":{"id":"\(userID)","username":"\(username)",
     "is_admin":false,"profile":{"id":"profile-\(userID)","display_name":"\(displayName)",
     "kind":"standard"}}}
    """
}

private func homeTestDownloadJSON(
    id: String = "d-prepared",
    mediaItemId: String = "m1",
    title: String = "Prepared Film",
    status: String = "preparing"
) -> String {
    """
    {"id":"\(id)","user_id":"u1","media_item_id":"\(mediaItemId)","title":"\(title)",
     "status":"\(status)","tier_name":"720p","container":"mp4","video_codec":"h264",
     "audio_codec":"aac","estimated_bytes":1000,"created_at":1700000000}
    """
}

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
        kind: String = "standard",
        enrichmentPolicy: LocalItemEnrichmentStore.Policy = .standard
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
            offline: offline,
            enrichmentPolicy: enrichmentPolicy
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
private final class HomeTestSheetState: ObservableObject {
    @Published var helpReplayPresented = false
    @Published var partyRoomsPresented = false
    @Published var showsDownloads = false
}

private struct HomeTestSheetControls: View {
    let client: MarinerClient
    @ObservedObject var sheets: HomeTestSheetState

    var body: some View {
        HStack(spacing: 4) {
            ShellMenuView(tourReplayPresented: $sheets.helpReplayPresented)
            PartyIndicatorView(client: client, roomsPresented: $sheets.partyRoomsPresented)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }
}

private struct HomeTestModalHost: View {
    let store: HomeStore
    let client: MarinerClient
    let sessionStore: SessionStore
    let downloads: DownloadsStore
    let player: PlayerSession
    let discovery: PartyDiscoveryStore
    let gate: LocalItemSheetGate
    @ObservedObject var sheets: HomeTestSheetState

    var body: some View {
        ZStack(alignment: .topTrailing) {
            HomeView(store: store, client: client, displayName: "Ada")
            HomeTestSheetControls(client: client, sheets: sheets)
        }
        .environment(sessionStore)
        .environment(downloads)
        .environment(player)
        .environment(discovery)
        .environment(\.localItemSheetGate, gate)
        .environment(\.localItemShellObstructed, false)
        .environment(\.scenePhase, .active)
        .environment(\.viewerNavigation, .full)
    }
}

private struct HomeTestDownloadOptionsHost: View {
    let sessionStore: SessionStore
    let downloads: DownloadsStore
    let player: PlayerSession
    let client: MarinerClient
    @ObservedObject var state: HomeTestSheetState

    var body: some View {
        DownloadOptionsView(
            itemId: "m1",
            title: "Summary Film",
            client: client,
            showsDownloads: $state.showsDownloads
        )
        .environment(sessionStore)
        .environment(downloads)
        .environment(player)
        .environment(\.scenePhase, .active)
    }
}

@MainActor
private func homeTestWaitUntil(
    timeout: Duration = .seconds(5),
    label: String = "",
    _ condition: @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    if condition() { return }
    throw HomeTestTimeout(label: label)
}

private struct HomeTestTimeout: Error, CustomStringConvertible {
    let label: String

    var description: String {
        label.isEmpty
            ? "Timed out waiting for Home offline downloads state"
            : "Timed out waiting for \(label)"
    }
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
            .environment(\.localItemDemandAllowed, true)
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

    @Test("Production Home rearms a visible card after failed enrichment and feed recovery 0 to 1")
    func productionHomeInitialRecoveryRearms() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let paths = HomeTestRequestPaths()
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/home" {
                throw URLError(.notConnectedToInternet)
            }
            if path == "/api/v1/items/local-film" {
                return HomeTestStubResponse(json: "{malformed")
            }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        try await seedHomeResume(in: fixture, audio: audio)
        let home = HomeStore()
        let host = makeHost(fixture: fixture, home: home)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film") == 1
                && fixture.store.itemEnrichment?.cachedItemCount == 0
        }
        guard case .failed = home.state else {
            Issue.record("Expected the first Home load to fail")
            return
        }
        #expect(fixture.store.itemEnrichment?.unavailableIDs.contains("local-film") == false)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            switch path {
            case "/api/v1/home":
                return HomeTestStubResponse(json: homeTestEmptyJSON)
            case "/api/v1/items/local-film":
                return HomeTestStubResponse(json: homeTestItemJSON())
            case "/api/v1/parties":
                return HomeTestStubResponse(json: "[]")
            default:
                return HomeTestStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
        }
        await home.refresh(client: fixture.session.client)
        try await homeTestWaitUntil {
            home.feedRevision == 1
                && paths.count("/api/v1/items/local-film") == 2
                && fixture.store.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Library Film"
        }
        #expect(paths.count("/api/v1/items/local-film") == 2)
    }

    @Test("Cold production Home-only demand fetches exact metadata and updates the card without Downloads")
    func productionHomeColdDemandUpdatesCard() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let paths = HomeTestRequestPaths()
        let itemGate = HomeTestBlockingGate()
        let imageData = homeTestPNGData(red: 0.95, green: 0.08, blue: 0.72)
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            switch path {
            case "/api/v1/home":
                return HomeTestStubResponse(json: homeTestEmptyJSON)
            case "/api/v1/items/local-film":
                itemGate.wait()
                return HomeTestStubResponse(
                    json: homeTestItemJSON(
                        title: "Library Film",
                        poster: "/api/v1/items/local-film/images/poster"
                    )
                )
            case "/api/v1/items/local-film/images/poster":
                return HomeTestStubResponse(
                    headers: ["Content-Type": "image/png"],
                    body: imageData
                )
            case "/api/v1/parties":
                return HomeTestStubResponse(json: "[]")
            default:
                return HomeTestStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        defer { itemGate.release() }
        #expect(fixture.store.itemEnrichment?.cachedItemCount == 0)
        try await seedHomeResume(in: fixture, audio: audio)
        let home = HomeStore()
        let loader = ArtworkImageLoader(namespace: fixture.session.client.cacheNamespace)
        let host = makeHost(fixture: fixture, home: home, artworkLoader: loader)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            if case .loaded = home.state { return true }
            return false
        }
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film") == 1
                && fixture.downloads.localPlaybackCopy(
                    for: "local-film",
                    downloadID: "selected"
                ) != nil
        }
        try await host.settle(milliseconds: 200)
        let localSnapshot = try host.snapshot()
        #expect(localSnapshot.hasVisibleContent)
        #expect(homeTestMagentaPixelCount(localSnapshot) == 0)
        #expect(fixture.store.itemEnrichment?.cachedItemCount == 0)

        itemGate.release()
        try await homeTestWaitUntil {
            fixture.store.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                == "Library Film"
                && paths.count("/api/v1/items/local-film/images/poster") >= 1
                && ((try? host.snapshot()).map(homeTestMagentaPixelCount) ?? 0) > 0
        }
        let enrichedSnapshot = try host.snapshot()
        #expect(enrichedSnapshot.sha256 != localSnapshot.sha256)
        #expect(homeTestMagentaPixelCount(enrichedSnapshot) > 0)
        #expect(paths.count("/api/v1/items/local-film") == 1)
        #expect(paths.count("/api/v1/downloads") == 0)
        #expect(fixture.store.itemEnrichment?.cachedItemCount == 1)
    }

    @Test("Production Home reuses valid exact metadata without redundant demand")
    func productionHomeReusesValidExactMetadata() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let paths = HomeTestRequestPaths()
        let imageData = homeTestPNGData(red: 0.95, green: 0.08, blue: 0.72)
        let feedJSON = """
        {"libraries":[{"id":"movies","name":"Movies","type":"movie","path":"/movies","scan_status":"idle","item_count":1}],
         "featured":[],"continue_watching":[],"up_next":[],
         "favorites":[{"id":"local-film","library_id":"movies","title":"Feed Film","year":2021,
           "favorited":false}],
         "recently_added":[]}
        """
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            switch path {
            case "/api/v1/home":
                return HomeTestStubResponse(json: feedJSON)
            case "/api/v1/items/local-film/images/cached-poster":
                return HomeTestStubResponse(
                    headers: ["Content-Type": "image/png"],
                    body: imageData
                )
            case "/api/v1/parties":
                return HomeTestStubResponse(json: "[]")
            default:
                return HomeTestStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        try await seedHomeResume(in: fixture, audio: audio)
        let home = HomeStore()
        await home.load(client: fixture.session.client)
        guard case .loaded = home.state else {
            Issue.record("Expected Home feed to load before exact cache reuse")
            return
        }
        fixture.store.itemEnrichment?.seed(
            LocalItemMetadata(
                id: "local-film",
                libraryId: "movies",
                title: "Cached Film",
                year: 2021,
                posterUrl: "/api/v1/items/local-film/images/cached-poster"
            ),
            client: fixture.session.client
        )
        #expect(fixture.store.itemEnrichment?.cachedItemCount == 1)
        let loader = ArtworkImageLoader(namespace: fixture.session.client.cacheNamespace)
        let host = makeHost(fixture: fixture, home: home, artworkLoader: loader)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            home.localItemMetadata(for: "local-film")?.displayTitle == "Feed Film"
                && paths.count("/api/v1/items/local-film/images/cached-poster") >= 1
                && ((try? host.snapshot()).map(homeTestMagentaPixelCount) ?? 0) > 0
        }
        try await host.settle(milliseconds: 160)
        #expect(
            fixture.store.itemEnrichment?.metadata(
                for: "local-film",
                fallback: home.localItemMetadata(for: "local-film")
            )?.displayTitle == "Cached Film"
        )
        #expect(paths.count("/api/v1/items/local-film") == 0)
        #expect(paths.count("/api/v1/downloads") == 0)
        #expect(fixture.store.itemEnrichment?.cachedItemCount == 1)
    }

    @Test("Invalidating Home fallback metadata removes rendered fallback before fresh response")
    func productionHomeFallbackIndexInvalidation() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let paths = HomeTestRequestPaths()
        let itemGate = HomeTestBlockingGate()
        let imageData = homeTestPNGData(red: 0.95, green: 0.08, blue: 0.72)
        let feedJSON = """
        {"libraries":[{"id":"movies","name":"Movies","type":"movie","path":"/movies","scan_status":"idle","item_count":1}],
         "featured":[],"continue_watching":[],"up_next":[],
         "favorites":[{"id":"local-film","library_id":"movies","title":"Feed Film","year":2021,
           "favorited":false}],
         "recently_added":[]}
        """
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            switch path {
            case "/api/v1/home":
                return HomeTestStubResponse(json: feedJSON)
            case "/api/v1/items/local-film":
                itemGate.wait()
                return HomeTestStubResponse(
                    json: homeTestItemJSON(
                        title: "Library Film",
                        poster: "/api/v1/items/local-film/images/poster"
                    )
                )
            case "/api/v1/items/local-film/images/poster":
                return HomeTestStubResponse(
                    headers: ["Content-Type": "image/png"],
                    body: imageData
                )
            case "/api/v1/parties":
                return HomeTestStubResponse(json: "[]")
            default:
                return HomeTestStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        defer { itemGate.release() }
        try await seedHomeResume(in: fixture, audio: audio)
        let home = HomeStore()
        let loader = ArtworkImageLoader(namespace: fixture.session.client.cacheNamespace)
        let host = makeHost(fixture: fixture, home: home, artworkLoader: loader)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            if case .loaded = home.state { return true }
            return false
        }
        try await homeTestWaitUntil {
            home.localItemMetadata(for: "local-film")?.displayTitle == "Feed Film"
                && paths.count("/api/v1/items/local-film") == 1
                && fixture.downloads.localPlaybackCopy(
                    for: "local-film",
                    downloadID: "selected"
                ) != nil
        }
        try await host.settle(milliseconds: 240)
        let fallbackSnapshot = try host.snapshot()
        #expect(fallbackSnapshot.hasVisibleContent)

        home.invalidateLocalItemMetadata()
        #expect(home.localItemMetadata(for: "local-film") == nil)
        try await homeTestWaitUntil(label: "Home fallback removal rerendered") {
            ((try? host.snapshot()).map(\.sha256) ?? fallbackSnapshot.sha256)
                != fallbackSnapshot.sha256
        }
        let invalidatedSnapshot = try host.snapshot()
        #expect(invalidatedSnapshot.sha256 != fallbackSnapshot.sha256)
        #expect(paths.count("/api/v1/home") == 1)
        #expect(paths.count("/api/v1/items/local-film") == 1)

        itemGate.release()
        try await homeTestWaitUntil {
            fixture.store.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                == "Library Film"
                && ((try? host.snapshot()).map(\.sha256) ?? "") != invalidatedSnapshot.sha256
        }
        #expect(
            fixture.store.itemEnrichment?.metadata(
                for: "local-film",
                fallback: home.localItemMetadata(for: "local-film")
            )?.displayTitle == "Library Film"
        )
    }

    @Test("Production Home makes zero hidden requests and rearms when the full player closes")
    func productionHomeHiddenDemand() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)

        let playerPaths = HomeTestRequestPaths()
        let playerStub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            playerPaths.record(path)
            if path == "/api/v1/home" { return HomeTestStubResponse(json: homeTestEmptyJSON) }
            if path == "/api/v1/items/local-film" {
                return HomeTestStubResponse(json: homeTestItemJSON())
            }
            if path == "/api/v1/parties" { return HomeTestStubResponse(json: "[]") }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { await playerStub.invalidate() }
        let playerFixture = try HomeTestSessionFixture(stub: playerStub)
        defer { playerFixture.tearDown() }
        try await seedHomeResume(in: playerFixture, audio: audio)
        playerFixture.player.play(itemId: "other", client: playerFixture.session.client)
        let playerHome = HomeStore()
        let playerHost = makeHost(fixture: playerFixture, home: playerHome)
        defer { playerHost.tearDown() }
        try await homeTestWaitUntil {
            if case .loaded = playerHome.state {
                return playerFixture.player.isFullPlayerPresented
            }
            return false
        }
        try await Task.sleep(for: .milliseconds(250))
        #expect(playerPaths.count("/api/v1/items/local-film") == 0)
        playerFixture.player.minimize()
        try await homeTestWaitUntil {
            playerPaths.count("/api/v1/items/local-film") == 1
        }

        let sheetPaths = HomeTestRequestPaths()
        let sheetStub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            sheetPaths.record(path)
            if path == "/api/v1/home" { return HomeTestStubResponse(json: homeTestEmptyJSON) }
            if path == "/api/v1/items/local-film" {
                return HomeTestStubResponse(json: homeTestItemJSON())
            }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { await sheetStub.invalidate() }
        let sheetFixture = try HomeTestSessionFixture(stub: sheetStub)
        defer { sheetFixture.tearDown() }
        try await seedHomeResume(in: sheetFixture, audio: audio)
        let sheetHome = HomeStore()
        let sheetHost = makeHost(
            fixture: sheetFixture,
            home: sheetHome,
            shellObstructed: true
        )
        defer { sheetHost.tearDown() }
        try await homeTestWaitUntil {
            if case .loaded = sheetHome.state { return true }
            return false
        }
        try await Task.sleep(for: .milliseconds(250))
        #expect(sheetPaths.count("/api/v1/items/local-film") == 0)

        let inactivePaths = HomeTestRequestPaths()
        let inactiveStub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            inactivePaths.record(path)
            if path == "/api/v1/home" { return HomeTestStubResponse(json: homeTestEmptyJSON) }
            if path == "/api/v1/items/local-film" {
                return HomeTestStubResponse(json: homeTestItemJSON())
            }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { await inactiveStub.invalidate() }
        let inactiveFixture = try HomeTestSessionFixture(stub: inactiveStub)
        defer { inactiveFixture.tearDown() }
        try await seedHomeResume(in: inactiveFixture, audio: audio)
        let inactiveHome = HomeStore()
        let inactiveHost = makeHost(
            fixture: inactiveFixture,
            home: inactiveHome,
            scenePhase: .inactive
        )
        defer { inactiveHost.tearDown() }
        try await homeTestWaitUntil {
            if case .loaded = inactiveHome.state { return true }
            return false
        }
        try await Task.sleep(for: .milliseconds(250))
        #expect(inactivePaths.count("/api/v1/items/local-film") == 0)
    }

    @Test("Production Home pauses demand behind actual Help replay and party room sheets")
    func productionHomeRealModalSheetsGateDemand() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let paths = HomeTestRequestPaths()
        let homeGate = HomeTestBlockingGate()
        let partiesJSON = """
        [{"id":"p1","item_id":"m1","item_title":"Room Film",
          "poster_url":"/api/v1/items/m1/images/poster","state":"lobby",
          "seat_count":1,"created_by_name":"Ada"}]
        """
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            switch path {
            case "/api/v1/home":
                homeGate.wait()
                return HomeTestStubResponse(json: homeTestEmptyJSON)
            case "/api/v1/items/local-film":
                return HomeTestStubResponse(json: homeTestItemJSON())
            case "/api/v1/parties":
                return HomeTestStubResponse(json: partiesJSON)
            default:
                return HomeTestStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        defer { homeGate.release() }
        try await seedHomeResume(in: fixture, audio: audio)
        let home = HomeStore()
        let discovery = PartyDiscoveryStore(client: fixture.session.client)
        await discovery.refresh(client: fixture.session.client)
        #expect(discovery.activeRooms.count == 1)
        let gate = LocalItemSheetGate()
        let sheets = HomeTestSheetState()
        let root = HostedRenderHarness.prepared(
            HomeTestModalHost(
                store: home,
                client: fixture.session.client,
                sessionStore: fixture.store,
                downloads: fixture.downloads,
                player: fixture.player,
                discovery: discovery,
                gate: gate,
                sheets: sheets
            ),
            locale: .en
        )
        .frame(width: size.width, height: size.height)
        let host = HostedRenderHost(root: root, size: size)
        defer { host.tearDown() }
        try await homeTestWaitUntil { paths.count("/api/v1/home") == 1 }

        sheets.helpReplayPresented = true
        try await homeTestWaitUntil { host.hasPresentedContent() && gate.isPresented }
        try await host.settle(milliseconds: 160)
        let helpPresented = try #require(try host.presentedSnapshot())
        #expect(helpPresented.hasVisibleContent)
        homeGate.release()
        try await homeTestWaitUntil {
            if case .loaded = home.state { return true }
            return false
        }
        try await host.settle(milliseconds: 160)
        try await Task.sleep(for: .milliseconds(240))
        #expect(paths.count("/api/v1/items/local-film") == 0)
        #expect(fixture.downloads.localPlaybackCopy(for: "local-film", downloadID: "selected") != nil)

        sheets.helpReplayPresented = false
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film") == 1
                && fixture.store.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Library Film"
        }
        try await homeTestWaitUntil { !host.hasPresentedContent() }
        try await host.settle(milliseconds: 160)

        sheets.partyRoomsPresented = true
        try await homeTestWaitUntil { host.hasPresentedContent() && gate.isPresented }
        try await host.settle(milliseconds: 160)
        let roomsPresented = try #require(try host.presentedSnapshot())
        #expect(roomsPresented.hasVisibleContent)
        fixture.store.itemEnrichment?.refresh(client: fixture.session.client)
        try await Task.sleep(for: .milliseconds(240))
        #expect(paths.count("/api/v1/items/local-film") == 1)

        sheets.partyRoomsPresented = false
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film") == 2
                && fixture.store.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Library Film"
        }
        try await homeTestWaitUntil { !host.hasPresentedContent() }
        #expect(!gate.isPresented)
    }

    @Test("DownloadOptions demand hides behind pushed Downloads and never seeds supplied metadata")
    func productionDownloadOptionsHidesDemandBehindPush() async throws {
        let paths = HomeTestRequestPaths()
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/items/m1" {
                if paths.count("/api/v1/items/m1") == 1 {
                    return HomeTestStubResponse(
                        status: 404,
                        json: #"{"code":"not_found","message":"missing"}"#
                    )
                }
                return HomeTestStubResponse(
                    json: homeTestItemJSON(id: "m1", title: "Verified Film")
                )
            }
            if path == "/api/v1/downloads" {
                return HomeTestStubResponse(json: "[]")
            }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let state = HomeTestSheetState()
        let root = HostedRenderHarness.prepared(
            HomeTestDownloadOptionsHost(
                sessionStore: fixture.store,
                downloads: fixture.downloads,
                player: fixture.player,
                client: fixture.session.client,
                state: state
            ),
            locale: .en
        )
        .frame(width: size.width, height: size.height)
        let host = HostedRenderHost(root: root, size: size)
        defer { host.tearDown() }
        try await homeTestWaitUntil(label: "initial DownloadOptions demand denied") {
            paths.count("/api/v1/items/m1") == 1
                && fixture.store.itemEnrichment?.unavailableIDs.contains("m1") == true
        }
        #expect(fixture.store.itemEnrichment?.metadata(for: "m1") == nil)

        state.showsDownloads = true
        try await host.settle(milliseconds: 240)
        try await homeTestWaitUntil(label: "Downloads destination pushed") {
            paths.contains("/api/v1/downloads")
        }
        fixture.store.itemEnrichment?.refresh(client: fixture.session.client)
        try await Task.sleep(for: .milliseconds(240))
        #expect(paths.count("/api/v1/items/m1") == 1)

        state.showsDownloads = false
        try await host.settle(milliseconds: 240)
        try await homeTestWaitUntil(label: "DownloadOptions demand recovered on pop") {
            paths.count("/api/v1/items/m1") == 2
                && fixture.store.itemEnrichment?.metadata(for: "m1")?.displayTitle
                    == "Verified Film"
        }
    }

    @Test("Stale detail seed from another account cannot populate current enrichment")
    func staleDetailSeedDoesNotCrossAccounts() async throws {
        let paths = HomeTestRequestPaths()
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            switch path {
            case "/api/v1/auth/login":
                return HomeTestStubResponse(
                    headers: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "mariner_device=home-device-two; Path=/",
                    ],
                    json: homeTestAuthJSON()
                )
            case "/api/v1/auth/logout":
                return HomeTestStubResponse(status: 204, headers: [:], body: Data())
            case "/api/v1/items/m1":
                return HomeTestStubResponse(
                    json: homeTestItemJSON(id: "m1", title: "Account Film")
                )
            case "/api/v1/items/m1/technical-info":
                return HomeTestStubResponse(json: #"{"probe_state":"pending"}"#)
            case "/api/v1/parties":
                return HomeTestStubResponse(json: "[]")
            default:
                return HomeTestStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let oldClient = fixture.session.client
        _ = try await fixture.store.signIn(
            serverAddress: homeTestBaseURL.absoluteString,
            username: "bob",
            password: "fixture"
        )
        let current = try #require(fixture.store.currentSession)
        #expect(current.user.id == "u2")
        #expect(current.client.cacheNamespace != oldClient.cacheNamespace)
        let currentDownloads = try #require(fixture.store.downloads)
        let currentEnrichment = try #require(fixture.store.itemEnrichment)
        let discovery = PartyDiscoveryStore(client: oldClient)
        defer { fixture.store.signOut() }
        let root = HostedRenderHarness.prepared(
            ItemDetailView(itemId: "m1", client: oldClient)
                .environment(fixture.store)
                .environment(currentDownloads)
                .environment(discovery)
                .environment(\.scenePhase, .active)
                .environment(\.viewerNavigation, .full),
            locale: .en
        )
        .frame(width: size.width, height: size.height)
        let host = HostedRenderHost(root: root, size: size)
        defer { host.tearDown() }
        try await homeTestWaitUntil { paths.count("/api/v1/items/m1") == 1 }
        try await host.settle(milliseconds: 160)
        #expect(currentEnrichment.cachedItemCount == 0)
        #expect(currentEnrichment.metadata(for: "m1") == nil)
        #expect(paths.count("/api/v1/items/m1") == 1)
    }

    @Test("Production Home updates on denial and recovery even after stale feed fallback")
    func productionHomeDeniedRefreshRemovesFeedFallback() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let paths = HomeTestRequestPaths()
        let imageData = homeTestPNGData(red: 0.95, green: 0.08, blue: 0.72)
        let feedJSON = """
        {"libraries":[{"id":"movies","name":"Movies","type":"movie","path":"/movies","scan_status":"idle","item_count":1}],
         "featured":[],"continue_watching":[],"up_next":[],
         "favorites":[{"id":"local-film","library_id":"movies","title":"Feed Film","year":2021,
           "favorited":false}],
         "recently_added":[]}
        """
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/home" { return HomeTestStubResponse(json: feedJSON) }
            if path == "/api/v1/items/local-film" {
                return HomeTestStubResponse(
                    json: homeTestItemJSON(
                        poster: "/api/v1/items/local-film/images/poster"
                    )
                )
            }
            if path == "/api/v1/items/local-film/images/poster" {
                return HomeTestStubResponse(
                    headers: ["Content-Type": "image/png"],
                    body: imageData
                )
            }
            if path == "/api/v1/parties" { return HomeTestStubResponse(json: "[]") }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let loader = ArtworkImageLoader(namespace: fixture.session.client.cacheNamespace)
        try await seedHomeResume(in: fixture, audio: audio)
        let home = HomeStore()
        let host = makeHost(fixture: fixture, home: home, artworkLoader: loader)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film") == 1
                && fixture.store.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Library Film"
        }
        try await homeTestWaitUntil(label: "verified local poster rendered") {
            paths.count("/api/v1/items/local-film/images/poster") >= 1
                && ((try? host.snapshot()).map(homeTestMagentaPixelCount) ?? 0) > 0
        }
        let verifiedSnapshot = try host.snapshot()
        #expect(verifiedSnapshot.hasVisibleContent)
        #expect(homeTestMagentaPixelCount(verifiedSnapshot) > 0)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/home" { return HomeTestStubResponse(json: feedJSON) }
            if path == "/api/v1/items/local-film" {
                return HomeTestStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
            if path == "/api/v1/parties" { return HomeTestStubResponse(json: "[]") }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        fixture.store.itemEnrichment?.refresh(client: fixture.session.client)
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film") == 2
                && fixture.store.itemEnrichment?.unavailableIDs.contains("local-film") == true
        }
        try await homeTestWaitUntil {
            ((try? host.snapshot()).map(homeTestMagentaPixelCount) ?? 1) == 0
        }
        let deniedSnapshot = try host.snapshot()
        #expect(
            fixture.store.itemEnrichment?.metadata(
                for: "local-film",
                fallback: home.localItemMetadata(for: "local-film")
            ) == nil
        )
        #expect(home.localItemMetadata(for: "local-film")?.displayTitle == "Feed Film")
        #expect(deniedSnapshot.sha256 != verifiedSnapshot.sha256)
        #expect(homeTestMagentaPixelCount(deniedSnapshot) == 0)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/home" { return HomeTestStubResponse(json: feedJSON) }
            if path == "/api/v1/items/local-film" {
                return HomeTestStubResponse(
                    json: homeTestItemJSON(
                        title: "Recovered Film",
                        poster: "/api/v1/items/local-film/images/poster-two"
                    )
                )
            }
            if path == "/api/v1/items/local-film/images/poster-two" {
                return HomeTestStubResponse(
                    headers: ["Content-Type": "image/png"],
                    body: imageData
                )
            }
            if path == "/api/v1/parties" { return HomeTestStubResponse(json: "[]") }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        fixture.store.itemEnrichment?.refresh(client: fixture.session.client)
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film") == 3
                && fixture.store.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Recovered Film"
        }
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film/images/poster-two") >= 1
                && ((try? host.snapshot()).map(homeTestMagentaPixelCount) ?? 0) > 0
        }
        let recoveredSnapshot = try host.snapshot()
        #expect(
            fixture.store.itemEnrichment?.metadata(
                for: "local-film",
                fallback: home.localItemMetadata(for: "local-film")
            )?.displayTitle == "Recovered Film"
        )
        #expect(home.localItemMetadata(for: "local-film")?.displayTitle == "Feed Film")
        #expect(recoveredSnapshot.sha256 != deniedSnapshot.sha256)
        #expect(recoveredSnapshot.sha256 != verifiedSnapshot.sha256)
        #expect(homeTestMagentaPixelCount(recoveredSnapshot) > 0)
    }

    @Test("Production Home rearms after negative-cache expiry")
    func productionHomeNegativeExpiryRearms() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let paths = HomeTestRequestPaths()
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/home" { return HomeTestStubResponse(json: homeTestEmptyJSON) }
            if path == "/api/v1/items/local-film" {
                let count = paths.count("/api/v1/items/local-film")
                if count == 1 {
                    return HomeTestStubResponse(
                        status: 404,
                        json: #"{"code":"not_found","message":"missing"}"#
                    )
                }
                return HomeTestStubResponse(json: homeTestItemJSON())
            }
            if path == "/api/v1/parties" { return HomeTestStubResponse(json: "[]") }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(
            stub: stub,
            enrichmentPolicy: .init(negativeTTL: .milliseconds(150))
        )
        defer { fixture.tearDown() }
        try await seedHomeResume(in: fixture, audio: audio)
        let home = HomeStore()
        let host = makeHost(fixture: fixture, home: home)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film") == 1
                && fixture.store.itemEnrichment?.unavailableIDs.contains("local-film") == true
        }
        #expect(
            fixture.store.itemEnrichment?.metadata(
                for: "local-film",
                fallback: home.localItemMetadata(for: "local-film")
            ) == nil
        )
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/local-film") == 2
                && fixture.store.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Library Film"
        }
    }

    @Test("Production Downloads dedupes real original and prepared rows and clears art on denied refresh")
    func productionDownloadsDedupeAndDeniedRefresh() async throws {
        let audio = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        let paths = HomeTestRequestPaths()
        let imageData = homeTestPNGData(red: 0.95, green: 0.08, blue: 0.72)
        let stub = HomeTestStubSession { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/downloads" {
                return HomeTestStubResponse(
                    json: "[\(homeTestDownloadJSON(id: "d-prepared", mediaItemId: "m1"))]"
                )
            }
            if path == "/api/v1/items/m1" {
                return HomeTestStubResponse(
                    json: homeTestItemJSON(
                        id: "m1",
                        title: "Art Film",
                        poster: "/api/v1/items/m1/images/poster"
                    )
                )
            }
            if path == "/api/v1/items/m1/images/poster" {
                return HomeTestStubResponse(
                    headers: ["Content-Type": "image/png"],
                    body: imageData
                )
            }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        defer { await stub.invalidate() }
        let fixture = try HomeTestSessionFixture(stub: stub)
        defer { fixture.tearDown() }
        let loader = ArtworkImageLoader(namespace: fixture.session.client.cacheNamespace)
        try seedHomeStoredCopy(
            root: fixture.downloads.directory,
            itemID: "m1",
            downloadID: "original-m1",
            title: "Original Local",
            original: true,
            data: audio
        )
        await fixture.downloads.restoreLocalCopies()
        let host = makeDownloadsHost(fixture: fixture, artworkLoader: loader)
        defer { host.tearDown() }
        try await homeTestWaitUntil {
            fixture.downloads.items.count == 2
                && fixture.store.itemEnrichment?.metadata(for: "m1")?.displayTitle
                    == "Art Film"
                && paths.count("/api/v1/items/m1") == 1
        }
        #expect(fixture.downloads.items.map(\.mediaItemId) == ["m1", "m1"])
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/m1/images/poster") >= 1
        }
        try await homeTestWaitUntil {
            ((try? host.snapshot()).map(homeTestMagentaPixelCount) ?? 0) > 0
        }
        let withArt = try host.snapshot()
        #expect(withArt.hasVisibleContent)
        #expect(homeTestMagentaPixelCount(withArt) > 0)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/downloads" {
                return HomeTestStubResponse(
                    json: "[\(homeTestDownloadJSON(id: "d-prepared", mediaItemId: "m1"))]"
                )
            }
            if path == "/api/v1/items/m1" {
                return HomeTestStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        fixture.store.itemEnrichment?.refresh(client: fixture.session.client)
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/m1") == 2
                && fixture.store.itemEnrichment?.unavailableIDs.contains("m1") == true
        }
        try await homeTestWaitUntil {
            ((try? host.snapshot()).map(homeTestMagentaPixelCount) ?? 1) == 0
        }
        let denied = try host.snapshot()
        #expect(denied.sha256 != withArt.sha256)
        #expect(homeTestMagentaPixelCount(denied) == 0)
        #expect(fixture.store.itemEnrichment?.metadata(for: "m1") == nil)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/downloads" {
                return HomeTestStubResponse(
                    json: "[\(homeTestDownloadJSON(id: "d-prepared", mediaItemId: "m1"))]"
                )
            }
            if path == "/api/v1/items/m1" {
                return HomeTestStubResponse(json: "{malformed")
            }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        fixture.store.itemEnrichment?.refresh(client: fixture.session.client)
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/m1") == 3
                && fixture.store.itemEnrichment?.metadata(for: "m1") == nil
        }
        #expect(fixture.store.itemEnrichment?.unavailableIDs.contains("m1") == true)

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            paths.record(path)
            if path == "/api/v1/downloads" {
                return HomeTestStubResponse(
                    json: "[\(homeTestDownloadJSON(id: "d-prepared", mediaItemId: "m1"))]"
                )
            }
            if path == "/api/v1/items/m1" {
                return HomeTestStubResponse(
                    json: homeTestItemJSON(
                        id: "m1",
                        title: "Art Film",
                        poster: "/api/v1/items/m1/images/poster"
                    )
                )
            }
            if path == "/api/v1/items/m1/images/poster" {
                return HomeTestStubResponse(
                    headers: ["Content-Type": "image/png"],
                    body: imageData
                )
            }
            return HomeTestStubResponse(
                status: 404,
                json: #"{"code":"not_found","message":"missing"}"#
            )
        }
        fixture.store.itemEnrichment?.refresh(client: fixture.session.client)
        try await homeTestWaitUntil {
            paths.count("/api/v1/items/m1") == 4
                && fixture.store.itemEnrichment?.metadata(for: "m1")?.displayTitle
                    == "Art Film"
        }
        try await homeTestWaitUntil {
            ((try? host.snapshot()).map(homeTestMagentaPixelCount) ?? 0) > 0
        }
        let recovered = try host.snapshot()
        #expect(recovered.sha256 != denied.sha256)
        #expect(homeTestMagentaPixelCount(recovered) > 0)
    }

    @Test("Production Downloads makes zero hidden requests and rearms when visible")
    func productionDownloadsHiddenDemand() async throws {
        let imageData = homeTestPNGData()
        let makeStub: (HomeTestRequestPaths) -> HomeTestStubSession = { paths in
            HomeTestStubSession { request in
                let path = request.url?.path ?? ""
                paths.record(path)
                if path == "/api/v1/downloads" {
                    return HomeTestStubResponse(
                        json: "[\(homeTestDownloadJSON(id: "d-prepared", mediaItemId: "m1"))]"
                    )
                }
                if path == "/api/v1/items/m1" {
                    return HomeTestStubResponse(
                        json: homeTestItemJSON(
                            id: "m1",
                            title: "Art Film",
                            poster: "/api/v1/items/m1/images/poster"
                        )
                    )
                }
                if path == "/api/v1/items/m1/images/poster" {
                    return HomeTestStubResponse(
                        headers: ["Content-Type": "image/png"],
                        body: imageData
                    )
                }
                return HomeTestStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
        }

        let playerPaths = HomeTestRequestPaths()
        let playerStub = makeStub(playerPaths)
        defer { await playerStub.invalidate() }
        let playerFixture = try HomeTestSessionFixture(stub: playerStub)
        defer { playerFixture.tearDown() }
        playerFixture.player.play(itemId: "other", client: playerFixture.session.client)
        let playerHost = makeDownloadsHost(fixture: playerFixture)
        defer { playerHost.tearDown() }
        try await homeTestWaitUntil {
            playerFixture.downloads.items.count == 1
                && playerFixture.player.isFullPlayerPresented
        }
        try await Task.sleep(for: .milliseconds(250))
        #expect(playerPaths.count("/api/v1/items/m1") == 0)
        playerFixture.player.minimize()
        try await homeTestWaitUntil {
            playerPaths.count("/api/v1/items/m1") == 1
                && playerFixture.store.itemEnrichment?.metadata(for: "m1")?.displayTitle
                    == "Art Film"
        }

        let sheetPaths = HomeTestRequestPaths()
        let sheetStub = makeStub(sheetPaths)
        defer { await sheetStub.invalidate() }
        let sheetFixture = try HomeTestSessionFixture(stub: sheetStub)
        defer { sheetFixture.tearDown() }
        let sheetHost = makeDownloadsHost(
            fixture: sheetFixture,
            shellObstructed: true
        )
        defer { sheetHost.tearDown() }
        try await homeTestWaitUntil { sheetFixture.downloads.items.count == 1 }
        try await Task.sleep(for: .milliseconds(250))
        #expect(sheetPaths.count("/api/v1/items/m1") == 0)

        let inactivePaths = HomeTestRequestPaths()
        let inactiveStub = makeStub(inactivePaths)
        defer { await inactiveStub.invalidate() }
        let inactiveFixture = try HomeTestSessionFixture(stub: inactiveStub)
        defer { inactiveFixture.tearDown() }
        let inactiveHost = makeDownloadsHost(
            fixture: inactiveFixture,
            scenePhase: .inactive
        )
        defer { inactiveHost.tearDown() }
        try await homeTestWaitUntil { inactiveFixture.downloads.items.count == 1 }
        try await Task.sleep(for: .milliseconds(250))
        #expect(inactivePaths.count("/api/v1/items/m1") == 0)
    }

    private func makeDownloadsHost(
        fixture: HomeTestSessionFixture,
        home: HomeStore? = nil,
        scenePhase: ScenePhase = .active,
        shellObstructed: Bool = false,
        hostSize: CGSize? = nil,
        artworkLoader: ArtworkImageLoader? = nil
    ) -> HostedRenderHost<AnyView> {
        let target = hostSize ?? size
        var base = AnyView(
            DownloadsView(client: fixture.session.client)
                .environment(fixture.store)
                .environment(fixture.downloads)
                .environment(fixture.player)
                .environment(\.localItemShellObstructed, shellObstructed)
                .environment(\.scenePhase, scenePhase)
        )
        if let home {
            base = AnyView(base.environment(home))
        }
        if let artworkLoader {
            base = AnyView(base.environment(\.artworkImageLoader, artworkLoader))
        }
        let root = AnyView(
            HostedRenderHarness.prepared(base, locale: .en)
                .frame(width: target.width, height: target.height)
        )
        return HostedRenderHost(root: root, size: target)
    }

    private func makeHost(
        fixture: HomeTestSessionFixture,
        home: HomeStore,
        navigation: MarinerNavSet = .full,
        scenePhase: ScenePhase = .active,
        shellObstructed: Bool = false,
        hostSize: CGSize? = nil,
        artworkLoader: ArtworkImageLoader? = nil
    ) -> HostedRenderHost<AnyView> {
        let target = hostSize ?? size
        var content = AnyView(
            HomeView(
                store: home,
                client: fixture.session.client,
                displayName: "Ada"
            )
            .environment(fixture.store)
            .environment(fixture.downloads)
            .environment(fixture.player)
            .environment(PartyDiscoveryStore(client: fixture.session.client))
            .environment(\.localItemShellObstructed, shellObstructed)
            .environment(\.scenePhase, scenePhase)
            .environment(\.viewerNavigation, navigation)
        )
        if let artworkLoader {
            content = AnyView(content.environment(\.artworkImageLoader, artworkLoader))
        }
        let root = AnyView(
            HostedRenderHarness.prepared(content, locale: .en)
                .frame(width: target.width, height: target.height)
        )
        return HostedRenderHost(root: root, size: target)
    }

    @MainActor
    private func seedHomeResume(
        in fixture: HomeTestSessionFixture,
        itemID: String = "local-film",
        downloadID: String = "selected",
        title: String = "Local File",
        audio: Data
    ) async throws {
        try seedHomeStoredCopy(
            root: fixture.downloads.directory,
            itemID: itemID,
            downloadID: downloadID,
            title: title,
            data: audio
        )
        await fixture.downloads.restoreLocalCopies()
        let copy = try #require(
            fixture.downloads.localPlaybackCopy(for: itemID, downloadID: downloadID)
        )
        try #require(
            await fixture.downloads.saveLocalResume(
                for: copy,
                position: 40,
                duration: 100
            )
        )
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
