import Foundation
import Testing
@testable import MarinerKit

@MainActor
@Suite("Next episode offers", .serialized, .timeLimit(.minutes(1)))
struct NextUpOfferTests {
    private let episode = MediaItem(id: "e2", libraryId: "tv", title: "Next", favorited: false)

    @Test("autoplay waits the configured interval, bounded to 0...30", arguments: [-1, 0, 3, 31])
    func countdown(wait: Int) async {
        let offer = NextUpOffer(item: episode, preferences: .init(nextUpWait: wait))
        var ticks: [Int] = []
        let advances = await offer.countDown { ticks.append(offer.remaining ?? -1) }
        #expect(advances)
        #expect(ticks == Array(stride(from: min(wait, 30), to: 0, by: -1)))
    }

    @Test("Stay on the final tick, cancellation and disabled autoplay prevent advancement")
    func cancelled() async {
        let offer = NextUpOffer(item: episode, preferences: .init(nextUpWait: 1))
        let dismissed = await offer.countDown { offer.dismiss() }
        #expect(!dismissed)
        #expect(offer.remaining == nil)
        let cancelled = NextUpOffer(item: episode, preferences: .init())
        let interrupted = await cancelled.countDown { throw CancellationError() }
        #expect(!interrupted)
        let manual = NextUpOffer(item: episode, preferences: .init(autoplayNext: false, nextUpWait: 0))
        #expect(await manual.countDown() == false)
    }

    @Test("a failed preference change stops the clock and a successful retry restores control")
    func switchAutoplay() async throws {
        let stub = StubSession { _ in .init(status: 422, json: #"{"code":"invalid","message":"Rejected"}"#) }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try #require(URL(string: "https://mariner.test")), token: "t", session: stub.session)
        let offer = NextUpOffer(item: episode, preferences: .init(nextUpWait: 2))
        let advanced = await offer.countDown { await offer.setAutoplay(false, client: client) }
        #expect(!advanced)
        #expect(offer.errorMessage != nil)
        #expect(offer.remaining == nil)
        for enabled in [false, true] {
            stub.setHandler { request in
                #expect(request.url?.path == "/api/v1/me/preferences/playback.autoplay_next")
                return .init(json: #"{"key":"playback.autoplay_next","value":\#(enabled),"applied":true,"source":"profile"}"#)
            }
            await offer.setAutoplay(enabled, client: client)
            #expect(offer.autoplay == enabled)
            #expect(offer.remaining == (enabled ? 2 : nil))
            #expect(offer.errorMessage == nil)
        }
    }

    @Test("expiry belongs to the active offer only", arguments: [false, true])
    func lateExpiry(dismiss: Bool) async throws {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in
            barrier.hold(.init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#))
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try #require(URL(string: "https://mariner.test")), token: "t", session: stub.session)
        let offer = NextUpOffer(item: episode, preferences: .init())
        let write = Task { await offer.setAutoplay(false, client: client) }
        await barrier.waitForRequest()
        #expect(offer.isSaving && offer.remaining == nil)
        if dismiss { offer.dismiss() }
        barrier.release()
        await write.value
        #expect(offer.authExpired == !dismiss)
        #expect(!offer.isSaving)
        #expect(offer.remaining == nil)
    }
}
