import Foundation
import Testing
@testable import MarinerKit

private final class PartyStreamHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<PartyRoomEvent, Error>.Continuation?

    func store(_ continuation: AsyncThrowingStream<PartyRoomEvent, Error>.Continuation) {
        lock.withLock { self.continuation = continuation }
    }

    func yield(_ event: PartyRoomEvent) {
        _ = lock.withLock { continuation }?.yield(event)
    }

    func finish() {
        let current = lock.withLock {
            let value = continuation
            continuation = nil
            return value
        }
        current?.finish()
    }
}

@Suite("Party reconnect races")
@MainActor
struct PartyReconnectRaceTests {
    @Test("a cancellation error from the stream stops without reconnect or resync")
    func cancellationErrorStops() async {
        let source = FakePartyEventSource()
        source.streams = [{ fakePartyStream(events: [], error: CancellationError()) }]
        source.fetchResults = [.success(fakePartyDetail(id: "p1"))]

        var sleeps: [Double] = []
        var resyncs = 0
        var events = 0
        var accessLost = 0
        var removed = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { _ in events += 1 },
            onResync: { _ in resyncs += 1 },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(source.streamIds == ["p1"])
        #expect(source.fetchIds.isEmpty)
        #expect(sleeps.isEmpty)
        #expect(resyncs == 0)
        #expect(events == 0)
        #expect(accessLost == 0)
        #expect(removed == 0)
    }

    @Test("a failing reconnect sleep aborts before resync or another connection")
    func sleepFailureStops() async {
        let source = FakePartyEventSource()
        source.streams = [
            { fakePartyStream(events: [], error: MarinerError.transport("dropped")) },
        ]
        source.fetchResults = [.success(fakePartyDetail(id: "p1"))]

        var resyncs = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { _ in },
            onResync: { _ in resyncs += 1 },
            onUnauthorized: {},
            sleep: { _ in throw CancellationError() }
        )

        await stream.run()

