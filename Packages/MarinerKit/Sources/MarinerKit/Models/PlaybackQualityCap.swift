import Foundation

/// A preferred maximum resolution and bitrate for solo adaptive HLS playback.
/// Options come only from verified server ladder tiers present in a session's
/// `active_tiers`: the server ladder is 1080p, 720p and 480p, and below-floor
/// `source` sessions have no verified tier metadata to expose. Selecting a
/// preference passes these values to `AVPlayerItem` as
/// `preferredMaximumResolution` and `preferredPeakBitRate`, which AVPlayer
/// treats as preferences rather than guaranteed limits, and never claims a
/// specific quality or the currently playing quality.
public struct PlaybackQualityCap: Sendable, Hashable, Identifiable {
    public let tierName: String
    public let maxWidth: Int
    public let maxHeight: Int
    public let peakBitRate: Double

    public var id: String { tierName }

    private init(tierName: String, maxWidth: Int, maxHeight: Int, peakBitRate: Double) {
        self.tierName = tierName
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.peakBitRate = peakBitRate
    }

    /// Verified server ladder metadata from `RENDITION_LADDER` in the server
    /// source (`crates/media/src/hls.rs`). `peakBitRate` matches each tier's
    /// declared average HLS bandwidth, including audio and overhead.
    public static let verifiedLadder: [PlaybackQualityCap] = [
        PlaybackQualityCap(
            tierName: "1080p",
            maxWidth: 1920,
            maxHeight: 1080,
            peakBitRate: 5_800_000
        ),
        PlaybackQualityCap(
            tierName: "720p",
            maxWidth: 1280,
            maxHeight: 720,
            peakBitRate: 3_300_000
        ),
        PlaybackQualityCap(
            tierName: "480p",
            maxWidth: 854,
            maxHeight: 480,
            peakBitRate: 1_700_000
        ),
    ]

    /// Maps verified server `active_tiers` names to known options in server
    /// order, ignoring unknown names, duplicates and the unverified `source`
    /// tier.
    public static func verifiedCaps(forActiveTiers activeTiers: [String]) -> [PlaybackQualityCap] {
        var seen = Set<String>()
        return activeTiers.compactMap { name in
            guard seen.insert(name).inserted else { return nil }
            return verifiedLadder.first { $0.tierName == name }
        }
    }
}
