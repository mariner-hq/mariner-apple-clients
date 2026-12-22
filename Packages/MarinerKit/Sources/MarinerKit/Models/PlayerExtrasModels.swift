import Foundation

/// One discoverable subtitle track from `GET /items/{id}/subtitles`.
public struct SubtitleTrack: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let mediaItemId: String
    public let format: String
    public let source: String
    public let servable: Bool
    public let burnable: Bool
    public let forced: Bool
    public let isDefault: Bool
    public let hearingImpaired: Bool
    public let language: String?
    public let title: String?
    public let trackIndex: Int?

    public init(
        id: String,
        mediaItemId: String,
        format: String,
        source: String,
        servable: Bool,
        burnable: Bool = false,
        forced: Bool = false,
        isDefault: Bool = false,
        hearingImpaired: Bool = false,
        language: String? = nil,
        title: String? = nil,
        trackIndex: Int? = nil
    ) {
        self.id = id
        self.mediaItemId = mediaItemId
        self.format = format
        self.source = source
        self.servable = servable
        self.burnable = burnable
        self.forced = forced
        self.isDefault = isDefault
        self.hearingImpaired = hearingImpaired
        self.language = language
        self.title = title
        self.trackIndex = trackIndex
    }

    public var label: String {
        if let title = title?.trimmedNonEmpty { return title }
        if let language = language?.trimmedNonEmpty { return language.uppercased() }
        return format.uppercased()
    }

    /// User-facing track category. Servable tracks are text subtitles; PGS and
    /// DVD bitmap formats (or server-marked burnable tracks) are image-only;
    /// every other non-servable format is unsupported and not an image track.
    public var subtitleKind: SubtitleTrackKind {
        if servable { return .text }
        let normalized = format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if burnable || Self.bitmapFormats.contains(normalized) {
            return .image
        }
        return .unsupported
    }

    private static let bitmapFormats: Set<String> = [
        "hdmv_pgs_subtitle",
        "dvd_subtitle",
    ]
}

public enum SubtitleTrackKind: Sendable, Equatable {
    case text
    case image
    case unsupported
}

/// One media marker (chapter, intro or credits segment).
public struct MediaMarker: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let kind: String
    public let startSeconds: Double
    public let endSeconds: Double?
    public let title: String?
    public let source: String
    public let confidence: Double?

    public init(
        id: String,
        kind: String,
        startSeconds: Double,
        endSeconds: Double? = nil,
        title: String? = nil,
        source: String = "embedded",
        confidence: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.title = title
        self.source = source
        self.confidence = confidence
    }

    public var isSkippable: Bool {
        guard kind == "intro" || kind == "credits",
              let endSeconds, endSeconds.isFinite, endSeconds > startSeconds
        else { return false }
        return true
    }
}

public struct MarkersResponse: Decodable, Sendable, Hashable {
    public let markers: [MediaMarker]
    public let analysisStatus: String
    private let orderedChapters: [MediaMarker]

    private enum CodingKeys: String, CodingKey {
        case markers
        case analysisStatus
    }

    public init(markers: [MediaMarker], analysisStatus: String = "completed") {
        self.markers = markers
        self.analysisStatus = analysisStatus
        self.orderedChapters = MarkersResponse.orderedChapters(from: markers)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let markers = try container.decode([MediaMarker].self, forKey: .markers)
        let analysisStatus = try container.decode(String.self, forKey: .analysisStatus)
        self.init(markers: markers, analysisStatus: analysisStatus)
    }

    private static func orderedChapters(from markers: [MediaMarker]) -> [MediaMarker] {
        // Swift's stable sort preserves server order for coincident starts.
        markers.filter {
            $0.kind == "chapter" && (0...Double(Int32.max)).contains($0.startSeconds)
        }.sorted { $0.startSeconds < $1.startSeconds }
    }

    /// Embedded chapter markers in start order. Point-like chapters keep a nil
    /// end and invalid times are never used to infer one. Non-finite or
    /// negative starts cannot be sought and are omitted; equal starts keep
    /// their server order. The immutable order is cached per response so
    /// position ticks never re-sort the wire list.
    public var chapters: [MediaMarker] { orderedChapters }