        #expect(source.streamIds == ["p1"])
        #expect(source.fetchIds.isEmpty)
        #expect(resyncs == 0)
    }

    @Test("resync cancellation stops quietly instead of reporting access or removal")
    func resyncCancellationStops() async {
        let source = FakePartyEventSource()
        source.streams = [
            { fakePartyStream(events: [], error: MarinerError.transport("dropped")) },
        ]
        source.fetchResults = [.failure(CancellationError())]

        var sleeps: [Double] = []
        var resyncs = 0
        var accessLost = 0
        var removed = 0
        var unauthorized = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            viewerId: "u1",
            onEvent: { _ in },
            onResync: { _ in resyncs += 1 },
            onUnauthorized: { unauthorized += 1 },
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(sleeps == [1])
        #expect(source.streamIds == ["p1"])
        #expect(source.fetchIds == ["p1"])
        #expect(resyncs == 0)
        #expect(accessLost == 0)
        #expect(removed == 0)
        #expect(unauthorized == 0)
    }

    @Test("stopping from onResync suppresses the later access-lost callback")
    func stopDuringResyncCallback() async {
        let source = FakePartyEventSource()
        let fresh = fakePartyDetail(id: "p1", seats: [fakePartySeat("u2", name: "Sam")])
        source.streams = [
            { fakePartyStream(events: [], error: MarinerError.transport("dropped")) },
        ]
        source.fetchResults = [.success(fresh)]

        var stream: PartyRoomStream?
        var resyncs: [PartyDetail] = []
        var accessLost = 0
        var sleeps: [Double] = []
        stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            viewerId: "u1",
            onEvent: { _ in },
            onResync: { detail in
                resyncs.append(detail)
                stream?.stop()
            },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream?.run()

        #expect(resyncs == [fresh])
        #expect(accessLost == 0)
        #expect(sleeps == [1])
        #expect(source.streamIds == ["p1"])
        #expect(source.fetchIds == ["p1"])
    }

    @Test("stopping from onEvent suppresses a dropped-seat callback and reconnect")
    func stopDuringUpdatedEvent() async {
        let source = FakePartyEventSource()
        source.streams = [{
            fakePartyStream(events: [
                .updated(
                    state: "live",
                    seats: [fakePartySeat("u2", name: "Sam")],
                    transport: nil
                ),
                .ended(reason: "should-not-arrive"),
            ])
        }]

        var stream: PartyRoomStream?
        var events = 0
        var accessLost = 0
        var sleeps: [Double] = []
        stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            viewerId: "u1",
            onEvent: { _ in
                events += 1
                stream?.stop()
            },
            onResync: { _ in },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream?.run()

        #expect(events == 1)
        #expect(accessLost == 0)
        #expect(sleeps.isEmpty)
        #expect(source.streamIds == ["p1"])
        #expect(source.fetchIds.isEmpty)
    }

    @Test("duplicate start for the active room reuses one stream")
    func duplicateStartReusesStream() async {
        let source = FakePartyEventSource()
        let handle = PartyStreamHandle()
        source.streams = [{
            AsyncThrowingStream { continuation in handle.store(continuation) }
        }]
        let store = PartiesStore()

        let first = store.startStream(id: "p1", source: source)
        for _ in 0..<1_000 where source.streamIds.isEmpty {
            await Task.yield()
        }
        let duplicate = store.startStream(id: "p1", source: source)
        for _ in 0..<100 {
            await Task.yield()
        }

        #expect(source.streamIds == ["p1"])
        #expect(store.isStreaming)
        #expect(duplicate != nil)
        store.stopStream()
        handle.finish()
        await first?.value
        await duplicate?.value
        #expect(!store.isStreaming)
    }

    @Test("streamed transport, live and chat events update the live room detail")
    func storeAppliesStreamEvents() async throws {
        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/poster.jpg","state":"lobby","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":600,"recent_chat":[],"transport":null}"#
        let stub = StubSession { _ in .init(json: lobby) }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797")),
            token: "token",
            session: stub.session
        )
        let store = PartiesStore()
        await store.loadDetail(id: "p1", client: client)
        let source = FakePartyEventSource()
        let handle = PartyStreamHandle()
        source.streams = [{
            AsyncThrowingStream { continuation in handle.store(continuation) }
        }]

        let task = store.startStream(
            id: "p1",
            viewerId: "u1",
            source: source,
            policy: PartyReconnectPolicy(initialDelay: 0)
        )
        for _ in 0..<1_000 where source.streamIds.isEmpty {
            await Task.yield()
        }
        let transport = fakePartyTransport(playing: true, positionSeconds: 120)
        handle.yield(.transport(transport))
        for _ in 0..<1_000 where store.detail?.transport != transport {
            await Task.yield()
        }
        #expect(store.detail?.transport == transport)

        let liveTransport = fakePartyTransport(playing: false, positionSeconds: 240)
        handle.yield(.live(liveTransport))
        for _ in 0..<1_000 where store.detail?.state != "live"
            || store.detail?.transport != liveTransport {
            await Task.yield()
        }
        #expect(store.detail?.state == "live")
        #expect(store.detail?.transport == liveTransport)

        let chat = PartyChatMessage(
            id: 7,
            kind: "text",
            userId: "u1",
            displayName: "Nour",
            body: "Ready",
            avatarKey: nil
        )
        handle.yield(.chat(chat))
        for _ in 0..<1_000 where store.detail?.recentChat != [chat] {
            await Task.yield()
        }
        #expect(store.detail?.recentChat == [chat])
        #expect(store.isStreaming)

        store.stopStream()
        handle.finish()
        await task?.value
        #expect(!store.isStreaming)
    }

    @Test("switching rooms fences a late resync from the previous room")
    func roomSwitchFencesLateResync() async {
        let gate = PlaybackSuspension()
        let oldSource = FakePartyEventSource()
        oldSource.streams = [
            { fakePartyStream(events: [], error: MarinerError.transport("dropped")) },
        ]
        oldSource.fetchSuspension = gate
        oldSource.fetchResults = [
            .success(fakePartyDetail(id: "old", seats: [fakePartySeat("u1")])),
        ]
        let newSource = FakePartyEventSource()
        newSource.streams = [
            { fakePartyStream(events: [.ended(reason: "new-ended")]) },
        ]
        let store = PartiesStore()

        let oldTask = store.startStream(
            id: "old",
            viewerId: "u1",
            source: oldSource,
            policy: PartyReconnectPolicy(initialDelay: 0)
        )
        await gate.waitUntilSuspended()
        let newTask = store.startStream(id: "new", viewerId: "u1", source: newSource)
        await newTask?.value
        #expect(store.endedReason == "new-ended")
        #expect(store.detail == nil)
        #expect(!store.isStreaming)

        gate.resume()
        await oldTask?.value

        #expect(store.endedReason == "new-ended")
        #expect(store.detail == nil)
        #expect(!store.isStreaming)
        #expect(oldSource.streamIds == ["old"])
        #expect(oldSource.fetchIds == ["old"])
        #expect(newSource.streamIds == ["new"])
    }
}
