import AppKit

/// Transport actions reachable from the keyboard while the player is open.
enum MacPlayerShortcut: Equatable, Sendable {
    case togglePlayback
    case seekBackward(seconds: Double)
    case seekForward(seconds: Double)
    case volumeUp
    case volumeDown
    case toggleMute
    case togglePictureInPicture
    case skipMarker
    case toggleFullScreen
    case close

    func isAvailable(in phase: MacPlayerModel.Phase) -> Bool {
        switch self {
        case .close, .toggleFullScreen: true
        case .togglePlayback, .seekBackward, .seekForward, .volumeUp, .volumeDown,
             .toggleMute, .togglePictureInPicture, .skipMarker: phase == .ready
        }
    }
}

/// Pure macOS key mapping for player shortcuts. Modified keys other than Shift
/// are left to AppKit and the system menu so commands such as close window,
/// enter full screen and standard editing shortcuts keep working.
enum MacPlayerKeyboardMap {
    static let seekStepSeconds: Double = 10
    static let volumeStepPercent: Double = 5

    static func action(
        keyCode: UInt16,
        characters: String?,
        modifiers: NSEvent.ModifierFlags
    ) -> MacPlayerShortcut? {
        let reserved: NSEvent.ModifierFlags = [.command, .control, .option]
        guard modifiers.intersection(reserved).isEmpty else { return nil }
        switch keyCode {
        case 53:
            return .close
        case 49:
            return .togglePlayback
        case 123:
            return .seekBackward(seconds: seekStepSeconds)
        case 124:
            return .seekForward(seconds: seekStepSeconds)
        case 126:
            return .volumeUp
        case 125:
            return .volumeDown
        default:
            break
        }
        switch characters?.lowercased() {
        case "k":
            return .togglePlayback
        case "m":
            return .toggleMute
        case "f":
            return .toggleFullScreen
        case "p":
            return .togglePictureInPicture
        case "s":
            return .skipMarker
        default:
            return nil
        }
    }
}
