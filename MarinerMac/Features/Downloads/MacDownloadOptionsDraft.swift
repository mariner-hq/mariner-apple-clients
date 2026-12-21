import Foundation
import MarinerKit

/// Transient selection state for the macOS prepared-copy options sheet.
/// Normalization mirrors the iOS download dialog so defaults, codecs and
/// burn-in subtitle choices stay consistent across platforms.
struct MacDownloadOptionsDraft: Equatable, Sendable {
    var selectedTier: String?
    var selectedCodec: String?
    var selectedSubtitleTrackId: String?
    var isShowingMoreCodecOptions = false

    init() {}

    static func recommendedMode(for technicalInfo: TechnicalInfo?) -> DownloadMode {
        DownloadMode.recommended(for: technicalInfo)
    }

    mutating func normalize(options: DownloadOptions, tracks: [SubtitleTrack]) {
        if selectedTier == nil || !options.tiers.contains(where: { $0.name == selectedTier }) {
            selectedTier = options.tiers.first(where: { $0.name.lowercased() == "720p" })?.name
                ?? options.tiers.first?.name
        }
        if selectedCodec == nil || !options.codecs.contains(where: { $0.videoCodec == selectedCodec }) {
            selectedCodec = options.codecs.first(where: { $0.videoCodec.lowercased() == "h264" })?.videoCodec
                ?? options.codecs.first?.videoCodec
        }
        let choices = DownloadSubtitleChoice.choices(from: tracks)
        if let selectedSubtitleTrackId,
           !choices.contains(where: { $0.id == selectedSubtitleTrackId }) {
            self.selectedSubtitleTrackId = nil
        }
    }

    func requestTier(in options: DownloadOptions) -> String? {
        options.tiers.first(where: { $0.name == selectedTier })?.name
            ?? options.tiers.first?.name
    }

    func requestCodec(in options: DownloadOptions) -> String? {
        options.codecs.first(where: { $0.videoCodec == selectedCodec })?.videoCodec
            ?? options.codecs.first?.videoCodec
    }

    func requestSubtitleTrackId(in tracks: [SubtitleTrack]) -> String? {
        guard let selectedSubtitleTrackId,
              DownloadSubtitleChoice.choices(from: tracks).contains(where: {
                  $0.id == selectedSubtitleTrackId
              })
        else { return nil }
        return selectedSubtitleTrackId
    }
}
