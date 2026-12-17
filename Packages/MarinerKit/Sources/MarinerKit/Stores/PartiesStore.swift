import Foundation
import Observation

/// Watch-party list and lobby state. Lobby actions update the detail snapshot;
/// the view polls while in the lobby so seats and ready state stay fresh.
@MainActor
@Observable
public final class PartiesStore {
    public private(set) var summaries: [PartySummary] = []
    public private(set) var detail: PartyDetail?
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var actionError: String?
    public private(set) var authExpired = false
    public private(set) var isActing = false
    public private(set) var isStreaming = false
    public private(set) var endedReason: String?

    @ObservationIgnored private var streamTask: Task<Void, Never>?

    public init() {}

    public func startStream(id: String, client: MarinerClient) {
        guard !isStreaming else { return }
        isStreaming = true
        endedReason = nil
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            do {
                for try await event in client.partyEventStream(id: id) {
                    guard !Task.isCancelled else { return }
                    self?.apply(event)
                }
            } catch MarinerError.unauthorized {
                self?.markStreamError(auth: true)
            } catch {
                self?.markStreamError(auth: false)
            }
            self?.streamDidFinish()
        }
    }

    public func stopStream() {
        streamTask?.cancel()
        streamTask = nil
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
        if auth { authExpired = true }
    }

    private func streamDidFinish() {
        isStreaming = false
        streamTask = nil
    }

    public func load(client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            summaries = try await client.parties()
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func loadDetail(id: String, client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await client.party(id: id)
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func refreshDetail(id: String, client: MarinerClient) async {
        guard !isActing else { return }
        if let fresh = try? await client.party(id: id) {
            detail = fresh
            actionError = nil
        } else {
            // Keep the last snapshot on transient failures; a poll failure
            // must not blank the room.
        }
    }

    @discardableResult
    public func create(itemId: String, client: MarinerClient) async -> PartyDetail? {
        guard !isActing else { return nil }
        isActing = true
        actionError = nil
        defer { isActing = false }
        do {
            let created = try await client.createParty(itemId: itemId)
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
            authExpired = false
            return created
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            actionError = error.localizedDescription
        }
        return nil
    }

    public func join(id: String, client: MarinerClient) async {
        await perform(client: client) { try await client.joinParty(id: id) }
    }

    public func leave(id: String, client: MarinerClient) async {
        guard !isActing else { return }
        isActing = true
        actionError = nil
        defer { isActing = false }
        do {
            try await client.leaveParty(id: id)
            detail = nil
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            actionError = error.localizedDescription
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
        do {
            try await client.sendPartyChat(id: id, kind: kind, body: kind == .text ? trimmed : body)
            actionError = nil
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func control(id: String, action: PartyControlAction, client: MarinerClient) async {
        do {
            try await client.controlParty(id: id, action: action)
            actionError = nil
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func perform(client: MarinerClient, action: () async throws -> PartyDetail) async {
        guard !isActing else { return }
        isActing = true
        actionError = nil
        defer { isActing = false }
        do {
            detail = try await action()
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            actionError = error.localizedDescription
        }
    }
}
