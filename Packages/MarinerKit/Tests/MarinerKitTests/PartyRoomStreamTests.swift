import Foundation
import Testing
@testable import MarinerKit

@Suite("Party room stream")
@MainActor
struct PartyRoomStreamTests {
    @Test("lobby handles a 401 during reconnect resync and stops")
    func unauthorizedResync() async {
        let source = FakePartyEventSource()
        source.streams = [
            { fakePartyStream(events: []) },
            { fakePartyStream(events: [.ended(reason: "unexpected reconnect")]) },
        ]
        source.fetchResults = [.failure(MarinerError.unauthorized)]
        let store = PartiesStore()
        await store.startStream(
            id: "p1", source: source, policy: PartyReconnectPolicy(initialDelay: 0)
        )?.value
        #expect(store.authExpired)
        #expect(!store.isStreaming)
        #expect(source.streamIds == ["p1"])
        #expect(source.fetchIds == ["p1"])
    }

    @Test("a stopped resync cannot expire a new lobby stream even with the same room id")
    func staleResync() async {
        let gate = PlaybackSuspension()
        let source = FakePartyEventSource()
        source.fetchSuspension = gate
        source.fetchResults = [.failure(MarinerError.unauthorized)]
        let store = PartiesStore()
        let old = store.startStream(
            id: "p1", source: source, policy: PartyReconnectPolicy(initialDelay: 0)
        )
        await gate.waitUntilSuspended()
        store.stopStream()
        let next = FakePartyEventSource()
        next.streams = [{ fakePartyStream(events: [.ended(reason: "done")]) }]
        let current = store.startStream(id: "p1", source: next)
        gate.resume()
        await old?.value
        await current?.value
        #expect(!store.authExpired)
        #expect(store.endedReason == "done")
        #expect(!store.isStreaming)
    }