    /// Index of the chapter whose start is at or before `seconds`, or -1
    /// before the first chapter. Mirrors the WebUI's start-based highlight:
    /// chapter ends are never used to infer the active range.
    public func activeChapterIndex(at seconds: Double) -> Int {
        var active = -1
        for (index, chapter) in orderedChapters.enumerated() {
            guard chapter.startSeconds <= seconds else { break }
            active = index
        }
        return active
    }

    public func activeSkipMarker(at seconds: Double) -> MediaMarker? {
        markers.first { marker in
            guard marker.isSkippable, let end = marker.endSeconds else { return false }
            return marker.startSeconds <= seconds && seconds < end
        }
    }

    public var isAnalysisPending: Bool {
        analysisStatus == "pending" || analysisStatus == "absent"
    }
}

public struct TrickplayFrame: Decodable, Sendable, Hashable {
    public let t: Double
    public let x: Int
    public let y: Int

    public init(t: Double, x: Int, y: Int) {
        self.t = t
        self.x = x
        self.y = y
    }
}

public struct TrickplayManifest: Decodable, Sendable, Hashable {
    public let spriteUrl: String
    public let thumbWidth: Int
    public let thumbHeight: Int
    public let tileColumns: Int
    public let tileRows: Int
    public let intervalSeconds: Int
    public let frameCount: Int
    public let frames: [TrickplayFrame]

    public init(
        spriteUrl: String,
        thumbWidth: Int,
        thumbHeight: Int,
        tileColumns: Int,
        tileRows: Int,
        intervalSeconds: Int,
        frameCount: Int,
        frames: [TrickplayFrame]
    ) {
        self.spriteUrl = spriteUrl
        self.thumbWidth = thumbWidth
        self.thumbHeight = thumbHeight
        self.tileColumns = tileColumns
        self.tileRows = tileRows
        self.intervalSeconds = intervalSeconds
        self.frameCount = frameCount
        self.frames = frames
    }

