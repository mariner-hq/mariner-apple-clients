import Foundation
import Observation

/// Watch-party list and lobby state. Lobby actions update the detail snapshot;
/// members follow the same room stream as the live player.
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
    @ObservationIgnored private var roomStream: PartyRoomStream?

    public init() {}

    public func startStream(id: String, client: MarinerClient) {
        startStream(id: id, source: ClientPartyEventSource(client: client))
    }

    @discardableResult
    func startStream(
        id: String,
        source: any PartyEventSource,
        policy: PartyReconnectPolicy = PartyReconnectPolicy()
    ) -> Task<Void, Never>? {
        guard streamPartyId != id || streamTask == nil else { return streamTask }
        stopStream()
        isStreaming = true
        endedReason = nil
        streamPartyId = id
        let stream = PartyRoomStream(
            partyId: id,
            source: source,
            policy: policy,
            onEvent: { [weak self] in self?.apply($0) },
            onResync: { [weak self] in self?.detail = $0 },
            onUnauthorized: { [weak self] in self?.loadState.authExpired = true }
        )
        roomStream = stream
        streamTask = Task { [weak self] in
            await stream.run()
            guard self?.roomStream === stream else { return }
            self?.stopStream()
        }
        return streamTask
    }

    public func stopStream() {
        roomStream?.stop()
        roomStream = nil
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
        guard !Task.isCancelled else { return }
        if let value = outcome.applyPrimary(to: &loadState) {
            detail = value
        }
    }

    public func refreshDetail(id: String, client: MarinerClient) async {
        guard !isActing, endedReason == nil else { return }
        if isStreaming { return }
        let outcome = await StoreOperation.run { try await client.party(id: id) }
        guard !Task.isCancelled, !isStreaming, endedReason == nil else { return }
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