    @Test("reconnects with exponential backoff and resyncs the room")
    func reconnectsAndResyncs() async {
        let source = FakePartyEventSource()
        let drop = MarinerError.transport("dropped")
        source.streams = [
            { fakePartyStream(events: [], error: drop) },
            { fakePartyStream(events: [], error: drop) },
            { fakePartyStream(events: [], error: drop) },
            { fakePartyStream(events: [.ended(reason: "complete")]) },
        ]
        let fresh = fakePartyDetail(id: "p1")
        source.fetchResults = [
            .success(fresh),
            .success(fresh),
            .success(fresh),
        ]

        var sleeps: [Double] = []
        var events: [PartyRoomEvent] = []
        var resyncs: [PartyDetail] = []
        var unauthorizedCalls = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { events.append($0) },
            onResync: { resyncs.append($0) },
            onUnauthorized: { unauthorizedCalls += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(sleeps == [1, 2, 4])
        #expect(source.streamIds == ["p1", "p1", "p1", "p1"])
        #expect(source.fetchIds == ["p1", "p1", "p1"])
        #expect(resyncs.count == 3)
        #expect(events == [.ended(reason: "complete")])
        #expect(unauthorizedCalls == 0)
    }

    @Test("events reset the reconnect backoff")
    func eventsResetBackoff() async {
        let source = FakePartyEventSource()
        let drop = MarinerError.transport("dropped")
        let transport = fakePartyTransport()
        source.streams = [
            { fakePartyStream(events: [.transport(transport)], error: drop) },
            { fakePartyStream(events: [.transport(transport)], error: drop) },
            { fakePartyStream(events: [.ended(reason: "done")]) },
        ]
        source.fetchResults = [
            .success(fakePartyDetail()),
            .success(fakePartyDetail()),
        ]

        var sleeps: [Double] = []
        var events: [PartyRoomEvent] = []
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { events.append($0) },
            onResync: { _ in },
            onUnauthorized: {},
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(sleeps == [1, 1])
        #expect(events.count == 3)
        #expect(source.fetchIds.count == 2)
    }

    @Test("unauthorized streams stop without reconnect")
    func unauthorizedStops() async {
        let source = FakePartyEventSource()
        source.streams = [
            { fakePartyStream(events: [], error: MarinerError.unauthorized) },
        ]

        var sleeps: [Double] = []
        var events: [PartyRoomEvent] = []
        var unauthorizedCalls = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { events.append($0) },
            onResync: { _ in },
            onUnauthorized: { unauthorizedCalls += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(unauthorizedCalls == 1)
        #expect(sleeps.isEmpty)
        #expect(source.fetchIds.isEmpty)
        #expect(events.isEmpty)
    }

    @Test("ended event stops the stream and skips reconnect")
    func endedEventStops() async {
        let source = FakePartyEventSource()
        let chat = PartyChatMessage(
            id: 1,
            kind: "text",
            userId: "u1",
            displayName: "Nour",
            body: "Hi",
            avatarKey: nil
        )
        source.streams = [
            { fakePartyStream(events: [.chat(chat), .ended(reason: "party_ended")]) },
        ]

        var sleeps: [Double] = []
        var events: [PartyRoomEvent] = []
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { events.append($0) },
            onResync: { _ in },
            onUnauthorized: {},
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(events == [.chat(chat), .ended(reason: "party_ended")])
        #expect(sleeps.isEmpty)
        #expect(source.fetchIds.isEmpty)
        #expect(source.streamIds.count == 1)
    }

    @Test("stopping during an event prevents reconnection")
    func stopDuringEvent() async {
        let source = FakePartyEventSource()
        let transport = fakePartyTransport()
        source.streams = [
            { fakePartyStream(events: [.transport(transport), .transport(transport)]) },
        ]

        var events: [PartyRoomEvent] = []
        var sleeps: [Double] = []
        var stream: PartyRoomStream?
        stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { event in
                events.append(event)
                stream?.stop()
            },
            onResync: { _ in },
            onUnauthorized: {},
            sleep: { sleeps.append($0) }
        )

        await stream?.run()

        #expect(events == [.transport(transport)])
        #expect(sleeps.isEmpty)
        #expect(source.fetchIds.isEmpty)
    }

    @Test("failed resync fetch keeps the stream loop alive")
    func failedResyncContinues() async {
        let source = FakePartyEventSource()
        let drop = MarinerError.transport("dropped")
        source.streams = [
            { fakePartyStream(events: [], error: drop) },
            { fakePartyStream(events: [.ended(reason: "done")]) },
        ]
        source.fetchResults = [
            .failure(MarinerError.transport("still offline")),
        ]

        var sleeps: [Double] = []
        var events: [PartyRoomEvent] = []
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { events.append($0) },
            onResync: { _ in },
            onUnauthorized: {},
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(sleeps == [1])
        #expect(events == [.ended(reason: "done")])
        #expect(source.fetchIds.count == 1)
        #expect(source.streamIds.count == 2)
    }


    @Test("a 404 stream for a removed room resyncs, stops and reports removal")
    func removedRoomStops() async {
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        source.streams = [{ fakePartyStream(events: [], error: notFound) }]
        source.fetchResults = [.failure(notFound)]

        var sleeps: [Double] = []
        var events: [PartyRoomEvent] = []
        var resyncs: [PartyDetail] = []
        var accessLost = 0
        var removed = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { events.append($0) },
            onResync: { resyncs.append($0) },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(removed == 1)
        #expect(accessLost == 0)
        #expect(events.isEmpty)
        #expect(resyncs.isEmpty)
        #expect(source.streamIds == ["p1"])
        #expect(source.fetchIds == ["p1"])
        #expect(sleeps.isEmpty)
    }

    @Test("a 404 stream for an existing room with a missing seat stops as access lost")
    func missingSeatStops() async {
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        let fresh = fakePartyDetail(id: "p1", seats: [fakePartySeat("u2", name: "Sam")])
        source.streams = [{ fakePartyStream(events: [], error: notFound) }]
        source.fetchResults = [.success(fresh)]

        var sleeps: [Double] = []
        var resyncs: [PartyDetail] = []
        var accessLost = 0
        var removed = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            viewerId: "u1",
            onEvent: { _ in },
            onResync: { resyncs.append($0) },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(accessLost == 1)
        #expect(removed == 0)
        #expect(resyncs == [fresh])
        #expect(source.streamIds == ["p1"])
        #expect(source.fetchIds == ["p1"])
        #expect(sleeps.isEmpty)
    }

    @Test("a rejected stream with an unknown viewer stops when detail still answers")
    func rejectedStreamWithoutViewerStops() async {
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        let fresh = fakePartyDetail(id: "p1", seats: [fakePartySeat("u2", name: "Sam")])
        source.streams = [{ fakePartyStream(events: [], error: notFound) }]
        source.fetchResults = [.success(fresh)]

        var accessLost = 0
        var removed = 0
        var resyncs: [PartyDetail] = []
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { _ in },
            onResync: { resyncs.append($0) },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { _ in }
        )

        await stream.run()

        #expect(accessLost == 1)
        #expect(removed == 0)
        #expect(resyncs == [fresh])
        #expect(source.streamIds.count == 1)
        #expect(source.fetchIds.count == 1)
    }