    /// Frame covering `seconds` (last frame with t <= seconds, else the first).
    public func frame(at seconds: Double) -> TrickplayFrame? {
        guard !frames.isEmpty else { return nil }
        var low = 0
        var high = frames.count - 1
        var best = 0
        while low <= high {
            let mid = (low + high) / 2
            if frames[mid].t <= seconds {
                best = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return frames[best]
    }
}

/// A parsed WebVTT cue with content-time bounds.
public struct VttCue: Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Minimal WebVTT parser for the player's custom subtitle overlay. Styled
/// blocks, cue ids and inline tags are skipped; timings and plain text matter.
public enum WebVTT {
    public static func parse(_ text: String) -> [VttCue] {
        var cues: [VttCue] = []
        enumerateCues(text, cancellation: {}) { cue in
            cues.append(cue)
        }
        return cues
    }

    /// Parses WebVTT on the bounded background worker, propagating cancellation.
    public static func parseOffMain(_ text: String) async throws -> [VttCue] {
        try await SubtitleTextWorker.shared.parseWebVTT(text)
    }

    static func parseCancellable(_ text: String) throws -> [VttCue] {
        var cues: [VttCue] = []
        try enumerateCues(text, cancellation: {
            try Task.checkCancellation()
        }) { cue in
            cues.append(cue)
        }
        return cues
    }

    static func enumerateCues(
        _ text: String,
        cancellation: () throws -> Void,
        _ body: (VttCue) throws -> Void
    ) rethrows {
        var cursor = WebVTTLineCursor(text)
        var builder = WebVTTCueTextBuilder()
        var current = try cursor.next(cancellation: cancellation)
        while let line = current {
            try cancellation()
            guard let arrow = line.range(of: "-->") else {
                current = try cursor.next(cancellation: cancellation)
                continue
            }
            let startText = String(line[..<arrow.lowerBound])
            let endText = String(line[arrow.upperBound...])
            guard let start = parseTimestamp(startText), let end = parseTimestamp(endText) else {
                current = try cursor.next(cancellation: cancellation)
                continue
            }
            builder.begin()
            var firstPayloadLine = true
            var nextLine = try cursor.next(cancellation: cancellation)
            while let candidate = nextLine {
                try cancellation()
                if candidate.trimmingCharacters(in: .whitespaces).isEmpty
                    || candidate.contains("-->")
                {
                    break
                }
                try builder.appendLine(
                    candidate,
                    leadingNewline: !firstPayloadLine,
                    cancellation: cancellation
                )
                firstPayloadLine = false
                nextLine = try cursor.next(cancellation: cancellation)
            }
            let cleaned = try builder.finish(cancellation: cancellation)
            if !cleaned.isEmpty {
                try body(VttCue(start: start, end: end, text: cleaned))
            }
            current = nextLine
        }
        try cancellation()
    }

    /// Active cue text at a content-time position, newline-joined.
    public static func activeText(in cues: [VttCue], at seconds: Double) -> String? {
        let active = cues
            .filter { $0.start <= seconds && seconds < $0.end }
            .map(\.text)
        return active.isEmpty ? nil : active.joined(separator: "\n")
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let token = raw
            .trimmingCharacters(in: .whitespaces)
            .split(separator: " ")
            .first
            .map(String.init) ?? ""
        let parts = token
            .replacingOccurrences(of: ",", with: ".")
            .split(separator: ":")
            .map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let secondsPart = parts[parts.count - 1]
        let minutesPart = parts[parts.count - 2]
        guard let seconds = Double(secondsPart),
              let minutes = Int(minutesPart),
              seconds.isFinite, seconds >= 0, minutes >= 0
        else { return nil }
        let hours = parts.count == 3 ? Int(parts[0]) ?? -1 : 0
        guard hours >= 0 else { return nil }
        return Double(hours) * 3600 + Double(minutes) * 60 + seconds
    }

}

private let subtitleCancellationStride = 16_384

/// Streams logical lines over the original String without materializing a
/// normalized copy or a per-line String array. Line endings follow the
/// earlier `\r\n`/`\r` -> `\n` normalization and preserve trailing empty lines.
private struct WebVTTLineCursor {
    private let text: String
    private let scalars: String.UnicodeScalarView
    private var position: String.Index
    private var didYieldLine = false
    private var pendingTrailingEmptyLine = false

    init(_ text: String) {
        self.text = text
        scalars = text.unicodeScalars
        position = text.unicodeScalars.startIndex
    }

    mutating func next(cancellation: () throws -> Void) rethrows -> Substring? {
        if position == scalars.endIndex {
            if !didYieldLine {
                didYieldLine = true
                return text[position...]
            }
            if pendingTrailingEmptyLine {
                pendingTrailingEmptyLine = false
                return text[position...]
            }
            return nil
        }
        try cancellation()
        let start = position
        var index = start
        var processed = 0
        var nextCancellationCheck = subtitleCancellationStride
        while index < scalars.endIndex {
            let value = scalars[index].value
            if value == 10 {
                let line = text[start..<index]
                position = scalars.index(after: index)
                pendingTrailingEmptyLine = true
                didYieldLine = true
                return line
            }
            if value == 13 {
                let line = text[start..<index]
                let afterCarriageReturn = scalars.index(after: index)
                if afterCarriageReturn < scalars.endIndex,
                   scalars[afterCarriageReturn].value == 10
                {
                    position = scalars.index(after: afterCarriageReturn)
                } else {
                    position = afterCarriageReturn
                }
                pendingTrailingEmptyLine = true
                didYieldLine = true
                return line
            }
            processed += 1
            if processed >= nextCancellationCheck {
                try cancellation()
                nextCancellationCheck = processed + subtitleCancellationStride
            }
            index = scalars.index(after: index)
        }
        let line = text[start..<scalars.endIndex]
        position = scalars.endIndex
        pendingTrailingEmptyLine = false
        didYieldLine = true
        return line
    }
}

/// Reuses one byte buffer across cues. Tag removal, ordered entity decoding
/// and decoding into the final String happen in bounded temporary space.
struct WebVTTCueTextBuilder {
    private static let ampersand = UInt8(ascii: "&")
    private static let lessThan = UInt8(ascii: "<")
    private static let greaterThan = UInt8(ascii: ">")
    private static let newline = UInt8(ascii: "\n")
    private static let ampEntity = Array("&amp;".utf8)
    private static let ltEntity = Array("&lt;".utf8)
    private static let gtEntity = Array("&gt;".utf8)
    private static let nbspEntity = Array("&nbsp;".utf8)

    private var bytes: [UInt8] = []
    private var tagStart: Int?

    mutating func begin() {
        bytes.removeAll(keepingCapacity: true)
        tagStart = nil
    }

    mutating func appendLine(
        _ line: Substring,
        leadingNewline: Bool,
        cancellation: () throws -> Void
    ) rethrows {
        if leadingNewline {
            appendStripped(Self.newline)
        }
        var processed = 0
        var nextCancellationCheck = subtitleCancellationStride
        for byte in line.utf8 {
            appendStripped(byte)
            processed += 1
            if processed >= nextCancellationCheck {
                try cancellation()
                nextCancellationCheck = processed + subtitleCancellationStride
            }
        }
    }

    private mutating func appendStripped(_ byte: UInt8) {
        if byte == Self.lessThan {
            if tagStart == nil { tagStart = bytes.count }
            bytes.append(byte)
        } else if let start = tagStart {
            bytes.append(byte)
            if byte == Self.greaterThan {
                bytes.removeSubrange(start..<bytes.count)
                tagStart = nil
            }
        } else {
            bytes.append(byte)
        }
    }

    mutating func finish(cancellation: () throws -> Void) rethrows -> String {
        try cancellation()
        let count = bytes.count
        var read = 0
        var write = 0
        var nextCancellationCheck = subtitleCancellationStride
        while read < count {
            if bytes[read] == Self.ampersand,
               Self.matches(Self.ampEntity, in: bytes, at: read, limit: count)
            {
                bytes[write] = Self.ampersand
                write += 1
                read += Self.ampEntity.count
            } else {
                bytes[write] = bytes[read]
                write += 1
                read += 1
            }
            if read >= nextCancellationCheck {
                try cancellation()
                nextCancellationCheck = read + subtitleCancellationStride
            }
        }
        let afterAmpersand = write
        read = 0
        write = 0
        nextCancellationCheck = subtitleCancellationStride
        while read < afterAmpersand {
            let byte = bytes[read]
            if byte == Self.ampersand {
                if Self.matches(Self.ltEntity, in: bytes, at: read, limit: afterAmpersand) {
                    bytes[write] = Self.lessThan
                    write += 1
                    read += Self.ltEntity.count
                } else if Self.matches(Self.gtEntity, in: bytes, at: read, limit: afterAmpersand) {
                    bytes[write] = Self.greaterThan
                    write += 1
                    read += Self.gtEntity.count
                } else if Self.matches(Self.nbspEntity, in: bytes, at: read, limit: afterAmpersand) {
                    bytes[write] = UInt8(ascii: " ")
                    write += 1
                    read += Self.nbspEntity.count
                } else {
                    bytes[write] = byte
                    write += 1
                    read += 1
                }
            } else {
                bytes[write] = byte
                write += 1
                read += 1
            }
            if read >= nextCancellationCheck {
                try cancellation()
                nextCancellationCheck = read + subtitleCancellationStride
            }
        }
        try cancellation()
        guard write > 0 else {
            if bytes.capacity > 65_536 { bytes = [] }
            return ""
        }
        let cleaned = String(decoding: bytes[0..<write], as: UTF8.self)
        if bytes.capacity > 65_536 {
            bytes = []
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @inline(__always)
    private static func matches(
        _ pattern: [UInt8],
        in bytes: [UInt8],
        at index: Int,
        limit: Int
    ) -> Bool {
        let count = pattern.count
        guard index + count <= limit else { return false }
        var offset = 0
        while offset < count {
            if bytes[index + offset] != pattern[offset] {
                return false
            }
            offset += 1
        }
        return true
    }
}

/// Serial off-main worker for CPU-heavy subtitle text parsing and preview
/// formatting. One actor bounds concurrent document processing while keeping
/// MainActor free of splits, regex cleanup and joins.
actor SubtitleTextWorker {
    static let shared = SubtitleTextWorker()

    func parseWebVTT(_ text: String) throws -> [VttCue] {
        try WebVTT.parseCancellable(text)
    }

    func previewText(_ vtt: String) throws -> String {
        try SubtitlePreviewText.readableCancellable(vtt)
    }
}

protocol SubtitleTextProcessing: Sendable {
    func parseWebVTT(_ text: String) async throws -> [VttCue]
    func previewText(_ vtt: String) async throws -> String
}

struct LiveSubtitleTextProcessing: SubtitleTextProcessing {
    func parseWebVTT(_ text: String) async throws -> [VttCue] {
        try await WebVTT.parseOffMain(text)
    }

    func previewText(_ vtt: String) async throws -> String {
        try await SubtitlePreviewText.readableOffMain(vtt)
    }
}
