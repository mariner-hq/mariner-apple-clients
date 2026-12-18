import AVFoundation
import Foundation
import MarinerKit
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
            try? FileManager.default.removeItem(at: url)
        }
        try writeSilence()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnexpectedPlaybackRequest.self]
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

        await model.loadOffline(item: item, localURL: url)
        #expect(model.engine.sourceKind == .offline)

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(1))
        await model.engine.handle(.timeMoved(3))
        await model.selectSubtitle("remote", client: client)
        #expect(!model.authExpired)

        await model.retry(client: client)
        #expect(model.engine.sourceKind == .offline)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeMoved(2))
        await model.engine.handle(.reachedEnd)
        #expect(!model.authExpired)

        model.tearDown()
        #expect(model.engine.isTornDown)
    }
}

private final class UnexpectedPlaybackRequest: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Issue.record("Unexpected API request during local playback")
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }

    override func stopLoading() {}
}