    @Test("a rejected stream retries with backoff while the viewer seat remains")
    func rejectedStreamWithSeatRetries() async {
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        let fresh = fakePartyDetail(id: "p1", seats: [fakePartySeat("u1")])
        source.streams = [
            { fakePartyStream(events: [], error: notFound) },
            { fakePartyStream(events: [.ended(reason: "done")]) },
        ]
        source.fetchResults = [.success(fresh)]

        var sleeps: [Double] = []
        var events: [PartyRoomEvent] = []
        var resyncs: [PartyDetail] = []
        var accessLost = 0
        var removed = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            viewerId: "u1",
            onEvent: { events.append($0) },
            onResync: { resyncs.append($0) },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(sleeps == [1])
        #expect(accessLost == 0)
        #expect(removed == 0)
        #expect(resyncs == [fresh])
        #expect(source.streamIds.count == 2)
        #expect(source.fetchIds.count == 1)
        #expect(events == [.ended(reason: "done")])
    }

    @Test("a transient resync failure after a rejected stream retries with backoff")
    func rejectedStreamTransientResyncRetries() async {
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        source.streams = [
            { fakePartyStream(events: [], error: notFound) },
            { fakePartyStream(events: [.ended(reason: "done")]) },
        ]
        source.fetchResults = [.failure(MarinerError.transport("offline"))]

        var sleeps: [Double] = []
        var removed = 0
        var accessLost = 0
        var events: [PartyRoomEvent] = []
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { events.append($0) },
            onResync: { _ in },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(sleeps == [1])
        #expect(source.streamIds.count == 2)
        #expect(source.fetchIds.count == 1)
        #expect(removed == 0)
        #expect(accessLost == 0)
        #expect(events == [.ended(reason: "done")])
    }

    @Test("a 401 during resync after a rejected stream expires the session")
    func rejectedStreamUnauthorizedResync() async {
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        source.streams = [{ fakePartyStream(events: [], error: notFound) }]
        source.fetchResults = [.failure(MarinerError.unauthorized)]

        var unauthorized = 0
        var removed = 0
        var accessLost = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { _ in },
            onResync: { _ in },
            onUnauthorized: { unauthorized += 1 },
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { _ in }
        )

        await stream.run()

