import Foundation
import MarinerKit

/// Waits for a freshly started HLS preparation to publish its master playlist,
/// retrying while the server reports the transcode as still warming up.
enum PlayerStreamWaiter {
    static func waitForPlaylist(path: String, client: MarinerClient) async throws {
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if Task.isCancelled { throw CancellationError() }
            do {
                _ = try await client.fetchData(path: path)
                return
            } catch let error as MarinerError {
                if case let .server(status, _, _) = error, status == 404 || status == 503 {
                    try await Task.sleep(for: .milliseconds(250))
                    continue
                }
                throw error
            }
        }
        throw MarinerError.server(
            status: 408,
            code: "timeout",
            message: strings.player.streamTimeout
        )
    }
}
