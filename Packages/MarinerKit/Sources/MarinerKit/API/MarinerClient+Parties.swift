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

    /// `GET /api/v1/parties/{id}/events` -- long-lived room event stream. The
    /// connection doubles as the seat's liveness signal, so the caller must be
    /// a member and should cancel the consuming task when leaving.
    public func partyEventStream(id: String) -> AsyncThrowingStream<PartyRoomEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try partyEventsRequest(id: id)
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw MarinerError.invalidResponse
                    }
                    if http.statusCode == 401 {
                        throw MarinerError.unauthorized
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        throw MarinerError.server(status: http.statusCode, code: nil, message: AppLanguage.strings.requestFailed(status: http.statusCode))
                    }
                    var dataLines: [String] = []

                    func flush() {
                        guard !dataLines.isEmpty else { return }
                        let payload = dataLines.joined(separator: "\n")
                        if let event = PartyRoomEvent.parse(Data(payload.utf8)) {
                            continuation.yield(event)
                            dataLines = []
                        }
                    }

                    for try await line in bytes.lines {
                        if line.isEmpty {
                            flush()
                            dataLines = []
                            continue
                        }
                        if line.hasPrefix("event:") {
                            flush()
                            continue
                        }
                        if line.hasPrefix("data:") {
                            let value = line.dropFirst(5)
                            dataLines.append(value.hasPrefix(" ") ? String(value.dropFirst()) : String(value))
                            // A complete JSON payload can be yielded immediately:
                            // some line decoders skip the blank separator line.
                            flush()
                        }
                    }
                    flush()
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
