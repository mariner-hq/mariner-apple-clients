import AVFoundation
import CryptoKit
import Foundation
import MarinerKit
import Testing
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
        _ copies: [(itemId: String, downloadID: String, title: String, payload: Data)]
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
        let store = DownloadsStore(directory: root)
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
