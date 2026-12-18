import Foundation

extension MarinerError {
    /// The room detail and SSE OpenAPI contracts document 404 for a missing
    /// room or unavailable item. A 403 does not prove the room ended, so only
    /// 404 is treated as definitive and resolved through a detail resync.
    var isPartyNotFound: Bool {
        guard case let .server(status, _, _) = self else { return false }
        return status == 404
    }
}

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

    private enum ResyncOutcome {
        case fresh(PartyDetail)
        case unauthorized
        case gone
        case transient
    }

    private enum ResyncDecision {
        case stop
        case reconnect
        case retryAfterBackoff
    }

    private let partyId: String
    private let viewerId: String?
    private let source: any PartyEventSource
    private let policy: PartyReconnectPolicy
    private let sleep: Sleeper
    private let onEvent: @MainActor (PartyRoomEvent) -> Void
    private let onResync: @MainActor (PartyDetail) -> Void
    private let onUnauthorized: @MainActor () -> Void
    private let onAccessLost: @MainActor () -> Void
    private let onRoomRemoved: @MainActor () -> Void
    private var stopped = false

    private var isStopped: Bool { stopped || Task.isCancelled }

    public init(
        partyId: String,
        source: any PartyEventSource,
        viewerId: String? = nil,
        policy: PartyReconnectPolicy = PartyReconnectPolicy(),
        onEvent: @escaping @MainActor (PartyRoomEvent) -> Void,
        onResync: @escaping @MainActor (PartyDetail) -> Void,
        onUnauthorized: @escaping @MainActor () -> Void,
        onAccessLost: @escaping @MainActor () -> Void = {},
        onRoomRemoved: @escaping @MainActor () -> Void = {},
        sleep: @escaping Sleeper = { delay in
            try await Task.sleep(for: .seconds(delay))
        }
    ) {
        self.partyId = partyId
        self.viewerId = viewerId
        self.source = source
        self.policy = policy
        self.sleep = sleep
        self.onEvent = onEvent
        self.onResync = onResync
        self.onUnauthorized = onUnauthorized
        self.onAccessLost = onAccessLost
        self.onRoomRemoved = onRoomRemoved
    }

    public func stop() {
        stopped = true
    }

    public func run() async {
        var backoff = policy.initialDelay
        while !isStopped {
            let failure = await receiveEvents(resetting: &backoff)
            guard !isStopped else { return }
            let rejected = failure?.partyNotFound == true
            if !rejected, !(await pause(&backoff)) { return }
            let decision = await resolveResync(rejectedStream: rejected)
            if decision == .stop || isStopped { return }
            if rejected || decision == .retryAfterBackoff,
               !(await pause(&backoff)) { return }
        }
    }

    private func receiveEvents(resetting backoff: inout Double) async -> Error? {
        do {
            for try await event in source.eventStream(id: partyId) {
                guard !isStopped else { return nil }
                backoff = policy.initialDelay
                onEvent(event)
                if case .ended = event {
                    stopped = true
                    return nil
                }
                guard !isStopped else { return nil }
                if case let .updated(_, seats, _) = event,
                   let viewerId,
                   !seats.contains(where: { $0.userId == viewerId }) {
                    stopped = true
                    onAccessLost()
                    return nil
                }
            }
            return nil
        } catch MarinerError.unauthorized {
            guard !isStopped else { return nil }
            stopped = true
            onUnauthorized()
            return nil
        } catch {
            if error is CancellationError { stopped = true }
            guard !isStopped else { return nil }
            if (error as? MarinerError)?.isPartyNotFound == true {
                MarinerLog.party.info("Party room stream rejected; resyncing detail")
            } else {
                MarinerLog.party.info("Party player stream dropped; reconnecting")
            }
            return error
        }
    }

    private func resolveResync(rejectedStream: Bool) async -> ResyncDecision {
        let outcome = await fetchResync()
        guard !isStopped else { return .stop }
        switch outcome {
        case .unauthorized:
            stopped = true
            onUnauthorized()
            return .stop
        case .gone:
            stopped = true
            onRoomRemoved()
            return .stop
        case .transient:
            MarinerLog.party.info("Party snapshot resync failed")
            return rejectedStream ? .retryAfterBackoff : .reconnect
        case let .fresh(detail):
            let seatPresent = viewerId.map { detail.seat(for: $0) != nil } ?? true
            onResync(detail)
            guard !isStopped else { return .stop }
            if !seatPresent || (rejectedStream && viewerId == nil) {
                stopped = true
                onAccessLost()
                return .stop
            }
            return rejectedStream ? .retryAfterBackoff : .reconnect
        }
    }

    private func fetchResync() async -> ResyncOutcome {
        do {
            return .fresh(try await source.fetchParty(id: partyId))
        } catch MarinerError.unauthorized {
            return .unauthorized
        } catch {
            if Task.isCancelled || error is CancellationError {
                stopped = true
                return .transient
            }
            if (error as? MarinerError)?.isPartyNotFound == true {
                return .gone
            }
            return .transient
        }
    }

    private func pause(_ backoff: inout Double) async -> Bool {
        guard !isStopped else { return false }
        do {
            try await sleep(backoff)
        } catch {
            return false
        }
        guard !isStopped else { return false }
        backoff = policy.nextDelay(after: backoff)
        return true
    }
}

private extension Error {
    var partyNotFound: Bool {
        (self as? MarinerError)?.isPartyNotFound == true
    }
}
