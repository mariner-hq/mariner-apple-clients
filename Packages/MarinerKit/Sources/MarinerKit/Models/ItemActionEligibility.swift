import Foundation

/// Verified action eligibility for the item detail hero, mirroring the server
/// WebUI ItemDetailPage and the actual offline store. Missing sources never
/// offer remote play, download or watch-together starts, but a verified local
/// download stays playable. Episodes have no collection membership, and music
/// has no download or watch-together action.
public struct ItemActionEligibility: Sendable, Equatable {
    public let isMissing: Bool
    public let isMusic: Bool
    public let isEpisode: Bool
    public let hasLocalCopy: Bool
    public let canPlay: Bool
    public let playsOfflineCopyOnly: Bool
    public let canDownload: Bool
    public let canAddToCollection: Bool
    public let canTogether: Bool

    public init(item: MediaItem, libraryType: String? = nil, hasLocalCopy: Bool = false) {
        let music = libraryType == "music" || item.albumId != nil
        let videoLibrary = libraryType.map { $0 == "movie" || $0 == "tv" } ?? !music
        let missing = item.missingSince != nil
        let episode = item.seasonId != nil
        self.isMissing = missing
        self.isMusic = music
        self.isEpisode = episode
        self.hasLocalCopy = hasLocalCopy
        self.canPlay = !missing || hasLocalCopy
        self.playsOfflineCopyOnly = missing && hasLocalCopy
        self.canDownload = videoLibrary && !music && !missing
        self.canAddToCollection = !episode
        self.canTogether = videoLibrary && !music && !missing
    }
}
