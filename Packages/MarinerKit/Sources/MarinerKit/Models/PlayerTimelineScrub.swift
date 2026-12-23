import Foundation

/// Pure scrub state for a shared player progress slider. The slider reports
/// transient draft values while editing and commits only the final value on
/// release. `begin(at:)` never discards a value the slider already reported,
/// so a tap whose binding update precedes the begin callback still seeks to
/// the tapped position.
public struct PlayerTimelineScrub: Equatable, Sendable {
    public private(set) var value: Double?

    public init() {}

    public var isScrubbing: Bool { value != nil }

    /// The value to display while a draft is active, otherwise the playback
    /// position passed by the caller.
    public func displayedValue(playbackPosition: Double) -> Double {
        value ?? playbackPosition
    }

    public mutating func begin(at currentValue: Double) {
        if value == nil {
            value = currentValue.isFinite ? currentValue : 0
        }
    }

    public mutating func update(_ newValue: Double) {
        guard newValue.isFinite else { return }
        value = newValue
    }

    /// Ends editing and returns the seek target. An edit that never reported a
    /// value falls back to the current playback position.
    public mutating func end(at currentValue: Double) -> Double {
        let target = value ?? (currentValue.isFinite ? currentValue : 0)
        value = nil
        return target
    }

    public mutating func reset() {
        value = nil
    }

    /// Resolves the draft at edit start from an optional binding value.
    public static func beginning(current: Double, existing: Double?) -> Double {
        var scrub = PlayerTimelineScrub()
        if let existing { scrub.update(existing) }
        scrub.begin(at: current)
        return scrub.value ?? current
    }

    /// Resolves the committed seek target from an optional binding value.
    public static func ending(existing: Double?, current: Double) -> Double {
        var scrub = PlayerTimelineScrub()
        if let existing { scrub.update(existing) }
        return scrub.end(at: current)
    }
}
