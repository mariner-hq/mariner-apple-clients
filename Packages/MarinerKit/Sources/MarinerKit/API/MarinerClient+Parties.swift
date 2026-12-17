import Foundation

extension MarinerClient {
    private struct CreatePartyBody: Encodable {
        let itemId: String
    }

    private struct PartyReadyBody: Encodable {
        let ready: Bool
    }

    private struct PartyChatBody: Encodable {
        let kind: String
        let body: String
    }

    /// `GET /api/v1/parties` -- watch parties the caller can join.
    public func parties() async throws -> [PartySummary] {
        let request = try makeRequest(path: "api/v1/parties")
        return try await send(request, as: [PartySummary].self).value
    }

    /// `GET /api/v1/parties/{id}` -- lobby state, seats and live transport.
    public func party(id: String) async throws -> PartyDetail {
        let request = try makeRequest(path: "api/v1/parties/\(pathComponent(id))")
        return try await send(request, as: PartyDetail.self).value
    }

    /// `POST /api/v1/parties` -- starts a lobby for an item.
    public func createParty(itemId: String) async throws -> PartyDetail {
        let body = try encodeBody(CreatePartyBody(itemId: itemId))
        let request = try makeRequest(path: "api/v1/parties", method: "POST", body: body)
        return try await send(request, as: PartyDetail.self).value
    }

    /// `POST /api/v1/parties/{id}/join`
    public func joinParty(id: String) async throws -> PartyDetail {
        let request = try makeRequest(path: "api/v1/parties/\(pathComponent(id))/join", method: "POST")
        return try await send(request, as: PartyDetail.self).value
    }

    /// `POST /api/v1/parties/{id}/leave`
    public func leaveParty(id: String) async throws {
        let request = try makeRequest(path: "api/v1/parties/\(pathComponent(id))/leave", method: "POST")
        _ = try await perform(request)
    }

    /// `POST /api/v1/parties/{id}/ready`
    public func setPartyReady(id: String, ready: Bool) async throws -> PartyDetail {
        let body = try encodeBody(PartyReadyBody(ready: ready))
        let request = try makeRequest(
            path: "api/v1/parties/\(pathComponent(id))/ready",
            method: "POST",
            body: body
        )
        return try await send(request, as: PartyDetail.self).value
    }

    /// `POST /api/v1/parties/{id}/start`
    public func startParty(id: String) async throws -> PartyDetail {
        let request = try makeRequest(path: "api/v1/parties/\(pathComponent(id))/start", method: "POST")
        return try await send(request, as: PartyDetail.self).value
    }

    /// `POST /api/v1/parties/{id}/chat` -- text message or reaction.
    public func sendPartyChat(id: String, kind: PartyChatKind, body: String) async throws {
        let payload = try encodeBody(PartyChatBody(kind: kind.rawValue, body: body))
        let request = try makeRequest(
            path: "api/v1/parties/\(pathComponent(id))/chat",
            method: "POST",
            body: payload
        )
        _ = try await perform(request)
    }

    /// `POST /api/v1/parties/{id}/control` -- transport control (last writer wins).
    public func controlParty(id: String, action: PartyControlAction) async throws {
        let payload = try encodeBody(action)
        let request = try makeRequest(
            path: "api/v1/parties/\(pathComponent(id))/control",
            method: "POST",
            body: payload
        )
        _ = try await perform(request)
    }

    /// `GET /api/v1/parties/{id}/events` -- request for the room SSE stream.
    public func partyEventsRequest(id: String) throws -> URLRequest {
        var request = try makeRequest(path: "api/v1/parties/\(pathComponent(id))/events")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }
}
