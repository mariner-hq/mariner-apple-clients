import Foundation
import Testing
@testable import MarinerKit

@Suite("Player extras polling")
@MainActor
struct PlayerExtrasPollerTests {
    private let stub = StubSession()
    private var client: MarinerClient {
        MarinerClient(baseURL: URL(string: "https://mariner.test")!, token: "fixture",
                      session: stub.session, retryPolicy: RetryPolicy(maxAttempts: 1))
    }

    @Test("Analysis updates are published while missing sprites retry independently")
    func ready() async {
        defer { stub.invalidate() }
        let markers = RequestLog()
        let sprites = RequestLog()
        stub.setHandler { request in
            if request.url?.lastPathComponent == "markers" {
                markers.append(request)
                let status = markers.requests.count == 1 ? "pending" : "completed"
                return .init(json: #"{"markers":[],"analysis_status":"\#(status)"}"#)
            }
            sprites.append(request)
            switch sprites.requests.count {
            case 1: return .init(status: 404)
            case 2: return .init(status: 503)
            default:
                return .init(json: """
                    {"sprite_url":"/sprite.jpg","thumb_width":320,"thumb_height":180,"tile_columns":10,
                     "tile_rows":1,"interval_seconds":10,"frame_count":1,"frames":[{"t":0,"x":0,"y":0}]}
                    """)
            }
        }
        var delays: [Duration] = []
        let poller = PlayerExtrasPoller { delays.append($0) }
        var statuses: [String] = []
        var urls: [String] = []
        poller.startMarkerPolling(itemId: "one", client: client, onMarkers: {
            statuses.append($0.analysisStatus)
        }, onUnauthorized: { Issue.record("Unexpected expiry") })
        poller.startTrickplayPolling(itemId: "one", client: client, onManifest: {
            urls.append($0.spriteUrl)
        }, onUnauthorized: { Issue.record("Unexpected expiry") })
        await poller.markerTask?.value
        await poller.trickplayTask?.value
        #expect(statuses == ["pending", "completed"])
        #expect(urls == ["/sprite.jpg"])
        #expect(delays == Array(repeating: .seconds(5), count: 5))
    }

    @Test("Only pending work retries, with a bound per resource", arguments: [401, 403, 200])
    func limits(status: Int) async {
        defer { stub.invalidate() }
        let log = RequestLog()
        stub.setHandler { request in
            log.append(request)
            guard status == 200 else { return .init(status: status) }
            if request.url?.lastPathComponent == "markers" {
                return .init(json: #"{"markers":[],"analysis_status":"absent"}"#)
            }
            return .init(status: 404)
        }
        let poller = PlayerExtrasPoller { _ in }
        var expiry = 0
        var pending = 0
        poller.startMarkerPolling(itemId: "a", client: client, onMarkers: { response in
            #expect(response.isAnalysisPending)
            pending += 1
        }, onUnauthorized: { expiry += 1 })
        poller.startTrickplayPolling(itemId: "a", client: client, onManifest: { _ in
            Issue.record("Unexpected manifest")
        }, onUnauthorized: { expiry += 1 })
        await poller.markerTask?.value
        await poller.trickplayTask?.value
        #expect(log.requests.count == (status == 200 ? 24 : 2))
        #expect(pending == (status == 200 ? 12 : 0))
        #expect(expiry == (status == 401 ? 2 : 0))
    }

    @Test("Replacing a marker poll during a request discards the old expiry")
    func replacement() async throws {
        defer { stub.invalidate() }
        let gate = PlaybackSuspension()
        stub.setHandler { request in
            if request.url?.path.contains("/old/") == true {
                var response = MockURLProtocol.Stub(status: 401)
                response.beforeDelivery = { await gate.suspend() }
                return response
            }
            return .init(json: #"{"markers":[],"analysis_status":"completed"}"#)
        }
        let poller = PlayerExtrasPoller { _ in }
        var updates: [String] = []
        func start(_ id: String) {
            poller.startMarkerPolling(itemId: id, client: client, onMarkers: { _ in
                updates.append(id)
            }, onUnauthorized: { updates.append("expired") })
        }
        start("old")
        let old = try #require(poller.markerTask)
        await gate.waitUntilSuspended()
        start("new")
        gate.resume()
        await old.value
        await poller.markerTask?.value
        #expect(updates == ["new"])
    }

    @Test("Cancellation and owner release stop both tasks before their first request", arguments: [true, false])
    func stop(explicit: Bool) async throws {
        defer { stub.invalidate() }
        let log = RequestLog()
        stub.setHandler { request in
            log.append(request)
            return .init(status: 401)
        }
        var poller: PlayerExtrasPoller? = PlayerExtrasPoller()
        poller?.startMarkerPolling(itemId: "one", client: client, onMarkers: { _ in
            Issue.record("Unexpected markers")
        }, onUnauthorized: { Issue.record("Unexpected expiry") })
        poller?.startTrickplayPolling(itemId: "one", client: client, onManifest: { _ in
            Issue.record("Unexpected manifest")
        }, onUnauthorized: { Issue.record("Unexpected expiry") })
        let marker = try #require(poller?.markerTask)
        let sprite = try #require(poller?.trickplayTask)
        if explicit { poller?.cancel() } else { poller = nil }
        await marker.value
        await sprite.value
        #expect(marker.isCancelled && sprite.isCancelled)
        #expect(log.requests.isEmpty)
    }
}
