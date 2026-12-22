import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import MarinerKit
@testable import Mariner

@MainActor
enum MiniPlayerTestSupport {
    static let client = MarinerClient(baseURL: URL(string: "http://mariner.test:7797")!)

    static func writeSilence(seconds: Double = 30) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCapacity: AVAudioFrameCount = 64_000
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity))
        let chunks = max(1, Int(ceil(seconds * 16_000 / Double(frameCapacity))))
        for _ in 0..<chunks {
            buffer.frameLength = frameCapacity
            let channel = try #require(buffer.floatChannelData)
            channel[0].update(repeating: 0, count: Int(buffer.frameLength))
            try file.write(from: buffer)
        }
        return url
    }

    static func silenceData(seconds: Double = 8) throws -> Data {
        let url = try writeSilence(seconds: seconds)
        defer { try? FileManager.default.removeItem(at: url) }
        return try Data(contentsOf: url)
    }

    static func makeStoredCopies(
        _ copies: [(itemId: String, downloadID: String, title: String, payload: Data)],
        playbackProbe: DownloadsStore.PlaybackProbe? = nil
    ) async throws -> (store: DownloadsStore, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        for copy in copies {
            let folder = root.appendingPathComponent(copy.itemId, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let json = """
            {"id":"\(copy.downloadID)","user_id":"u1","media_item_id":"\(copy.itemId)",\
            "title":"\(copy.title)","status":"ready","tier_name":"720p","container":"mp4",\
            "video_codec":"h264","audio_codec":"aac","estimated_bytes":\(copy.payload.count),\
            "file_size":\(copy.payload.count),"created_at":1700000000}
            """
            let download = try decoder.decode(DownloadItem.self, from: Data(json.utf8))
            let diskName = "copy_\(digest(copy.downloadID))"
            try copy.payload.write(to: folder.appendingPathComponent("\(diskName).mp4"))
            struct DiskRecord: Codable {
                let item: DownloadItem
                let bytes: Int
            }
            try JSONEncoder().encode(DiskRecord(item: download, bytes: copy.payload.count))
                .write(to: folder.appendingPathComponent("\(diskName).json"))
        }
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            playbackProbe: playbackProbe ?? { _ in true }
        )
        await store.restoreLocalCopies()
        return (store, root)
    }

    static func waitUntil(
        timeout: Duration = .seconds(4),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    static func makeReadyModel(
        item: MediaItem,
        seconds: Double = 40,
        position: Double = 12
    ) async throws -> (model: PlayerModel, url: URL) {
        let url = try writeSilence(seconds: seconds)
        let model = PlayerModel()
        await model.loadOffline(item: item, localURL: url)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.seek(to: position)
        await model.engine.handle(.timeControl(.playing))
        return (model, url)
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

@Suite("Mini-player test support")
@MainActor
struct MiniPlayerTestSupportTests {
    @Test("silent WAV fixture prepares an account-scoped stored copy")
    func fixturesPrepareCleanly() async throws {
        let payload = try MiniPlayerTestSupport.silenceData(seconds: 0.2)
        #expect(payload.count > 44)
        let (store, root) = try await MiniPlayerTestSupport.makeStoredCopies([
            (itemId: "fixture", downloadID: "d1", title: "Fixture", payload: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(store.localPlaybackCopy(for: "fixture", downloadID: "d1") != nil)
        #expect(store.localURL(for: "fixture", downloadID: "d1") != nil)
        #expect(store.localPlaybackCopy(for: "fixture", downloadID: "missing") == nil)
    }
}

final class MiniPlayerNotificationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

final class MiniPlayerUnexpectedRequestURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Issue.record("Unexpected API request during local mini-player playback")
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }

    override func stopLoading() {}
}

final class MiniPlayerStubURLProtocol: URLProtocol {
    struct Stub: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            body: Data = Data()
        ) {
            self.status = status
            self.headers = headers
            self.body = body
        }

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            json: String
        ) {
            self.init(status: status, headers: headers, body: Data(json.utf8))
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Stub

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: Handler?

        func set(_ handler: Handler?) {
            lock.withLock { self.handler = handler }
        }

        func current() -> Handler? {
            lock.withLock { handler }
        }
    }

    private static let registry = Registry()

    static func setHandler(_ handler: Handler?) {
        registry.set(handler)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.registry.current() else {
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

final class MiniPlayerRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        lock.withLock { storage.append(request) }
    }

    func count(path: String, method: String? = nil) -> Int {
        requests.filter { request in
            request.url?.path == path && (method == nil || request.httpMethod == method)
        }.count
    }
}

final class MiniPlayerSavedStateCursor: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double?

    init(_ value: Double? = nil) {
        self.value = value
    }

    func set(_ position: Double) {
        lock.withLock { value = position }
    }

    func position() -> Double? {
        lock.withLock { value }
    }
}

final class MiniPlayerHomeRefreshRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var scopes: [String?] = []

    func record(_ notification: Notification) {
        lock.withLock { scopes.append(notification.object as? String) }
    }

    var count: Int {
        lock.withLock { scopes.count }
    }

    var objects: [String?] {
        lock.withLock { scopes }
    }
}

@MainActor
final class MiniPlayerSuspension {
    private var released = false
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var enteredWaiter: CheckedContinuation<Void, Never>?

