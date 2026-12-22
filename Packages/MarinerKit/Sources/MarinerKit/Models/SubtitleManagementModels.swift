import Foundation

/// One provider subtitle search result from
/// `GET /api/v1/items/{id}/subtitles/search`, mirroring
/// `SubtitleCandidateResponse` in the server OpenAPI spec.
public struct SubtitleCandidate: Decodable, Sendable, Hashable, Identifiable {
    public let provider: String
    public let providerFileId: String
    public let language: String?
    public let format: String?
    public let title: String?
    public let releaseName: String?
    public let hearingImpaired: Bool
    public let forced: Bool
    public let downloads: Int?
    public let fps: Double?
    public let uploader: String?
    public let year: Int?

    public var id: String { "\(provider):\(providerFileId)" }

    public init(
        provider: String,
        providerFileId: String,
        language: String? = nil,
        format: String? = nil,
        title: String? = nil,
        releaseName: String? = nil,
        hearingImpaired: Bool = false,
        forced: Bool = false,
        downloads: Int? = nil,
        fps: Double? = nil,
        uploader: String? = nil,
        year: Int? = nil
    ) {
        self.provider = provider
        self.providerFileId = providerFileId
        self.language = language
        self.format = format
        self.title = title
        self.releaseName = releaseName
        self.hearingImpaired = hearingImpaired
        self.forced = forced
        self.downloads = downloads
        self.fps = fps
        self.uploader = uploader
        self.year = year
    }
}

/// Request body for `POST /api/v1/items/{id}/subtitles/download` and
/// `POST /api/v1/items/{id}/subtitles/preview`, mirroring the server's
/// `SubtitleDownloadRequest` fields exactly.
public struct SubtitleDownloadRequest: Encodable, Sendable, Equatable {
    public let provider: String
    public let providerFileId: String
    public let language: String?
    public let title: String?
    public let releaseName: String?
    public let forced: Bool
    public let hearingImpaired: Bool

    public init(
        provider: String,
        providerFileId: String,
        language: String? = nil,
        title: String? = nil,
        releaseName: String? = nil,
        forced: Bool = false,
        hearingImpaired: Bool = false
    ) {
        self.provider = provider
        self.providerFileId = providerFileId
        self.language = language
        self.title = title
        self.releaseName = releaseName
        self.forced = forced
        self.hearingImpaired = hearingImpaired
    }

    /// Provenance sent for a provider candidate: provider, file id, language,
    /// title, release name and flags. The server re-downloads and sniffs the
    /// format, so provider-only metadata such as fps and downloads is omitted.
    public init(candidate: SubtitleCandidate) {
        self.init(
            provider: candidate.provider,
            providerFileId: candidate.providerFileId,
            language: candidate.language,
            title: candidate.title,
            releaseName: candidate.releaseName,
            forced: candidate.forced,
            hearingImpaired: candidate.hearingImpaired
        )
    }
}

/// Pure presentation helpers shared by the detail subtitle manager.
public enum SubtitleCandidateOrdering {
    /// Frame-rate distance first, then language code, then most downloads,
    /// matching the WebUI subtitle picker. Ties keep a deterministic server
    /// order by provider and file id.
    public static func sorted(
        _ candidates: [SubtitleCandidate],
        itemFps: Double?
    ) -> [SubtitleCandidate] {
        candidates.sorted { first, second in
            let firstDistance = fpsDistance(first.fps, itemFps: itemFps)
            let secondDistance = fpsDistance(second.fps, itemFps: itemFps)
            if firstDistance != secondDistance {
                return firstDistance < secondDistance
            }
            let firstLanguage = normalizedLanguage(first.language) ?? ""
            let secondLanguage = normalizedLanguage(second.language) ?? ""
            if firstLanguage != secondLanguage {
                return firstLanguage < secondLanguage
            }
            let firstDownloads = first.downloads ?? -1
            let secondDownloads = second.downloads ?? -1
            if firstDownloads != secondDownloads {
                return firstDownloads > secondDownloads
            }
            if first.provider != second.provider {
                return first.provider < second.provider
            }
            return first.providerFileId < second.providerFileId
        }
    }

    /// Unique, sorted language codes present in a candidate list.
    public static func languageCodes(in candidates: [SubtitleCandidate]) -> [String] {
        var codes = Set<String>()
        for candidate in candidates {
            if let code = normalizedLanguage(candidate.language) {
                codes.insert(code)
            }
        }
        return codes.sorted()
    }

