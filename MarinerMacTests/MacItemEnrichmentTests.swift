import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
@testable import MarinerKit
import Observation
import SwiftUI
import Testing
@testable import MarinerMac

@MainActor
@Observable
private final class MacIdentityPresentation {
    var isVisible = true
    var scenePhase: ScenePhase = .active
    var playerPresented = false
    var sheetPresented = false
}

@MainActor
private final class MacIdentityActionRecorder {
    private(set) var opened: [MacMediaTarget] = []
    private(set) var offline: [(itemID: String, downloadID: String)] = []

    func open(_ target: MacMediaTarget) {
        opened.append(target)
    }

    func playOffline(_ itemID: String, _ downloadID: String) {
        offline.append((itemID, downloadID))
    }
}

private struct MacIdentityHomeHost: View {
    let home: HomeStore
    let session: SessionStore.Session
    let sessionStore: SessionStore
    let presentation: MacIdentityPresentation
    let artworkLoader: MacArtworkLoader
    let recorder: MacIdentityActionRecorder

    var body: some View {
        let content = MacHomeView(
            store: home,
            session: session,
            isVisible: presentation.isVisible,
            fullNavigation: false,
            onOpen: { recorder.open($0) },
            navigationSet: .full,
            onOpenDownloads: nil
        )
        .environment(sessionStore)
        .environment(\.macArtworkLoader, artworkLoader)
        .environment(\.marinerLayout, MarinerThemeLayout())
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.colorScheme, .dark)
        .environment(\.scenePhase, presentation.scenePhase)
        .environment(\.macPlayerPresented, presentation.playerPresented)
        .environment(\.macSheetPresented, presentation.sheetPresented)
        .environment(\.macPlayOffline, { itemID, downloadID in
            recorder.playOffline(itemID, downloadID)
        })
        .environment(\.macPlay, { _ in })
        .environment(\.macPlayOnline, { _ in })
        .environment(\.marinerShowsRatingText, true)
        .marinerThemeContext(.marinerDark)
        if let downloads = sessionStore.downloads {
            content.environment(downloads)
        } else {
            content
        }
    }
}

private struct MacIdentityDownloadsHost: View {
    let session: SessionStore.Session
    let sessionStore: SessionStore
    let downloads: DownloadsStore
    let presentation: MacIdentityPresentation
    let artworkLoader: MacArtworkLoader

    var body: some View {
        MacDownloadsView(
            session: session,
            downloads: downloads
        )
        .environment(sessionStore)
        .environment(\.macArtworkLoader, artworkLoader)
        .environment(\.marinerLayout, MarinerThemeLayout())
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.colorScheme, .dark)
        .environment(\.scenePhase, presentation.scenePhase)
        .environment(\.macPlayerPresented, presentation.playerPresented)
        .environment(\.macSheetPresented, presentation.sheetPresented)
        .marinerThemeContext(.marinerDark)
    }
}

private enum MacIdentityGateCase: String, CaseIterable, Sendable {
    case player
    case sheet
    case inactive
}

private enum MacIdentityFixtureError: Error {
    case missingDownloads
}

private final class MacIdentityGate: @unchecked Sendable {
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

private final class MacIdentityArtworkDecoder: MacArtworkDecoding, @unchecked Sendable {
    private let base = MacArtworkDecoder(maxSourcePixels: 64_000_000)
    private let lock = NSLock()
    private var storage: [MacArtworkRendition] = []

    var renditions: [MacArtworkRendition] {
        lock.withLock { storage }
    }

    func decode(_ data: Data, rendition: MacArtworkRendition) async -> MacDecodedArtwork? {
        lock.withLock { storage.append(rendition) }
        return await base.decode(data, rendition: rendition)
    }
}

private func macIdentityAudioData() throws -> Data {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let frameCount: AVAudioFrameCount = 3_200
    do {
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channel = try #require(buffer.floatChannelData)
        channel[0].update(repeating: 0, count: Int(buffer.frameLength))
        try file.write(from: buffer)
    }
    return try Data(contentsOf: url)
}

private func macIdentityPNGData() -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let info = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
        data: nil,
        width: 32,
        height: 48,
        bitsPerComponent: 8,
        bytesPerRow: 32 * 4,
        space: colorSpace,
        bitmapInfo: info
    ) else { return Data() }
    context.setFillColor(red: 0.09, green: 0.55, blue: 0.52, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 48))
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