    func suspend() async {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        if released { return }
        await withCheckedContinuation { continuation in
            if released {
                continuation.resume()
            } else {
                waiter = continuation
            }
        }
    }

    func waitUntilSuspended() async {
        if entered { return }
        await withCheckedContinuation { continuation in
            if entered {
                continuation.resume()
            } else {
                enteredWaiter = continuation
            }
        }
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}

@MainActor
final class MiniPlayerFakePlayer: PlaybackPlayer {
    var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    var currentTimeSeconds: Double = 0
    var itemDurationSeconds: Double = 0
    var hasItem = false
    var isExternalPlaybackAllowed = false
    var supportsPlaybackRate = true
    var supportsPlaybackQualityPreference = false
    var supportsAudioTrackSelection = false
    var installed: [(url: URL, headers: [String: String])] = []
    var clearCalls = 0
    var playCalls = 0
    var pauseCalls = 0
    var seekCalls: [Double] = []
    var seekNowCalls: [Double] = []
    var assetDuration: Double?

    func install(url: URL, headers: [String: String]) {
        hasItem = true
        installed.append((url, headers))
    }

    func clearItem() {
        hasItem = false
        clearCalls += 1
    }

    func play() { playCalls += 1 }

    func pause() { pauseCalls += 1 }

    func seek(toSeconds seconds: Double) async {
        seekCalls.append(seconds)
        currentTimeSeconds = seconds
    }

    func seekNow(toSeconds seconds: Double) {
        seekNowCalls.append(seconds)
        currentTimeSeconds = seconds
    }

    func setVolume(_ volume: Float) {}
    func setPlaybackRate(_ rate: Double) {}
    func applyPlaybackQualityPreference(_ cap: PlaybackQualityCap?) {}

    func loadAudioOptions() async -> PlaybackAudioSelection? { nil }

    func selectAudioOption(_ id: String) -> PlaybackAudioApplyOutcome { .unavailable }

    func assetDurationSeconds(for url: URL) async -> Double? { assetDuration }
}

@MainActor
final class MiniPlayerFakeService: PlaybackService {
    var streamURLResult: URL?
    var headers: [String: String] = [:]
    var hlsSession: HlsSession?
    var startCalls: [(itemId: String, startSeconds: Double, clientSessionId: String, subtitleTrackId: String?)] = []
    var waitPaths: [String] = []
    var endCalls: [(sessionId: String, clientSessionId: String)] = []
    var savedStates: [(itemId: String, position: Double, duration: Double)] = []
    var saveError: Error?
    var endError: Error?
    var saveSuspension: MiniPlayerSuspension?
    var endSuspension: MiniPlayerSuspension?
    var onSave: ((String, Double) -> Void)?
    var resolvedBaseURL = URL(string: "http://mariner.test:7797")!

    func streamURL(itemId: String) -> URL? { streamURLResult }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        try await startHlsSession(
            itemId: itemId,
            startSeconds: startSeconds,
            clientSessionId: clientSessionId,
            subtitleTrackId: nil
        )
    }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String,
        subtitleTrackId: String?
    ) async throws -> HlsSession {
        startCalls.append((itemId, startSeconds, clientSessionId, subtitleTrackId))
        guard let hlsSession else { throw MarinerError.invalidResponse }
        return hlsSession
    }

    func waitForPlaylist(path: String) async throws {
        waitPaths.append(path)
    }

    func resolvedURL(forPath path: String) -> URL? {
        URL(string: path, relativeTo: resolvedBaseURL)?.absoluteURL
    }

    func mediaRequestHeaders() -> [String: String] { headers }

    func endHlsSession(sessionId: String, clientSessionId: String) async throws {
        endCalls.append((sessionId, clientSessionId))
        await endSuspension?.suspend()
        if let endError { throw endError }
    }

    func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws {
        savedStates.append((itemId, position, duration))
        await saveSuspension?.suspend()
        if let saveError { throw saveError }
        onSave?(itemId, position)
    }
}

extension MiniPlayerTestSupport {
    nonisolated static func onlineItemJSON(id: String) -> String {
        let title = id == "m1" ? "Arrival" : id
        return #"{"id":"\#(id)","library_id":"movies","title":"\#(title)","duration_seconds":600,"favorited":false}"#
    }

    nonisolated static let onlineTechnicalJSON = #"{"probe_state":"ok","audio_tracks":[],"summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":600}}"#
    nonisolated static let onlineHLSTechnicalJSON = #"{"probe_state":"ok","audio_tracks":[],"summary":{"container":"mkv","video_codec":"h264","audio_codec":"aac","duration_seconds":600}}"#
    nonisolated static let onlinePreferencesJSON = #"{"preferences":[]}"#

    nonisolated static func playbackStateJSON(itemId: String, position: Double) -> String {
        #"{"media_item_id":"\#(itemId)","position_seconds":\#(position),"duration_seconds":600,"completed":false,"updated_at":1}"#
    }

    static func makeStubSession(handler: @escaping MiniPlayerStubURLProtocol.Handler) -> URLSession {
        MiniPlayerStubURLProtocol.setHandler(handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MiniPlayerStubURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }

    static func clearStubHandler() {
        MiniPlayerStubURLProtocol.setHandler(nil)
    }
}
