import Foundation
import Testing
@testable import MarinerKit

@Suite("Party room stream")
@MainActor
struct PartyRoomStreamTests {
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
}
