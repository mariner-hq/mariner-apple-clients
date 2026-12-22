import Foundation
import Testing
@testable import MarinerKit

@Suite("Playback media isolation")
@MainActor
struct PlaybackMediaIsolationTests {
    private let expectedHeaders = ["Authorization": "Bearer synthetic-isolation-marker"]

    @Test("Compatibility media request default keeps web behavior and avoids non-web headers")
    func compatibilityDefault() throws {
        let service = LegacyHeaderPlaybackService()
        service.headers = expectedHeaders
        let web = try #require(URL(string: "https://legacy.test/mount/api/v1/items/m1/stream"))
        let local = URL(fileURLWithPath: "/tmp/synthetic-offline.mp4")
        let custom = try #require(URL(string: "mariner-media://legacy.test/media"))
        let scoped = service.mediaRequest(for: web)
        #expect(scoped.url == web)
        #expect(scoped.headers == expectedHeaders)
        #expect(service.mediaRequest(for: local).headers.isEmpty)
        #expect(service.mediaRequest(for: custom).headers.isEmpty)
    }

    @Test("Engine drops headers for non-web media sources before installing a player item")
    func engineDropsNonWebHeaders() async throws {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        service.streamURLResult = URL(fileURLWithPath: "/tmp/synthetic-direct.mp4")
        service.headers = expectedHeaders
        let engine = PlaybackEngine(player: player, service: service, recordsProgress: false)
        await engine.prepareForLoad(itemId: "local-direct")
        try await engine.startDirect(
            itemId: "local-direct",
            resume: 0,
            knownDuration: 10,
            volume: nil
        )
        #expect(player.installed.count == 1)
        #expect(player.installed.last?.url == service.streamURLResult)
        #expect(player.installed.last?.headers.isEmpty == true)
        await engine.tearDown()?.value
    }
}

@MainActor
private final class LegacyHeaderPlaybackService: PlaybackService {
    var headers: [String: String] = [:]

    func streamURL(itemId: String) -> URL? { nil }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        throw MarinerError.invalidResponse
    }

    func waitForPlaylist(path: String) async throws {}

    func resolvedURL(forPath path: String) -> URL? { nil }

    func mediaRequestHeaders() -> [String: String] { headers }

    func endHlsSession(sessionId: String, clientSessionId: String) async throws {}

    func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws {}
}
