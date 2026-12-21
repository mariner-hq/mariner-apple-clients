import SwiftUI

/// Transport, local-volume, skip-marker, Picture in Picture and close actions
/// reachable from an iPad hardware keyboard while a solo or party player is
/// focused. Full screen is the player's full-bleed presentation; `F` is
/// recognized as `toggleFullScreen` so the shared map stays honest, and the
/// iOS views intentionally ignore it instead of faking a fullscreen mode.
enum PlayerShortcut: Equatable, Sendable {
    case togglePlayback
    case seekBackward(seconds: Double)
    case seekForward(seconds: Double)
    case volumeUp
    case volumeDown
    case toggleMute
    case skipMarker
    case togglePictureInPicture
    case toggleFullScreen
    case close
}

/// Pure key map shared by solo `PlayerView` and `PartyLivePlayerView`.
/// Modified keys (Command, Control, Option) stay with the system; Shift is
/// allowed so uppercase letter shortcuts behave like their lowercase keys.
enum PlayerKeyboardMap {
    static let seekStepSeconds: Double = 10
    static let volumeStepPercent: Double = 5

    struct Context: Equatable, Sendable {
        var isReady: Bool
        var isLeaving: Bool
        var hasModalPresentation: Bool
        var hasActiveSkipMarker: Bool
        var isPictureInPictureSupported: Bool

        init(
            isReady: Bool,
            isLeaving: Bool = false,
            hasModalPresentation: Bool = false,
            hasActiveSkipMarker: Bool = false,
            isPictureInPictureSupported: Bool = false
        ) {
            self.isReady = isReady
            self.isLeaving = isLeaving
            self.hasModalPresentation = hasModalPresentation
            self.hasActiveSkipMarker = hasActiveSkipMarker
            self.isPictureInPictureSupported = isPictureInPictureSupported
        }
    }

    static func shortcut(
        for key: KeyEquivalent,
        characters: String,
        modifiers: EventModifiers
    ) -> PlayerShortcut? {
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
        case .escape:
            return .close
        default:
            break
        }
        switch characters.lowercased() {
        case "k":
            return .togglePlayback
        case "m":
            return .toggleMute
        case "f":
            return .toggleFullScreen
        case "s":
            return .skipMarker
        case "p":
            return .togglePictureInPicture
        default:
            return nil
        }
    }

    /// Applies player lifecycle, modal, leave, skip-marker and PiP guards to
    /// the pure key map. Chat focus and settings sheets present a modal and
    /// therefore never receive player transport shortcuts.
    static func guardedShortcut(
        for key: KeyEquivalent,
        characters: String,
        modifiers: EventModifiers,
        context: Context
    ) -> PlayerShortcut? {
        guard context.isReady, !context.isLeaving, !context.hasModalPresentation,
              let shortcut = shortcut(for: key, characters: characters, modifiers: modifiers)
        else { return nil }
        switch shortcut {
        case .skipMarker:
            return context.hasActiveSkipMarker ? shortcut : nil
        case .togglePictureInPicture:
            return context.isPictureInPictureSupported ? shortcut : nil
        case .togglePlayback, .seekBackward, .seekForward, .volumeUp, .volumeDown,
             .toggleMute, .toggleFullScreen, .close:
            return shortcut
        }
    }
}
