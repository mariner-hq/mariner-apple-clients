import Foundation
import Observation

/// Watch-party list and lobby state. Lobby actions update the detail snapshot;
/// the view polls while in the lobby so seats and ready state stay fresh.
@MainActor
@Observable
public final class PartiesStore {
    public private(set) var summaries: [PartySummary] = []
    public private(set) var detail: PartyDetail?
    public private(set) var actionError: String?
    public private(set) var isActing = false
    public private(set) var isStreaming = false
    public private(set) var endedReason: String?

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamPartyId: String?

    public init() {}

    /// Opens the room SSE for `id`, reconnecting with jittered backoff and
    /// resyncing the detail snapshot after a dropped connection.
    public func startStream(id: String, client: MarinerClient) {
        guard streamPartyId != id || streamTask == nil else { return }
        stopStream()
        isStreaming = true
        endedReason = nil
        streamPartyId = id
        streamTask = Task { [weak self] in
            var backoff: UInt64 = 1
            while !Task.isCancelled {
                do {
                    for try await event in client.partyEventStream(id: id) {
                        guard !Task.isCancelled else { return }
                        backoff = 1
                        self?.apply(event)
                        if self?.endedReason != nil { return }
                    }
                } catch MarinerError.unauthorized {
                    self?.markStreamError(auth: true)
                    break
                } catch {
                    if Task.isCancelled { return }
                    MarinerLog.party.info("Party event stream dropped; reconnecting")
                }
                guard !Task.isCancelled, self?.streamPartyId == id, self?.endedReason == nil else {
                    return
                }
                do {
                    try await Task.sleep(for: .seconds(backoff))
                } catch {
                    return
                }
                backoff = min(backoff * 2, 10)
                let resync = await StoreOperation.run { try await client.party(id: id) }
                if let fresh = resync.value,
                   !Task.isCancelled,
                   self?.streamPartyId == id {
                    self?.detail = fresh
                } else if case .failure = resync {
                    MarinerLog.party.info("Party snapshot resync failed")
                } else if resync.isUnauthorized {
                    MarinerLog.party.info("Party snapshot resync saw an expired session")
                }
            }
            self?.streamDidFinish(id: id)
        }
    }

    public func stopStream() {
        streamTask?.cancel()
        streamTask = nil
        streamPartyId = nil
        isStreaming = false
    }

    private func apply(_ event: PartyRoomEvent) {
        switch event {
        case let .updated(state, seats, transport):
            if let detail {
                self.detail = detail.merging(state: state, seats: seats, transport: transport, keepTransport: transport != nil)
            }
        case let .transport(transport):
            if let detail {
                self.detail = detail.merging(transport: transport)
            }
        case let .live(transport):
            if let detail {
                self.detail = detail.merging(state: "live", transport: transport)
            }
        case let .chat(message):
            if let detail {
                self.detail = detail.appendingChat(message)
            }
        case let .ended(reason):
            endedReason = reason
            stopStream()
        }
    }

    private func markStreamError(auth: Bool) {
        if auth { loadState.authExpired = true }
    }

    private func streamDidFinish(id: String) {
        guard streamPartyId == id else { return }
        isStreaming = false
        streamTask = nil
        streamPartyId = nil
    }

    public func load(client: MarinerClient) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        let outcome = await StoreOperation.run { try await client.parties() }
        if let value = outcome.applyPrimary(to: &loadState) {
            summaries = value
        }
    }

    public func loadDetail(id: String, client: MarinerClient) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        let outcome = await StoreOperation.run { try await client.party(id: id) }
        if let value = outcome.applyPrimary(to: &loadState) {
            detail = value
        }
    }

    public func refreshDetail(id: String, client: MarinerClient) async {
        guard !isActing, endedReason == nil else { return }
        if isStreaming { return }
        let outcome = await StoreOperation.run { try await client.party(id: id) }
        switch outcome {
        case let .success(fresh):
            detail = fresh
            actionError = nil
        case .unauthorized:
            loadState.authExpired = true
        case .failure:
            // Keep the last snapshot on transient failures.
            MarinerLog.party.info("Party detail refresh failed transiently")
        }
    }

    @discardableResult
    public func create(itemId: String, client: MarinerClient) async -> PartyDetail? {
        guard !isActing else { return nil }
        isActing = true
        actionError = nil
        defer { isActing = false }
        let outcome = await StoreOperation.run {
            try await client.createParty(itemId: itemId)
        }
        guard let created = outcome.applyMutation(to: &loadState) else { return nil }
        detail = created
        summaries.removeAll { $0.id == created.id }
        summaries.insert(
            PartySummary(
                id: created.id,
                itemId: created.itemId,
                itemTitle: created.itemTitle,
                posterUrl: created.posterUrl,
                state: created.state,
                seatCount: created.seats.count,
                createdByName: created.createdBy.displayName,
                createdByAvatarKey: created.createdBy.avatarKey
            ),
            at: 0
        )
        return created
    }

    public func join(id: String, client: MarinerClient) async {
        await perform(client: client) { try await client.joinParty(id: id) }
    }

    public func leave(id: String, client: MarinerClient) async {
        guard !isActing else { return }
        isActing = true
        actionError = nil
        defer { isActing = false }
        let outcome = await StoreOperation.run { try await client.leaveParty(id: id) }
        switch outcome {
        case .success:
            detail = nil
            loadState.authExpired = false
        case .unauthorized:
            loadState.authExpired = true
        case let .failure(message):
            actionError = message
        }
    }

    public func setReady(id: String, ready: Bool, client: MarinerClient) async {
        await perform(client: client) { try await client.setPartyReady(id: id, ready: ready) }
    }

    public func start(id: String, client: MarinerClient) async {
        await perform(client: client) { try await client.startParty(id: id) }
    }

    public func sendChat(id: String, kind: PartyChatKind, body: String, client: MarinerClient) async {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind == .reaction || !trimmed.isEmpty else { return }
        let outcome = await StoreOperation.run {
            try await client.sendPartyChat(id: id, kind: kind, body: kind == .text ? trimmed : body)
        }
        switch outcome {
        case .success:
            actionError = nil
            loadState.authExpired = false
        case .unauthorized:
            loadState.authExpired = true
        case let .failure(message):
            actionError = message
        }
    }

    public func control(id: String, action: PartyControlAction, client: MarinerClient) async {
        let outcome = await StoreOperation.run {
            try await client.controlParty(id: id, action: action)
        }
        switch outcome {
        case .success:
            actionError = nil
            loadState.authExpired = false
        case .unauthorized:
            loadState.authExpired = true
        case let .failure(message):
            actionError = message
        }
    }

    private func perform(client: MarinerClient, action: () async throws -> PartyDetail) async {
        guard !isActing else { return }
        isActing = true
        actionError = nil
        defer { isActing = false }
        let outcome = await StoreOperation.run { try await action() }
        switch outcome {
        case let .success(detail):
            self.detail = detail
            loadState.authExpired = false
        case .unauthorized:
            loadState.authExpired = true
        case let .failure(message):
            actionError = message
        }
    }
}
