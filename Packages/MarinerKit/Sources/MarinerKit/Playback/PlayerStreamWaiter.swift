import Foundation

/// Waits for a freshly started HLS preparation to publish its master playlist,
/// retrying while the server reports the transcode as still warming up.
public enum PlayerStreamWaiter {
    public static func waitForPlaylist(path: String, client: MarinerClient) async throws {
        try await waitForPlaylist(path: path, client: client, deadline: .now + .seconds(60))
    }

    static func waitForPlaylist(
        path: String, client: MarinerClient, deadline: ContinuousClock.Instant
    ) async throws {
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            do {
                _ = try await client.fetchData(path: path)
                try Task.checkCancellation()
                return
            } catch let error as MarinerError {
                try Task.checkCancellation()
                switch error {
                case let .server(status, _, _) where status == 404:
                    try await Task.sleep(until: min(deadline, .now + .milliseconds(250)), clock: .continuous)
                    continue
                case .unavailable:
                    try await Task.sleep(until: min(deadline, .now + .milliseconds(250)), clock: .continuous)
                    continue
                default:
                    throw error
                }
            }
        }
        try Task.checkCancellation()
        throw MarinerError.server(
            status: 408,
            code: "timeout",
            message: strings.player.streamTimeout
        )
    }
}