private func macIdentityItemJSON(
    id: String = "local-film",
    title: String = "Library Film",
    overview: String = "Real library detail",
    poster: String? = nil
) -> String {
    var fields = [
        #""id":"\#(id)""#,
        #""library_id":"movies""#,
        #""title":"\#(title)""#,
        #""year":2021"#,
        #""overview":"\#(overview)""#,
        #""runtime":100"#,
        #""favorited":false"#,
    ]
    if let poster { fields.append(#""poster_url":"\#(poster)""#) }
    return "{" + fields.joined(separator: ",") + "}"
}

private func macIdentityHomeJSON(favorites: [[String: Any]] = []) throws -> String {
    try macPartyJSONString([
        "libraries": [[
            "id": "movies",
            "name": "Movies",
            "type": "movie",
            "path": "/media/movies",
            "scan_status": "idle",
            "item_count": 1,
        ]],
        "featured": [],
        "continue_watching": [],
        "up_next": [],
        "favorites": favorites,
        "recently_added": [],
    ])
}

private func macIdentityDownloadJSON(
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

@MainActor
private func macIdentitySeedResume(
    sessionStore: SessionStore,
    itemID: String = "local-film",
    downloadID: String = "selected"
) async throws {
    guard let downloads = sessionStore.downloads else {
        throw MacIdentityFixtureError.missingDownloads
    }
    try macPlayerSeedDownload(
        root: downloads.directory,
        downloadID: downloadID,
        mediaItemID: itemID,
        title: "Local File",
        container: "wav",
        data: try macIdentityAudioData()
    )
    await downloads.restoreLocalCopies()
    let copy = try #require(
        downloads.localPlaybackCopy(for: itemID, downloadID: downloadID)
    )
    try #require(await downloads.saveLocalResume(for: copy, position: 40, duration: 100))
}

@MainActor
private func macIdentitySeedOriginal(
    sessionStore: SessionStore,
    itemID: String = "m1",
    downloadID: String = "original-m1",
    data: Data
) async throws {
    guard let downloads = sessionStore.downloads else {
        throw MacIdentityFixtureError.missingDownloads
    }
    let folder = downloads.directory.appendingPathComponent(itemID, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let item = try decoder.decode(DownloadItem.self, from: Data("""
    {"id":"\(downloadID)","user_id":"u1","media_item_id":"\(itemID)","title":"Original Local",
     "status":"ready","tier_name":"original","job_id":"local-original","container":"wav",
     "video_codec":"h264","audio_codec":"aac","estimated_bytes":\(data.count),
     "file_size":\(data.count),"created_at":1700000000}
    """.utf8))
    let diskName = "copy_\(macPlayerDigest(downloadID))"
    try data.write(to: folder.appendingPathComponent("\(diskName).\(item.fileExtension)"))
    struct DiskRecord: Codable {
        let item: DownloadItem
        let bytes: Int
    }
    try JSONEncoder().encode(DiskRecord(item: item, bytes: data.count))
        .write(to: folder.appendingPathComponent("\(diskName).json"))
    await downloads.restoreLocalCopies()
}

@Suite("Mac item enrichment hosted", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacItemEnrichmentHostedTests {
    private let strings = AppStrings.forLocale(.en)
    private let hostSize = CGSize(width: 1280, height: 900)

    @Test("Production Home recovers from 0 to 1 with visible demand and separate real controls")
    func productionHomeInitialRecoveryAndControls() async throws {
        let log = MacPartyRequestLog()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/home" {
                throw URLError(.notConnectedToInternet)
            }
            if path == "/api/v1/items/local-film" {
                return .init(json: "{malformed")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        try await macIdentitySeedResume(sessionStore: sessionStore)
        let home = HomeStore()
        await home.load(client: session.client)
        guard case .failed = home.state else {
            Issue.record("Expected the first Home load to fail")
            return
        }
        let presentation = MacIdentityPresentation()
        let artworkLoader = MacArtworkLoader(namespace: session.client.cacheNamespace)
        let recorder = MacIdentityActionRecorder()
        let host = MacPartyHost(
            root: MacIdentityHomeHost(
                home: home,
                session: session,
                sessionStore: sessionStore,
                presentation: presentation,
                artworkLoader: artworkLoader,
                recorder: recorder
            ),
            size: hostSize
        )
        defer {
            host.tearDown()
            sessionStore.downloads?.stopMonitoring()
        }
        try await macPartyWait("failed Home shows local-only play") {
            log.count(path: "/api/v1/items/local-film") == 1
                && host.exists(identifier: "home.continueWatching.play.local-film")
        }
        #expect(home.feedRevision == 0)
        #expect(sessionStore.itemEnrichment?.cachedItemCount == 0)
        #expect(!host.exists(identifier: "home.details.local-film"))

        let successHomeJSON = try macIdentityHomeJSON()
        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            switch path {
            case "/api/v1/home":
                return .init(json: successHomeJSON)
            case "/api/v1/items/local-film":
                return .init(json: macIdentityItemJSON())
            case "/api/v1/parties":
                return .init(json: "[]")
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        await home.refresh(client: session.client)
        try await macPartyWait("0 to 1 recovery rearms visible demand") {
            home.feedRevision == 1
                && log.count(path: "/api/v1/items/local-film") == 2
                && sessionStore.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Library Film"
                && host.exists(identifier: "home.details.local-film")
                && host.exists(identifier: "home.continueWatching.play.local-film")
        }
        try await host.settle()
        let labels = host.accessibilitySnapshot()
        #expect(labels.contains(strings.openDetails("Library Film")))
        #expect(labels.contains("\(strings.home.resume), Library Film"))
        #expect(recorder.opened.isEmpty)
        #expect(recorder.offline.isEmpty)

        try #require(host.press(identifier: "home.details.local-film"))
        try await macPartyWait("local-only details action") {
            recorder.opened == [.item("local-film")]
        }
        #expect(recorder.offline.isEmpty)
        try #require(host.press(identifier: "home.continueWatching.play.local-film"))
        try await macPartyWait("exact local-only resume action") {
            recorder.offline.count == 1
        }
        #expect(recorder.offline.first?.itemID == "local-film")
        #expect(recorder.offline.first?.downloadID == "selected")
        #expect(recorder.opened == [.item("local-film")])
    }

    @Test("Production Home reuses valid exact metadata without redundant demand")
    func productionHomeReusesValidExactMetadata() async throws {
        let fallback = macPartyMovieObject(id: "local-film", title: "Feed Film")
        let feedJSON = try macIdentityHomeJSON(favorites: [fallback])
        let log = MacPartyRequestLog()
        let imageData = macIdentityPNGData()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/home" {
                return .init(json: feedJSON)
            }
            if path == "/api/v1/items/local-film/images/cached-poster" {
                return .init(headers: ["Content-Type": "image/png"], body: imageData)
            }
            if path == "/api/v1/parties" {
                return .init(json: "[]")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        try await macIdentitySeedResume(sessionStore: sessionStore)
        let home = HomeStore()
        await home.load(client: session.client)
        #expect(home.localItemMetadata(for: "local-film")?.displayTitle == "Feed Film")
        sessionStore.itemEnrichment?.seed(
            LocalItemMetadata(
                id: "local-film",
                libraryId: "movies",
                title: "Cached Film",
                year: 2021,
                posterUrl: "/api/v1/items/local-film/images/cached-poster"
            ),
            client: session.client
        )
        #expect(sessionStore.itemEnrichment?.cachedItemCount == 1)
        let presentation = MacIdentityPresentation()
        let artworkLoader = MacArtworkLoader(namespace: session.client.cacheNamespace)
        let recorder = MacIdentityActionRecorder()
        let host = MacPartyHost(
            root: MacIdentityHomeHost(
                home: home,
                session: session,
                sessionStore: sessionStore,
                presentation: presentation,
                artworkLoader: artworkLoader,
                recorder: recorder
            ),
            size: hostSize
        )
        defer {
            host.tearDown()
            sessionStore.downloads?.stopMonitoring()
        }
        try await macPartyWait("cached exact metadata rendered without demand") {
            log.count(path: "/api/v1/items/local-film/images/cached-poster") >= 1
                && sessionStore.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Cached Film"
        }
        try await host.settle()
        let rendered = try host.bitmap()
        #expect(rendered.distinctColors > 2)
        #expect(log.count(path: "/api/v1/items/local-film") == 0)
        #expect(sessionStore.itemEnrichment?.metadata(for: "local-film")?.displayTitle == "Cached Film")
        #expect(sessionStore.itemEnrichment?.cachedItemCount == 1)
    }

    @Test("Invalidating Home fallback metadata removes rendered fallback before fresh response")
    func productionHomeFallbackIndexInvalidation() async throws {
        let fallback = macPartyMovieObject(id: "local-film", title: "Feed Film")
        let feedJSON = try macIdentityHomeJSON(favorites: [fallback])
        let log = MacPartyRequestLog()
        let gate = MacIdentityGate()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/home" {
                return .init(json: feedJSON)
            }
            if path == "/api/v1/items/local-film" {
                gate.wait()
                return .init(json: macIdentityItemJSON())
            }
            if path == "/api/v1/parties" {
                return .init(json: "[]")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        defer { gate.release() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        try await macIdentitySeedResume(sessionStore: sessionStore)
        let home = HomeStore()
        await home.load(client: session.client)
        let presentation = MacIdentityPresentation()
        let artworkLoader = MacArtworkLoader(namespace: session.client.cacheNamespace)
        let recorder = MacIdentityActionRecorder()
        let host = MacPartyHost(
            root: MacIdentityHomeHost(
                home: home,
                session: session,
                sessionStore: sessionStore,
                presentation: presentation,
                artworkLoader: artworkLoader,
                recorder: recorder
            ),
            size: hostSize
        )
        defer {
            host.tearDown()
            sessionStore.downloads?.stopMonitoring()
        }
        try await macPartyWait("fallback metadata renders while exact request waits") {
            log.count(path: "/api/v1/items/local-film") == 1
                && home.localItemMetadata(for: "local-film")?.displayTitle == "Feed Film"
        }
        var fallbackBitmap = try host.bitmap()
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            try await host.settle()
            let next = try host.bitmap()
            guard next.png != fallbackBitmap.png else { break }
            fallbackBitmap = next
        }

        home.invalidateLocalItemMetadata()
        #expect(home.localItemMetadata(for: "local-film") == nil)
        try await macPartyWait("invalidated fallback leaves rendered card") {
            let next = try? host.bitmap()
            return next?.png != fallbackBitmap.png
        }
        try await host.settle()
        let invalidatedBitmap = try host.bitmap()
        #expect(invalidatedBitmap.png != fallbackBitmap.png)
        #expect(log.count(path: "/api/v1/home") == 1)
        #expect(log.count(path: "/api/v1/items/local-film") == 1)

        gate.release()
        try await macPartyWait("exact metadata restores card after invalidation") {
            let next = try? host.bitmap()
            return sessionStore.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                == "Library Film"
                && next?.png != invalidatedBitmap.png
        }
        #expect(log.count(path: "/api/v1/items/local-film") == 1)
    }

    @Test("Production Home makes zero hidden requests behind player, sheet or inactive scene")
    func productionHomeHiddenGates() async throws {
        for gate in MacIdentityGateCase.allCases {
            let log = MacPartyRequestLog()
            let stub = MacPartyStubSession { request in
                log.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/home" {
                    return .init(json: try macIdentityHomeJSON())
                }
                if path == "/api/v1/items/local-film" {
                    return .init(json: macIdentityItemJSON())
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { await stub.invalidate() }
            let (sessionStore, session) = try macPartyMakeSession(stub: stub)
            try await macIdentitySeedResume(sessionStore: sessionStore)
            let home = HomeStore()
            await home.load(client: session.client)
            let presentation = MacIdentityPresentation()
            let artworkLoader = MacArtworkLoader(namespace: session.client.cacheNamespace)
            switch gate {
            case .player:
                presentation.playerPresented = true
            case .sheet:
                presentation.sheetPresented = true
            case .inactive:
                presentation.scenePhase = .inactive
            }
            let recorder = MacIdentityActionRecorder()
            let host = MacPartyHost(
                root: MacIdentityHomeHost(
                    home: home,
                    session: session,
                    sessionStore: sessionStore,
                    presentation: presentation,
                    artworkLoader: artworkLoader,
                    recorder: recorder
                ),
                size: hostSize
            )
            defer {
                host.tearDown()
                sessionStore.downloads?.stopMonitoring()
            }
            try await macPartyWait("loaded hidden Home \(gate.rawValue)") {
                if case .loaded = home.state { return true }
                return false
            }
            try await Task.sleep(for: .milliseconds(250))
            #expect(
                log.count(path: "/api/v1/items/local-film") == 0,
                "Hidden Home made metadata requests behind \(gate.rawValue)"
            )
            presentation.playerPresented = false
            presentation.sheetPresented = false
            presentation.scenePhase = .active
            try await macPartyWait("visible Home rearms after \(gate.rawValue)") {
                log.count(path: "/api/v1/items/local-film") == 1
                    && sessionStore.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                        == "Library Film"
                    && host.exists(identifier: "home.details.local-film")
                    && host.exists(identifier: "home.continueWatching.play.local-film")
            }
        }
    }

    @Test("Production Home denied refresh removes feed fallback and negative expiry rearms")
    func productionHomeDeniedAndNegativeExpiry() async throws {
        let fallback = macPartyMovieObject(id: "local-film", title: "Feed Film")
        var fallbackWithPoster = fallback
        fallbackWithPoster["poster_url"] = "/api/v1/items/local-film/images/poster"
        let fallbackJSON = try macIdentityHomeJSON(favorites: [fallbackWithPoster])
        let log = MacPartyRequestLog()
        let imageData = macIdentityPNGData()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/home" {
                return .init(json: fallbackJSON)
            }
            if path == "/api/v1/items/local-film" {
                return .init(
                    json: macIdentityItemJSON(poster: "/api/v1/items/local-film/images/poster")
                )
            }
            if path == "/api/v1/items/local-film/images/poster" {
                return .init(headers: ["Content-Type": "image/png"], body: imageData)
            }
            if path == "/api/v1/parties" {
                return .init(json: "[]")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        try await macIdentitySeedResume(sessionStore: sessionStore)
        let home = HomeStore()
        await home.load(client: session.client)
        #expect(home.localItemMetadata(for: "local-film")?.displayTitle == "Feed Film")
        let presentation = MacIdentityPresentation()
        let artworkLoader = MacArtworkLoader(namespace: session.client.cacheNamespace)
        let recorder = MacIdentityActionRecorder()
        let host = MacPartyHost(
            root: MacIdentityHomeHost(
                home: home,
                session: session,
                sessionStore: sessionStore,
                presentation: presentation,
                artworkLoader: artworkLoader,
                recorder: recorder
            ),
            size: hostSize
        )
        defer {
            host.tearDown()
            sessionStore.downloads?.stopMonitoring()
        }
        try await macPartyWait("Home verifies exact metadata over fallback") {
            log.count(path: "/api/v1/items/local-film") == 1
                && sessionStore.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Library Film"
                && host.exists(identifier: "home.details.local-film")
        }
        try await host.settle()
        let verified = try host.bitmap()

        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/home" { return .init(json: fallbackJSON) }
            if path == "/api/v1/items/local-film" {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        sessionStore.itemEnrichment?.refresh(client: session.client)
        try await macPartyWait("denied refresh removes stale metadata") {
            log.count(path: "/api/v1/items/local-film") == 2
                && sessionStore.itemEnrichment?.unavailableIDs.contains("local-film") == true
        }
        #expect(
            sessionStore.itemEnrichment?.metadata(
                for: "local-film",
                fallback: home.localItemMetadata(for: "local-film")
            ) == nil
        )
        try await macPartyWait("denied refresh removes details link") {
            !host.exists(identifier: "home.details.local-film")
                && host.exists(identifier: "home.continueWatching.play.local-film")
        }
        try await host.settle()
        let denied = try host.bitmap()
        #expect(denied.png != verified.png)
        let deniedLabels = host.accessibilitySnapshot()
        #expect(!deniedLabels.contains(strings.openDetails("Library Film")))
        #expect(!deniedLabels.contains(strings.openDetails("Feed Film")))

        let expiryLog = MacPartyRequestLog()
        let expiryStub = MacPartyStubSession { request in
            expiryLog.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/home" {
                return .init(json: try macIdentityHomeJSON())
            }
            if path == "/api/v1/items/local-film" {
                if expiryLog.count(path: "/api/v1/items/local-film") == 1 {
                    return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
                }
                return .init(json: macIdentityItemJSON())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await expiryStub.invalidate() }
        let (expiryStore, expirySession) = try macPartyMakeSession(
            stub: expiryStub,
            enrichmentPolicy: .init(negativeTTL: .milliseconds(150))
        )
        try await macIdentitySeedResume(sessionStore: expiryStore)
        let expiryHome = HomeStore()
        await expiryHome.load(client: expirySession.client)
        let expiryPresentation = MacIdentityPresentation()
        let expiryLoader = MacArtworkLoader(namespace: expirySession.client.cacheNamespace)
        let expiryRecorder = MacIdentityActionRecorder()
        let expiryHost = MacPartyHost(
            root: MacIdentityHomeHost(
                home: expiryHome,
                session: expirySession,
                sessionStore: expiryStore,
                presentation: expiryPresentation,
                artworkLoader: expiryLoader,
                recorder: expiryRecorder
            ),
            size: hostSize
        )
        defer {
            expiryHost.tearDown()
            expiryStore.downloads?.stopMonitoring()
        }
        try await macPartyWait("negative state suppresses details") {
            expiryLog.count(path: "/api/v1/items/local-film") == 1
                && expiryStore.itemEnrichment?.unavailableIDs.contains("local-film") == true
                && !expiryHost.exists(identifier: "home.details.local-film")
        }
        try await macPartyWait("negative expiry rearms visible card") {
            expiryLog.count(path: "/api/v1/items/local-film") == 2
                && expiryStore.itemEnrichment?.metadata(for: "local-film")?.displayTitle
                    == "Library Film"
                && expiryHost.exists(identifier: "home.details.local-film")
                && expiryHost.exists(identifier: "home.continueWatching.play.local-film")
        }
    }

    @Test("Production Downloads dedupes original and prepared rows and clears denied artwork")
    func productionDownloadsDedupeAndDeniedRefresh() async throws {
        let audio = try macIdentityAudioData()
        let imageData = macIdentityPNGData()
        let log = MacPartyRequestLog()
        let stub = MacPartyStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/downloads" {
                return .init(json: "[\(macIdentityDownloadJSON())]")
            }
            if path == "/api/v1/items/m1" {
                return .init(
                    json: macIdentityItemJSON(
                        id: "m1",
                        title: "Art Film",
                        poster: "/api/v1/items/m1/images/poster"
                    )
                )
            }
            if path == "/api/v1/items/m1/images/poster" {
                return .init(headers: ["Content-Type": "image/png"], body: imageData)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let downloads = try #require(sessionStore.downloads)
        try await macIdentitySeedOriginal(sessionStore: sessionStore, data: audio)
        let presentation = MacIdentityPresentation()
        let artworkDecoder = MacIdentityArtworkDecoder()
        let artworkLoader = MacArtworkLoader(
            namespace: session.client.cacheNamespace,
            decoder: artworkDecoder
        )
        let host = MacPartyHost(
            root: MacIdentityDownloadsHost(
                session: session,
                sessionStore: sessionStore,
                downloads: downloads,
                presentation: presentation,
                artworkLoader: artworkLoader
            ),
            size: hostSize
        )
        defer {
            host.tearDown()
            downloads.stopMonitoring()
        }
        try await macPartyWait("original and prepared rows share one enriched item") {
            downloads.items.count == 2
                && downloads.items.allSatisfy { $0.mediaItemId == "m1" }
                && sessionStore.itemEnrichment?.metadata(for: "m1")?.displayTitle == "Art Film"
                && log.count(path: "/api/v1/items/m1") == 1
        }
        try await host.settle()
        try await macPartyWait("Downloads loads thumbnail art") {
            log.count(path: "/api/v1/items/m1/images/poster") >= 1
        }
        try await host.settle()
        let withArt = try host.bitmap()
        #expect(withArt.distinctColors > 2)
        #expect(artworkDecoder.renditions.contains(.thumbnail))

        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/downloads" {
                return .init(json: "[\(macIdentityDownloadJSON())]")
            }
            if path == "/api/v1/items/m1" {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        sessionStore.itemEnrichment?.refresh(client: session.client)
        try await macPartyWait("denied Downloads refresh clears metadata") {
            log.count(path: "/api/v1/items/m1") == 2
                && sessionStore.itemEnrichment?.unavailableIDs.contains("m1") == true
                && sessionStore.itemEnrichment?.metadata(for: "m1") == nil
        }
        try await host.settle()
        let denied = try host.bitmap()
        #expect(denied.png != withArt.png)
        #expect(downloads.items.count == 2)
    }

    @Test("DownloadOptions does not seed summary metadata on open")
    func downloadOptionsDoesNotSeedSummaryMetadata() async throws {
        let log = MacPartyRequestLog()
        let stub = MacPartyStubSession { request in
            log.append(request)
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macPartyMakeSession(stub: stub)
        let downloads = try #require(sessionStore.downloads)
        let item = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Summary Film",
            posterUrl: "/api/v1/items/m1/images/poster"
        )
        let artworkLoader = MacArtworkLoader(namespace: session.client.cacheNamespace)
        let host = MacPartyHost(
            root: MacDownloadOptionsView(item: item, session: session, downloads: downloads)
                .environment(sessionStore)
                .environment(\.macArtworkLoader, artworkLoader)
                .environment(\.marinerLayout, MarinerThemeLayout())
                .environment(\.locale, Locale(identifier: "en"))
                .marinerThemeContext(.marinerDark)
                .frame(width: 560, height: 760),
            size: CGSize(width: 560, height: 760)
        )
        defer {
            host.tearDown()
            downloads.stopMonitoring()
            downloads.invalidate()
        }
        try await macPartyWait("download options request starts") {
            log.count(path: "/api/v1/items/m1/download/options") == 1
        }
        try await host.settle()
        #expect(sessionStore.itemEnrichment?.cachedItemCount == 0)
        #expect(sessionStore.itemEnrichment?.metadata(for: "m1") == nil)
        #expect(log.count(path: "/api/v1/items/m1") == 0)
    }

    @Test("Production Downloads makes zero hidden requests behind player, sheet or inactive scene")
    func productionDownloadsHiddenGates() async throws {
        for gate in MacIdentityGateCase.allCases {
            let log = MacPartyRequestLog()
            let stub = MacPartyStubSession { request in
                log.append(request)
                let path = request.url?.path ?? ""
                if path == "/api/v1/downloads" {
                    return .init(json: "[\(macIdentityDownloadJSON())]")
                }
                if path == "/api/v1/items/m1" {
                    return .init(
                        json: macIdentityItemJSON(id: "m1", title: "Art Film")
                    )
                }
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            defer { await stub.invalidate() }
            let (sessionStore, session) = try macPartyMakeSession(stub: stub)
            let downloads = try #require(sessionStore.downloads)
            let presentation = MacIdentityPresentation()
            let artworkLoader = MacArtworkLoader(namespace: session.client.cacheNamespace)
            switch gate {
            case .player:
                presentation.playerPresented = true
            case .sheet:
                presentation.sheetPresented = true
            case .inactive:
                presentation.scenePhase = .inactive
            }
            let host = MacPartyHost(
                root: MacIdentityDownloadsHost(
                    session: session,
                    sessionStore: sessionStore,
                    downloads: downloads,
                    presentation: presentation,
                    artworkLoader: artworkLoader
                ),
                size: hostSize
            )
            defer {
                host.tearDown()
                downloads.stopMonitoring()
            }
            try await macPartyWait("loaded hidden Downloads \(gate.rawValue)") {
                downloads.items.count == 1
            }
            try await Task.sleep(for: .milliseconds(250))
            #expect(
                log.count(path: "/api/v1/items/m1") == 0,
                "Hidden Downloads made metadata requests behind \(gate.rawValue)"
            )
            presentation.playerPresented = false
            presentation.sheetPresented = false
            presentation.scenePhase = .active
            try await macPartyWait("visible Downloads rearms after \(gate.rawValue)") {
                log.count(path: "/api/v1/items/m1") == 1
                    && sessionStore.itemEnrichment?.metadata(for: "m1")?.displayTitle
                        == "Art Film"
                    && downloads.items.count == 1
            }
        }
    }
}