    public static func isPerfectMatch(
        _ candidate: SubtitleCandidate,
        itemFps: Double?
    ) -> Bool {
        guard let itemFps, let fps = candidate.fps,
              itemFps.isFinite, fps.isFinite else { return false }
        return abs(fps - itemFps) < 0.05
    }

    public static func normalizedLanguage(_ code: String?) -> String? {
        guard let trimmed = code?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed.lowercased()
    }

    private static func fpsDistance(_ fps: Double?, itemFps: Double?) -> Double {
        guard let itemFps, let fps, itemFps.isFinite, fps.isFinite else {
            return .infinity
        }
        return abs(fps - itemFps)
    }
}

/// Language names and conventional flags for subtitle rows. Display names use
/// the viewer's locale; unknown codes fall back to the uppercased code.
public enum SubtitleLanguage {
    public static func displayName(for code: String?, locale: Locale) -> String? {
        guard let normalized = SubtitleCandidateOrdering.normalizedLanguage(code) else {
            return nil
        }
        let localized = locale.localizedString(forLanguageCode: normalized)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let localized, !localized.isEmpty {
            return localized.prefix(1).uppercased() + localized.dropFirst()
        }
        return normalized.uppercased()
    }

    public static func flag(for code: String?) -> String? {
        guard let normalized = SubtitleCandidateOrdering.normalizedLanguage(code),
              let country = countries[normalized] else { return nil }
        return country.unicodeScalars.map { scalar -> String in
            guard let regional = UnicodeScalar(0x1F1E6 + scalar.value - 65) else { return "" }
            return String(regional)
        }.joined()
    }

    private static let countries: [String: String] = [
        "en": "GB", "fr": "FR", "de": "DE", "es": "ES", "it": "IT", "pt": "PT",
        "nl": "NL", "ru": "RU", "uk": "UA", "pl": "PL", "cs": "CZ", "sk": "SK",
        "hu": "HU", "ro": "RO", "bg": "BG", "el": "GR", "tr": "TR", "ar": "SA",
        "he": "IL", "fa": "IR", "hi": "IN", "bn": "BD", "ur": "PK", "ta": "IN",
        "te": "IN", "zh": "CN", "ja": "JP", "ko": "KR", "th": "TH", "vi": "VN",
        "id": "ID", "ms": "MY", "sv": "SE", "no": "NO", "da": "DK", "fi": "FI",
        "is": "IS", "et": "EE", "lv": "LV", "lt": "LT", "sr": "RS", "hr": "HR",
        "sl": "SI", "sq": "AL", "mk": "MK", "cy": "GB", "ga": "IE",
    ]
}

/// Turns a provider preview WebVTT payload into readable cue text without
/// saving anything. Cues keep their timing line; non-cue payloads fall back to
/// trimmed source text.
public enum SubtitlePreviewText {
    public static func readable(_ vtt: String) -> String {
        readableCancellable(vtt, cancellation: {})
    }

    /// Builds preview text on the bounded background worker, propagating cancellation.
    public static func readableOffMain(_ vtt: String) async throws -> String {
        try await SubtitleTextWorker.shared.previewText(vtt)
    }

    static func readableCancellable(_ vtt: String) throws -> String {
        try readableCancellable(vtt, cancellation: {
            try Task.checkCancellation()
        })
    }

    static func readableCancellable(
        _ vtt: String,
        cancellation: () throws -> Void
    ) rethrows -> String {
        var output = ""
        var cueCount = 0
        try WebVTT.enumerateCues(vtt, cancellation: cancellation) { cue in
            try cancellation()
            if cueCount == 0 {
                output.reserveCapacity(vtt.utf8.count)
            } else {
                output.append("\n\n")
            }
            appendCue(cue, to: &output)
            cueCount += 1
        }
        try cancellation()
        guard cueCount > 0 else {
            return vtt.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return output
    }

    private static func appendCue(_ cue: VttCue, to output: inout String) {
        output.append(timecode(cue.start))
        output.append(" --> ")
        output.append(timecode(cue.end))
        output.append("\n")
        output.append(cue.text)
    }

    private static func timecode(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let whole = Int(min(clamped.rounded(.towardZero), Double(Int32.max)))
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        let remainder = whole % 60
        let format = hours > 0 ? "%02d:%02d:%02d" : "%02d:%02d"
        if hours > 0 {
            return String(format: format, hours, minutes, remainder)
        }
        return String(format: format, minutes, remainder)
    }
}

public extension Notification.Name {
    /// Posted on the main actor with the item id after a subtitle download or
    /// delete succeeds so an active player can refresh its track list without
    /// restarting playback.
    static let subtitleTracksDidChange = Notification.Name("mariner.subtitleTracksDidChange")
}
