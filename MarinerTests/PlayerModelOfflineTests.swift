import AVFoundation
import Foundation
import MarinerKit
import Synchronization
import Testing
@testable import Mariner

@Suite("Player model offline playback isolation")
@MainActor
struct PlayerModelOfflineTests {
    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")

    private func writeSilence() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64_000))
        buffer.frameLength = buffer.frameCapacity
        let channel = try #require(buffer.floatChannelData)
        channel[0].update(repeating: 0, count: Int(buffer.frameLength))
        try file.write(from: buffer)
    }

    @Test("local playback sends no progress or media requests across ticks, retry, end and dismissal")
    func offlinePlaybackIsolation() async throws {
        defer {
            RecordingURLProtocol.reset()
            try? FileManager.default.removeItem(at: url)
        }
        try writeSilence()
        RecordingURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let baseURL = try #require(URL(string: "https://mariner.test"))
        let client = MarinerClient(baseURL: baseURL, token: "viewer", session: session)
        let item = MediaItem(
            id: "offline-1",
            libraryId: "downloads",
            title: "Offline copy",
            favorited: false
        )
        let model = PlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(item: item, localURL: url, client: client)
        #expect(model.engine.sourceKind == .offline)
        #expect(RecordingURLProtocol.requests().isEmpty)

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(1))
        await model.engine.handle(.timeMoved(3))
        #expect(RecordingURLProtocol.requests().isEmpty)
        #expect(!model.authExpired)

        await model.retry(client: client)
        #expect(model.engine.sourceKind == .offline)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeMoved(2))
        await model.engine.handle(.reachedEnd)
        #expect(RecordingURLProtocol.requests().isEmpty)
        #expect(!model.authExpired)

        model.tearDown()
        #expect(RecordingURLProtocol.requests().isEmpty)
    }
}

private final class RecordingURLProtocol: URLProtocol {
    private static let recorded = Mutex<[String]>([])

    static func requests() -> [String] {
        recorded.withLock { $0 }
    }

    static func reset() {
        recorded.withLock { $0 = [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.absoluteString ?? ""
        Self.recorded.withLock { $0.append("\(method) \(path)") }
        let responseURL = request.url ?? URL(fileURLWithPath: "/")
        let response = HTTPURLResponse(
            url: responseURL,
            statusCode: 401,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
