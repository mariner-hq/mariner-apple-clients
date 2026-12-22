import Foundation
import Testing
@testable import MarinerKit

@Suite("Playlist preparation and production playback service")
@MainActor
struct PlayerStreamWaiterTests {
    private let stub = StubSession()
    private let path = "/api/v1/hls/s/master.m3u8"
    private var client: MarinerClient {
        MarinerClient(baseURL: URL(string: "https://mariner.test/mount")!, token: "fixture",
                      session: stub.session, retryPolicy: .none)
    }

    @Test("Warmup retries 404 and 503, then close saves content time and releases the correct reader")
    func warmup() async throws {
        defer { stub.invalidate() }
        let playlists = RequestLog()
        let releases = RequestLog()
        let updates = RequestLog()
        stub.setHandler { request in
            switch request.httpMethod {
            case "DELETE":
                releases.append(request)
                return .init(status: 204)
            case "PUT":
                updates.append(request)
                return .init(status: 204)
            default:
                if request.url?.lastPathComponent == "hls" {
                    return .init(json: """
                        {"session_id":"s","master_playlist_url":"/api/v1/hls/s/master.m3u8",
                         "active_tiers":[],"duration_seconds":3600,"start_seconds":12}
                        """)
                }
                playlists.append(request)
                switch playlists.requests.count {
                case 1: return .init(status: 404)
                case 2: return .init(status: 503)
                default: return .init(body: Data("#EXTM3U".utf8))
                }
            }
        }
        let player = FakePlaybackPlayer()
        let service = ClientPlaybackService(client: client)
        let engine = PlaybackEngine(player: player, service: service, clientSessionId: "reader")
        await engine.prepareForLoad(itemId: "movie")
        try await engine.startHls(itemId: "movie", resume: 12, knownDuration: 0, volume: nil)
        #expect(playlists.requests.map { $0.url?.path } == Array(repeating: "/mount" + path, count: 3))
        #expect(player.installed.count == 1)
        #expect(player.installed.first?.url == playlists.requests.last?.url)
        #expect(player.installed.first?.headers == service.mediaRequestHeaders())
        await engine.seek(toContentSeconds: 45)
        await engine.tearDown()?.value
        #expect(engine.tearDown() == nil)
        #expect(!player.hasItem)
        #expect(updates.requests.count == 1)
        let update = try #require(updates.requests.first)
        #expect(update.url?.path == "/mount/api/v1/items/movie/playback-state")
        let body = try #require(JSONSerialization.jsonObject(with: requestBodyData(update)) as? [String: Double])
        #expect(body == ["position_seconds": 45, "duration_seconds": 3600])
        #expect(releases.requests.count == 1)
        let release = try #require(releases.requests.first?.url)
        #expect(release.path == "/mount/api/v1/hls/s")
        #expect(release.query == "client_session_id=reader")
    }

    @Test("Session expiry is terminal and an elapsed deadline never starts another request")
    func terminalErrors() async {
        defer { stub.invalidate() }
        let log = RequestLog()
        stub.setHandler { request in
            log.append(request)
            return .init(status: 401)
        }
        await #expect(throws: MarinerError.unauthorized) {
            try await PlayerStreamWaiter.waitForPlaylist(path: path, client: client)
        }
        await #expect(throws: MarinerError.server(status: 408, code: "timeout", message: strings.player.streamTimeout)) {
            try await PlayerStreamWaiter.waitForPlaylist(path: path, client: client, deadline: .now)
        }
        #expect(log.requests.count == 1)
    }

    @Test("An unavailable 503 with Retry-After retries before returning the playlist")
    func unavailableRetriesBeforeSuccess() async throws {
        defer { stub.invalidate() }
        let log = RequestLog()
        stub.setHandler { request in
            log.append(request)
            if log.requests.count == 1 {
                return .init(
                    status: 503,
                    headers: ["Retry-After": "5"],
                    json: #"{"code":"service_unavailable","message":"/var/lib/mariner/secret"}"#
                )
            }
            return .init(body: Data("#EXTM3U".utf8))
        }
        try await PlayerStreamWaiter.waitForPlaylist(
            path: path,
            client: client,
            deadline: .now + .seconds(2)
        )
        #expect(log.requests.count == 2)
    }

    @Test("Cancellation stops preparation before entry or during a pending response", arguments: [true, false])
    func cancellation(inFlight: Bool) async {
        defer { stub.invalidate() }
        let gate = PlaybackSuspension()
        let log = RequestLog()
        stub.setHandler { request in
            log.append(request)
            var response = MockURLProtocol.Stub(status: 503)
            response.beforeDelivery = { await gate.suspend() }
            return response
        }
        let wait = Task { try await PlayerStreamWaiter.waitForPlaylist(path: path, client: client) }
        if inFlight { await gate.waitUntilSuspended() }
        wait.cancel()
        gate.resume()
        await #expect(throws: CancellationError.self) { try await wait.value }
        #expect(log.requests.count == (inFlight ? 1 : 0))
    }
}
