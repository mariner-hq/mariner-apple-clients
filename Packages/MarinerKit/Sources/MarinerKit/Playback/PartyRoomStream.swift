import Foundation

/// Room event and snapshot source used by the party stream loop. Production
/// wraps `MarinerClient`; tests inject a deterministic fake.
@MainActor
public protocol PartyEventSource: AnyObject {
    func fetchParty(id: String) async throws -> PartyDetail
    func eventStream(id: String) -> AsyncThrowingStream<PartyRoomEvent, Error>
}

@MainActor
public final class ClientPartyEventSource: PartyEventSource {
    private let client: MarinerClient

    public init(client: MarinerClient) {
        self.client = client
    }

    public func fetchParty(id: String) async throws -> PartyDetail {
        try await client.party(id: id)
    }

    public func eventStream(id: String) -> AsyncThrowingStream<PartyRoomEvent, Error> {
        client.partyEventStream(id: id)
    }
}

/// Owns the party SSE reconnect loop, backoff, and resync fetch. Tests drive
/// `run()` with a fake source and an injected sleeper so no real timing occurs.
@MainActor
public final class PartyRoomStream {
    public typealias Sleeper = @MainActor (Double) async throws -> Void

    private let partyId: String
    private let source: any PartyEventSource
    private let policy: PartyReconnectPolicy
    private let sleep: Sleeper
    private let onEvent: @MainActor (PartyRoomEvent) -> Void
    private let onResync: @MainActor (PartyDetail) -> Void
    private let onUnauthorized: @MainActor () -> Void
    private var stopped = false

    public init(
        partyId: String,
        source: any PartyEventSource,
        policy: PartyReconnectPolicy = PartyReconnectPolicy(),
        onEvent: @escaping @MainActor (PartyRoomEvent) -> Void,
        onResync: @escaping @MainActor (PartyDetail) -> Void,
        onUnauthorized: @escaping @MainActor () -> Void,
        sleep: @escaping Sleeper = { delay in
            try await Task.sleep(for: .seconds(delay))
        }
    ) {
        self.partyId = partyId
        self.source = source
        self.policy = policy
        self.sleep = sleep
        self.onEvent = onEvent
        self.onResync = onResync
        self.onUnauthorized = onUnauthorized
    }

    public func stop() {
        stopped = true
    }

    public func run() async {
        var backoff = policy.initialDelay
        while !Task.isCancelled && !stopped {
            do {
                for try await event in source.eventStream(id: partyId) {
                    guard !Task.isCancelled, !stopped else { return }
                    backoff = policy.initialDelay
                    onEvent(event)
                    if case .ended = event {
                        stopped = true
                        return
                    }
                    guard !stopped else { return }
                }
            } catch MarinerError.unauthorized {
                guard !Task.isCancelled, !stopped else { return }
                stopped = true
                onUnauthorized()
                return
            } catch {
                if Task.isCancelled || stopped { return }
                MarinerLog.party.info("Party player stream dropped; reconnecting")
            }
            guard !Task.isCancelled, !stopped else { return }
            do {
                try await sleep(backoff)
            } catch {
                return
            }
            backoff = policy.nextDelay(after: backoff)
            guard !Task.isCancelled, !stopped else { return }
            do {
                let fresh = try await source.fetchParty(id: partyId)
                guard !Task.isCancelled, !stopped else { return }
                onResync(fresh)
            } catch MarinerError.unauthorized {
                guard !Task.isCancelled, !stopped else { return }
                stopped = true
                onUnauthorized()
                return
            } catch {
                MarinerLog.party.info("Party snapshot resync failed")
            }
        }
    }
}
