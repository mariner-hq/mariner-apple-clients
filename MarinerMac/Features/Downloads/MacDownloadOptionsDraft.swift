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
    var isHDRRequested = false

    private static let hdrCapableCodecs: Set<String> = ["hevc", "av1"]

    init() {}

    static func recommendedMode(for technicalInfo: TechnicalInfo?) -> DownloadMode {
        DownloadMode.recommended(for: technicalInfo)
    }

    /// Web download dialog rule: the server advertises an HDR/10-bit encoder,
    /// the source is HDR or high bit depth, and the requested copy codec can
    /// carry it (HEVC or AV1). Missing technical metadata never enables HDR.
    static func allowsHDR(
        options: DownloadOptions,
        technicalInfo: TechnicalInfo?,
        codec: String?
    ) -> Bool {
        guard options.supportsHDR,
              let technicalInfo,
              technicalInfo.sourceHdr || technicalInfo.highBitDepth,
              let codec = codec?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              hdrCapableCodecs.contains(codec)
        else { return false }
        return true
    }

    func isHDREligible(
        options: DownloadOptions,
        technicalInfo: TechnicalInfo?
    ) -> Bool {
        Self.allowsHDR(
            options: options,
            technicalInfo: technicalInfo,
            codec: requestCodec(in: options)
        )
    }

    mutating func normalize(
        options: DownloadOptions,
        tracks: [SubtitleTrack],
        technicalInfo: TechnicalInfo? = nil
    ) {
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
        resetHDRIfIneligible(options: options, technicalInfo: technicalInfo)
    }

    mutating func selectCodec(
        _ codec: String?,
        options: DownloadOptions,
        technicalInfo: TechnicalInfo?
    ) {
        selectedCodec = codec
        resetHDRIfIneligible(options: options, technicalInfo: technicalInfo)
    }

    mutating func resetHDRIfIneligible(
        options: DownloadOptions,
        technicalInfo: TechnicalInfo?
    ) {
        if isHDRRequested, !isHDREligible(options: options, technicalInfo: technicalInfo) {
            isHDRRequested = false
        }
    }

    func requestHDR(
        options: DownloadOptions,
        technicalInfo: TechnicalInfo?
    ) -> Bool {
        isHDRRequested && isHDREligible(options: options, technicalInfo: technicalInfo)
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
