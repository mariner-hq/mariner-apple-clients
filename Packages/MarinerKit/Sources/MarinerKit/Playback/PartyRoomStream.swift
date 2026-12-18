import Foundation

extension MarinerError {
    /// A 404 or 403 on a party route is a definitive room/membership verdict,
    /// not a transient transport failure. The server returns 404 for both a
    /// missing room and a missing seat on the room SSE endpoint, so callers
    /// resolve it through a detail resync.
    var isPartyUnavailable: Bool {
        guard case let .server(status, _, _) = self else { return false }
        return status == 404 || status == 403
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
        case cancelled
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
        while !Task.isCancelled && !stopped {
            var streamFailure: Error?
            do {
                for try await event in source.eventStream(id: partyId) {
                    guard !Task.isCancelled, !stopped else { return }
                    backoff = policy.initialDelay
                    onEvent(event)
                    if case .ended = event {
                        stopped = true
                        return
                    }
                    guard !Task.isCancelled, !stopped else { return }
                    if case let .updated(_, seats, _) = event,
                       let viewerId,
                       !seats.contains(where: { $0.userId == viewerId }) {
                        stopped = true
                        onAccessLost()
                        return
                    }
                }
            } catch MarinerError.unauthorized {
                guard !Task.isCancelled, !stopped else { return }
                stopped = true
                onUnauthorized()
                return
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled || stopped || error is CancellationError { return }
                streamFailure = error
                if (error as? MarinerError)?.isPartyUnavailable == true {
                    MarinerLog.party.info("Party room stream rejected; resyncing detail")
                } else {
                    MarinerLog.party.info("Party player stream dropped; reconnecting")
                }
            }
            guard !Task.isCancelled, !stopped else { return }

            if let streamFailure,
               (streamFailure as? MarinerError)?.isPartyUnavailable == true {
                switch await resolveResync(rejectedStream: true) {
                case .stop:
                    return
                case .reconnect:
                    continue
                case .retryAfterBackoff:
                    guard await wait(backoff) else { return }
                    backoff = policy.nextDelay(after: backoff)
                    continue
                }
            }

            guard await wait(backoff) else { return }
            backoff = policy.nextDelay(after: backoff)
            guard !Task.isCancelled, !stopped else { return }
            switch await resolveResync(rejectedStream: false) {
            case .stop:
                return
            case .reconnect, .retryAfterBackoff:
                continue
            }
        }
    }

    private func resolveResync(rejectedStream: Bool) async -> ResyncDecision {
        switch await fetchResync() {
        case .cancelled:
            return .stop
        case .unauthorized:
            guard !Task.isCancelled, !stopped else { return .stop }
            stopped = true
            onUnauthorized()
            return .stop
        case .gone:
            guard !Task.isCancelled, !stopped else { return .stop }
            stopped = true
            onRoomRemoved()
            return .stop
        case .transient:
            MarinerLog.party.info("Party snapshot resync failed")
            return rejectedStream ? .retryAfterBackoff : .reconnect
        case let .fresh(detail):
            guard !Task.isCancelled, !stopped else { return .stop }
            let seatPresent = viewerId.map { detail.seat(for: $0) != nil } ?? true
            onResync(detail)
            guard !Task.isCancelled, !stopped else { return .stop }
            if rejectedStream {
                // The room answers detail, so a rejected room SSE is a lost
                // seat or a rejected connection, not a removed room. When the
                // viewer identity is unknown, stop rather than reconnect
                // forever against the same 404.
                if viewerId == nil || !seatPresent {
                    stopped = true
                    onAccessLost()
                    return .stop
                }
                return .retryAfterBackoff
            }
            if viewerId != nil && !seatPresent {
                stopped = true
                onAccessLost()
                return .stop
            }
            return .reconnect
        }
    }

    private func fetchResync() async -> ResyncOutcome {
        do {
            let fresh = try await source.fetchParty(id: partyId)
            guard !Task.isCancelled, !stopped else { return .cancelled }
            return .fresh(fresh)
        } catch MarinerError.unauthorized {
            guard !Task.isCancelled, !stopped else { return .cancelled }
            return .unauthorized
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Task.isCancelled || stopped || error is CancellationError {
                return .cancelled
            }
            if (error as? MarinerError)?.isPartyUnavailable == true {
                return .gone
            }
            return .transient
        }
    }

    private func wait(_ delay: Double) async -> Bool {
        guard !Task.isCancelled, !stopped else { return false }
        do {
            try await sleep(delay)
        } catch {
            return false
        }
        return !Task.isCancelled && !stopped
    }
}
