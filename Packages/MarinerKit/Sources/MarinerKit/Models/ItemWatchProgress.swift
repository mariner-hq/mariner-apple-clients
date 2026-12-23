/// Ordinary Play prefers a validated local rendition. No resume on that
/// rendition means no timeline, even if another source has progress.
public struct ItemWatchProgress: Sendable {
    public let fraction: Double
    public let duration: Double

    @MainActor
    public init?(item: MediaItem, downloads: DownloadsStore?) {
        if let copy = downloads?.playableLocalCopy(for: item.id) {
            guard let resume = copy.resume, !resume.completed,
                  let progress = HomeLocalContinueWatching.progressFraction(
                    position: resume.positionSeconds, duration: resume.durationSeconds
                  ) else { return nil }
            fraction = progress
            duration = resume.durationSeconds
            return
        }
        guard let progress = item.progressFraction, let duration = item.durationSeconds else { return nil }
        fraction = progress
        self.duration = duration
    }
}
