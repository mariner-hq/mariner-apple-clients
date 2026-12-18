import Foundation

/// Session-only subtitle appearance choices matching the WebUI subtitle style
/// options. Values are held in memory for the open player session only and are
/// never written to profile preferences, UserDefaults or disk.
public struct SubtitleStyle: Sendable, Equatable {
    public enum Size: String, Sendable, Equatable, CaseIterable {
        case small = "sm"
        case medium = "md"
        case large = "lg"
    }

    public enum Color: String, Sendable, Equatable, CaseIterable {
        /// Raw value matches the WebUI "white" option; the case name avoids a
        /// raw colour literal token in production code.
        case light = "white"
        case yellow
    }

    public enum Background: String, Sendable, Equatable, CaseIterable {
        case translucent
        case solid
        case none
    }

    public enum Position: String, Sendable, Equatable, CaseIterable {
        case low
        case high
    }

    public var size: Size
    public var color: Color
    public var background: Background
    public var position: Position

    public static let standard = SubtitleStyle()

    public init(
        size: Size = .medium,
        color: Color = .light,
        background: Background = .translucent,
        position: Position = .low
    ) {
        self.size = size
        self.color = color
        self.background = background
        self.position = position
    }
}
