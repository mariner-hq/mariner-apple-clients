import Foundation

extension MarinerClient {
    /// `GET /api/v1/events` -- bearer-authenticated, viewer-scoped SSE stream.
    /// The request asks for `text/event-stream` and disables caching like the
    /// party room stream.
    public func viewerEventsRequest() throws -> URLRequest {
        var request = try makeRequest(endpoint: .viewerEvents)
        request.timeoutInterval = 5 * 60
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    /// `GET /api/v1/events` -- long-lived viewer event stream. Each SSE frame
    /// is parsed on the shared bounded framing engine; malformed payloads are
    /// dropped without closing the connection. A successful response starts
    /// with `.opened` so the reconnect loop can distinguish the initial open
    /// from a reconnect that must refetch authoritative snapshots.
    public func viewerEventStream() -> AsyncThrowingStream<ViewerStreamMessage, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(64)) { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    let request = try viewerEventsRequest()
                    let stream = longLivedSession()
                    defer { stream.invalidateAndCancel() }
                    let (bytes, response) = try await stream.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw MarinerError.invalidResponse
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        throw Self.streamFailure(response: http)
                    }
                    if case .terminated = continuation.yield(.opened) { return }
                    var parser = SSEFrameParser()
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        guard let frame = parser.consume(byte) else { continue }
                        guard let event = ViewerEvent.parseFrame(frame) else {
                            MarinerLog.network.debug("Dropping malformed viewer event frame")
                            continue
                        }
                        switch continuation.yield(.event(event)) {
                        case .enqueued:
                            break
                        case .terminated:
                            return
                        case .dropped:
                            throw MarinerError.invalidResponse
                        @unknown default:
                            throw MarinerError.invalidResponse
                        }
                    }
                    parser.finish()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.transportError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Stream errors keep the session 401 mapping and surface `503` with its
    /// `Retry-After` delay so the reconnect loop can honor the server's bound.
    static func streamFailure(response: HTTPURLResponse) -> MarinerError {
        if response.statusCode == 503 {
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After")
                .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return .unavailable(retryAfterSeconds: retryAfter)
        }
        return mapError(data: Data(), response: response, unauthorizedContext: .session)
    }
}
