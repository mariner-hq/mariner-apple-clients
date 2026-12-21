import SwiftUI

/// Transport and local-volume actions reachable from an iPad hardware keyboard
/// while the party live player is focused. Fullscreen is substituted by the
/// full-bleed presentation and remapping/next-up remain solo-only.
enum PartyPlayerShortcut: Equatable, Sendable {
    case togglePlayback
    case seekBackward(seconds: Double)
    case seekForward(seconds: Double)
    case volumeUp
    case volumeDown
    case toggleMute
    case skipMarker
    case togglePictureInPicture
}

/// Pure key mapping shared by the party player view and tests. Modified keys
/// (Command, Control, Option) stay with the system.
enum PartyPlayerKeyboardMap {
    static let seekStepSeconds: Double = 10
    static let volumeStepPercent: Double = 5

    static func shortcut(
        for key: KeyEquivalent,
        characters: String,
        modifiers: EventModifiers
    ) -> PartyPlayerShortcut? {
        let reserved: EventModifiers = [.command, .control, .option]
        guard modifiers.intersection(reserved).isEmpty else { return nil }
        switch key {
        case .space:
            return .togglePlayback
        case .leftArrow:
            return .seekBackward(seconds: seekStepSeconds)
        case .rightArrow:
            return .seekForward(seconds: seekStepSeconds)
        case .upArrow:
            return .volumeUp
        case .downArrow:
            return .volumeDown
        default:
            break
        }
        switch characters.lowercased() {
        case "k":
            return .togglePlayback
        case "m":
            return .toggleMute
        case "s":
            return .skipMarker
        case "p":
            return .togglePictureInPicture
        default:
            return nil
        }
    }
}
