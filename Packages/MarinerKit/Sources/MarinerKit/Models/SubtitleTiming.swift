import Foundation

/// Session-only subtitle sync math and content-time cue resolution.
public enum SubtitleTiming {
    public static let offsetRange: ClosedRange<Double> = -30...30
    public static let step: Double = 0.5

    public static func clamp(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return min(max(seconds, offsetRange.lowerBound), offsetRange.upperBound)
    }

    public static func adjusted(_ current: Double, by delta: Double) -> Double {
        clamp(clamp(current) + (delta.isFinite ? delta : 0))
    }

    /// Active cue text at content-time `seconds` shifted by `offset`.
    /// Positive offsets show cues earlier (`seconds + offset`), matching the
    /// WebUI subtitle layer. Sidecar cues use absolute content time, so the
    /// same lookup stays aligned after HLS window restarts and seeks.
    public static func activeText(
        in cues: [VttCue],
        at seconds: Double,
        offset: Double
    ) -> String? {
        guard seconds.isFinite, offset.isFinite else { return nil }
        return WebVTT.activeText(in: cues, at: seconds + offset)
    }
}