        #expect(unauthorized == 1)
        #expect(removed == 0)
        #expect(accessLost == 0)
        #expect(source.streamIds.count == 1)
        #expect(source.fetchIds == ["p1"])
    }

    @Test("a clean stream close whose resync returns 404 reports the removed room")
    func cleanCloseRemovedRoom() async {
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        source.streams = [{ fakePartyStream(events: []) }]
        source.fetchResults = [.failure(notFound)]

        var sleeps: [Double] = []
        var removed = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { _ in },
            onResync: { _ in },
            onUnauthorized: {},
            onRoomRemoved: { removed += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(sleeps == [1])
        #expect(removed == 1)
        #expect(source.streamIds.count == 1)
        #expect(source.fetchIds.count == 1)
    }

    @Test("an updated event that drops the viewer seat stops immediately")
    func updatedDropsSeat() async {
        let source = FakePartyEventSource()
        source.streams = [{
            fakePartyStream(events: [
                .updated(state: "live", seats: [fakePartySeat("u2", name: "Sam")], transport: nil),
            ])
        }]

        var events: [PartyRoomEvent] = []
        var resyncs: [PartyDetail] = []
        var accessLost = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            viewerId: "u1",
            onEvent: { events.append($0) },
            onResync: { resyncs.append($0) },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            sleep: { _ in }
        )

        await stream.run()

        #expect(events.count == 1)
        #expect(accessLost == 1)
        #expect(resyncs.isEmpty)
        #expect(source.fetchIds.isEmpty)
        #expect(source.streamIds.count == 1)
    }

    @Test("stopping during backoff prevents resync and reconnection")
    func stoppingDuringBackoff() async {
        let gate = PlaybackSuspension()
        let source = FakePartyEventSource()
        source.streams = [{ fakePartyStream(events: [], error: MarinerError.transport("dropped")) }]
        source.fetchResults = [.success(fakePartyDetail())]

        var resyncs = 0
        var accessLost = 0
        var removed = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { _ in },
            onResync: { _ in resyncs += 1 },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { _ in await gate.suspend() }
        )

        let task = Task { await stream.run() }
        await gate.waitUntilSuspended()
        stream.stop()
        gate.resume()
        await task.value

        #expect(source.streamIds.count == 1)
        #expect(source.fetchIds.isEmpty)
        #expect(resyncs == 0)
        #expect(accessLost == 0)
        #expect(removed == 0)
    }

    @Test("cancelling during backoff prevents resync and reconnection")
    func cancellingDuringBackoff() async {
        let gate = PlaybackSuspension()
        let source = FakePartyEventSource()
        source.streams = [{ fakePartyStream(events: [], error: MarinerError.transport("dropped")) }]
        source.fetchResults = [.success(fakePartyDetail())]

        var resyncs = 0
        var accessLost = 0
        var removed = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { _ in },
            onResync: { _ in resyncs += 1 },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { _ in await gate.suspend() }
        )

        let task = Task { await stream.run() }
        await gate.waitUntilSuspended()
        task.cancel()
        gate.resume()
        await task.value

        #expect(source.streamIds.count == 1)
        #expect(source.fetchIds.isEmpty)
        #expect(resyncs == 0)
        #expect(accessLost == 0)
        #expect(removed == 0)
    }

    @Test("cancelling during resync discards the late snapshot and callbacks")
    func cancellingDuringResync() async {
        let gate = PlaybackSuspension()
        let source = FakePartyEventSource()
        source.streams = [{ fakePartyStream(events: [], error: MarinerError.transport("dropped")) }]
        source.fetchSuspension = gate
        source.fetchResults = [.success(fakePartyDetail(id: "p1"))]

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
            sleep: { _ in }
        )

        let task = Task { await stream.run() }
        await gate.waitUntilSuspended()
        task.cancel()
        gate.resume()
        await task.value

        #expect(source.streamIds.count == 1)
        #expect(source.fetchIds == ["p1"])
        #expect(resyncs == 0)
        #expect(events == 0)
        #expect(accessLost == 0)
        #expect(removed == 0)
    }

    @Test("stopping during resync ignores a late removed-room answer")
    func stoppingDuringResyncIgnoresRemoval() async {
        let gate = PlaybackSuspension()
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        source.streams = [{ fakePartyStream(events: [], error: MarinerError.transport("dropped")) }]
        source.fetchSuspension = gate
        source.fetchResults = [.failure(notFound)]

        var removed = 0
        var accessLost = 0
        var unauthorized = 0
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { _ in },
            onResync: { _ in },
            onUnauthorized: { unauthorized += 1 },
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { _ in }
        )

        let task = Task { await stream.run() }
        await gate.waitUntilSuspended()
        stream.stop()
        gate.resume()
        await task.value

        #expect(source.streamIds.count == 1)
        #expect(source.fetchIds == ["p1"])
        #expect(removed == 0)
        #expect(accessLost == 0)
        #expect(unauthorized == 0)
    }

    @Test("store access loss stops streaming while keeping fresh detail and polling room")
    func storeAccessLost() async {
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        let fresh = fakePartyDetail(id: "p1", seats: [fakePartySeat("u2", name: "Sam")])
        source.streams = [{ fakePartyStream(events: [], error: notFound) }]
        source.fetchResults = [.success(fresh)]

        let store = PartiesStore()
        await store.startStream(id: "p1", viewerId: "u1", source: source)?.value

        #expect(store.detail == fresh)
        #expect(store.detail?.seat(for: "u1") == nil)
        #expect(store.endedReason == nil)
        #expect(!store.isStreaming)
        #expect(!store.authExpired)
        #expect(source.streamIds.count == 1)
        #expect(source.fetchIds.count == 1)

        let next = FakePartyEventSource()
        next.streams = [{ fakePartyStream(events: [.ended(reason: "done")]) }]
        await store.startStream(id: "p1", viewerId: "u1", source: next)?.value
        #expect(store.endedReason == "done")
        #expect(!store.isStreaming)
    }

    @Test("store clears stale membership when a live update drops the viewer seat")
    func storeUpdatedDropsSeat() async {
        let source = FakePartyEventSource()
        source.streams = [{
            fakePartyStream(events: [
                .updated(state: "live", seats: [fakePartySeat("u2", name: "Sam")], transport: nil),
            ])
        }]

        let lobby = #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/poster.jpg","state":"live","created_by":{"user_id":"u1","display_name":"Nour","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Nour","ready":true,"connected":true,"avatar_key":null},{"user_id":"u2","display_name":"Sam","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":600,"recent_chat":[],"transport":null}"#
        let stub = StubSession { _ in .init(json: lobby) }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: URL(string: "http://mariner.test:7797")!,
            token: "token",
            session: stub.session
        )
        let store = PartiesStore()
        await store.loadDetail(id: "p1", client: client)
        await store.startStream(id: "p1", viewerId: "u1", source: source)?.value

        #expect(store.detail?.seat(for: "u1") == nil)
        #expect(store.detail?.seat(for: "u2") != nil)
        #expect(store.endedReason == nil)
        #expect(!store.isStreaming)
        #expect(source.fetchIds.isEmpty)
        #expect(source.streamIds.count == 1)
    }

    @Test("a forbidden stream is retried as transient, not treated as a removed room")
    func forbiddenStreamRetries() async {
        let source = FakePartyEventSource()
        let forbidden = MarinerError.server(status: 403, code: "forbidden", message: "Access denied")
        source.streams = [
            { fakePartyStream(events: [], error: forbidden) },
            { fakePartyStream(events: [.ended(reason: "done")]) },
        ]
        source.fetchResults = [.failure(forbidden)]

        var sleeps: [Double] = []
        var removed = 0
        var accessLost = 0
        var events: [PartyRoomEvent] = []
        let stream = PartyRoomStream(
            partyId: "p1",
            source: source,
            onEvent: { events.append($0) },
            onResync: { _ in },
            onUnauthorized: {},
            onAccessLost: { accessLost += 1 },
            onRoomRemoved: { removed += 1 },
            sleep: { sleeps.append($0) }
        )

        await stream.run()

        #expect(sleeps == [1])
        #expect(removed == 0)
        #expect(accessLost == 0)
        #expect(source.streamIds.count == 2)
        #expect(source.fetchIds.count == 1)
        #expect(events == [.ended(reason: "done")])
    }

    @Test("store marks a removed room ended and stops its stream")
    func storeRemovedRoom() async {
        let source = FakePartyEventSource()
        let notFound = MarinerError.server(status: 404, code: "not_found", message: "party not found")
        source.streams = [{ fakePartyStream(events: [], error: notFound) }]
        source.fetchResults = [.failure(notFound)]

        let store = PartiesStore()
        let task = store.startStream(id: "p1", source: source)
        await task?.value

        #expect(store.endedReason == "room_removed")
        #expect(store.detail == nil)
        #expect(!store.isStreaming)
        #expect(source.streamIds.count == 1)
        #expect(source.fetchIds.count == 1)
    }
}
