import Foundation
import Observation

/// One completed episode owns one offer. Ending the offer invalidates both
/// pending clock ticks and preference responses, even on a replay of the same ID.
@MainActor
@Observable
public final class NextUpOffer {
    public let item: MediaItem
    public private(set) var autoplay: Bool
    public private(set) var remaining: Int?
    public private(set) var isSaving = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false

    private let wait: Int
    private var active = true
    private var revision = 0

    public init(item: MediaItem, preferences: PlaybackPreferences) {
        self.item = item
        autoplay = preferences.autoplayNext
        wait = min(30, max(0, preferences.nextUpWait))
        remaining = autoplay ? wait : nil
    }

    public func dismiss() {
        active = false
        remaining = nil
    }

    /// The caller owns the timer task. A switch change immediately disables
    /// advancement, including when a failed write leaves the server setting on.
    public func countDown() async -> Bool {
        await countDown { try await Task.sleep(for: .seconds(1)) }
    }

    func countDown(tick: () async throws -> Void) async -> Bool {
        let start = revision
        while active, start == revision, !Task.isCancelled, let seconds = remaining {
            if seconds == 0 { return true }
            do { try await tick() } catch { return false }
            guard active, start == revision, !Task.isCancelled else { return false }
            remaining = seconds - 1
        }
        return false
    }

    public func setAutoplay(_ enabled: Bool, client: MarinerClient) async {
        guard active, !isSaving, !authExpired, !Task.isCancelled else { return }
        revision += 1
        remaining = nil
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        let key = "playback.autoplay_next"
        let outcome = await StoreOperation.cancellable {
            try await client.setPreference(key: key, value: .bool(enabled))
        }
        guard active, let outcome else { return }
        switch outcome {
        case let .success(response):
            guard response.key == key, response.applied, response.value == .bool(enabled) else {
                errorMessage = MarinerError.invalidResponse.localizedDescription
                return
            }
            autoplay = enabled
            remaining = enabled ? wait : nil
        case .unauthorized:
            authExpired = true
        case let .failure(message):
            errorMessage = message
        }
    }
}
