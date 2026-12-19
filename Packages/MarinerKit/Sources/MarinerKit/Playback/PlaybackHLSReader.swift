import Foundation

/// One client registration on a potentially shared server session. Keep the
/// creating service and reader identity together, even across a new load.
@MainActor
final class PlaybackHLSReader {
    private let service: any PlaybackService
    private let clientId: String
    private var sessionId: String?
    private var released = false

    init(service: any PlaybackService, clientId: String) {
        self.service = service
        self.clientId = clientId
    }

    func start(
        itemId: String,
        resume: Double,
        subtitleTrackId: String? = nil
    ) async throws -> HlsSession {
        let session = try await service.startHlsSession(
            itemId: itemId,
            startSeconds: resume,
            clientSessionId: clientId,
            subtitleTrackId: subtitleTrackId
        )
        sessionId = session.sessionId
        if released || Task.isCancelled {
            await release()?.value
            throw CancellationError()
        }
        return session
    }

    /// Take ownership synchronously. An independent task can still send the
    /// delete when the task that was loading the playlist has been cancelled.
    func release() -> Task<Void, Never>? {
        released = true
        guard let sessionId else { return nil }
        self.sessionId = nil
        return Task { [service, clientId] in
            try? await service.endHlsSession(sessionId: sessionId, clientSessionId: clientId)
        }
    }
}
