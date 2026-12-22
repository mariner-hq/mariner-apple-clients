import Foundation

/// Authorization belongs to this exact initial media URL.
public struct PlaybackMediaRequest: Sendable {
    public let url: URL
    public let headers: [String: String]
}

/// Network operations required by the shared playback engine. Production uses
/// `ClientPlaybackService`; tests inject a fake without URLSession.
@MainActor
public protocol PlaybackService: AnyObject {
    func streamURL(itemId: String) -> URL?
    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession
    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String,
        subtitleTrackId: String?
    ) async throws -> HlsSession
    func waitForPlaylist(path: String) async throws
    func resolvedURL(forPath path: String) -> URL?
    func mediaRequestHeaders() -> [String: String]
    func mediaRequest(for url: URL) -> PlaybackMediaRequest
    func endHlsSession(sessionId: String, clientSessionId: String) async throws
    func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws
}

public extension PlaybackService {
    /// Preserve existing third-party conformers. They keep the original start
    /// signature and receive no burn-in request unless they implement the
    /// additive overload.
    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String,
        subtitleTrackId: String?
    ) async throws -> HlsSession {
        try await startHlsSession(
            itemId: itemId,
            startSeconds: startSeconds,
            clientSessionId: clientSessionId
        )
    }

    /// Compatibility default for existing conformers. HTTP(S) URLs keep the
    /// previous behavior; local files and other schemes never receive media
    /// headers. Conformers that serve multiple origins should implement
    /// `mediaRequest(for:)` with an explicit scope check, as the production
    /// adapter below does from the configured server scope.
    func mediaRequest(for url: URL) -> PlaybackMediaRequest {
        guard ServerScope.isWebURL(url) else {
            return PlaybackMediaRequest(url: url, headers: [:])
        }
        return PlaybackMediaRequest(url: url, headers: mediaRequestHeaders())
    }
}

/// `MarinerClient` adapter for the shared playback engine.
@MainActor
public final class ClientPlaybackService: PlaybackService {
    private let client: MarinerClient

    public init(client: MarinerClient) {
        self.client = client
    }

    public func streamURL(itemId: String) -> URL? {
        client.streamURL(itemId: itemId)
    }

    public func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        try await client.startHlsSession(
            itemId: itemId,
            startSeconds: startSeconds,
            clientSessionId: clientSessionId
        )
    }

    public func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String,
        subtitleTrackId: String?
    ) async throws -> HlsSession {
        try await client.startHlsSession(
            itemId: itemId,
            startSeconds: startSeconds,
            clientSessionId: clientSessionId,
            subtitleTrackId: subtitleTrackId
        )
    }

    public func waitForPlaylist(path: String) async throws {
        try await PlayerStreamWaiter.waitForPlaylist(path: path, client: client)
    }

    public func resolvedURL(forPath path: String) -> URL? {
        client.resolvedURL(forPath: path)
    }

    public func mediaRequestHeaders() -> [String: String] {
        client.mediaRequestHeaders()
    }

    public func mediaRequest(for url: URL) -> PlaybackMediaRequest {
        client.mediaRequest(for: url)
    }

    public func endHlsSession(sessionId: String, clientSessionId: String) async throws {
        try await client.endHlsSession(
            sessionId: sessionId,
            clientSessionId: clientSessionId
        )
    }

    public func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws {
        _ = try await client.updatePlaybackState(
            itemId: itemId,
            positionSeconds: position,
            durationSeconds: duration
        )
    }
}
