import Foundation

/// Shared auto-hide state for solo and party player chrome. The view owns the
/// four-second timer task keyed by `hideTaskToken(canAutoHide:)`; this value
/// type owns the pure visibility, interaction-reset and guard rules so both
/// players behave identically and the logic is testable without SwiftUI.
struct PlayerChromeVisibility: Equatable, Sendable {
    struct Context: Equatable, Sendable {
        var isReady: Bool
        var isPlaying: Bool
        var isBuffering: Bool
        var isScrubbing: Bool
        var presentsSettings: Bool
        var presentsChat: Bool
        var confirmsLeave: Bool
        var isLeaving: Bool
        var presentsVolumePopover: Bool
        var voiceOverEnabled: Bool
        var switchControlEnabled: Bool

        init(
            isReady: Bool,
            isPlaying: Bool,
            isBuffering: Bool = false,
            isScrubbing: Bool = false,
            presentsSettings: Bool = false,
            presentsChat: Bool = false,
            confirmsLeave: Bool = false,
            isLeaving: Bool = false,
            presentsVolumePopover: Bool = false,
            voiceOverEnabled: Bool = false,
            switchControlEnabled: Bool = false
        ) {
            self.isReady = isReady
            self.isPlaying = isPlaying
            self.isBuffering = isBuffering
            self.isScrubbing = isScrubbing
            self.presentsSettings = presentsSettings
            self.presentsChat = presentsChat
            self.confirmsLeave = confirmsLeave
            self.isLeaving = isLeaving
            self.presentsVolumePopover = presentsVolumePopover
            self.voiceOverEnabled = voiceOverEnabled
            self.switchControlEnabled = switchControlEnabled
        }

        /// Chrome only auto-hides while active playback is running and no
        /// pause, buffer, scrub, settings, chat, leave or accessibility state
        /// needs the controls to stay available.
        var allowsAutoHide: Bool {
            isReady && isPlaying && !isBuffering && !isScrubbing &&
                !presentsSettings && !presentsChat && !confirmsLeave && !isLeaving &&
                !presentsVolumePopover && !voiceOverEnabled && !switchControlEnabled
        }
    }

    static let autoHideDelay: Duration = .seconds(4)

    private(set) var isHidden = false
    private(set) var interaction = 0

    /// Any control, slider, background tap or hardware shortcut resets the
    /// countdown by changing this token and keeps the chrome visible.
    mutating func noteInteraction() {
        interaction &+= 1
        isHidden = false
    }

    /// A background tap toggles chrome only when auto-hide is allowed; in
    /// paused, buffering or modal states it keeps the controls visible.
    mutating func toggleByBackgroundTap(canAutoHide: Bool) {
        guard canAutoHide else {
            isHidden = false
            return
        }
        isHidden.toggle()
    }

    /// State changes that need persistent chrome immediately show it again.
    mutating func sync(canAutoHide: Bool) {
        if !canAutoHide {
            isHidden = false
        }
    }

    mutating func hideAfterDelay(canAutoHide: Bool) {
        guard canAutoHide else {
            isHidden = false
            return
        }
        isHidden = true
    }

    /// The SwiftUI task identity for the auto-hide sleep. Nil means no timer
    /// should be running (chrome is hidden or auto-hide is disallowed); a
    /// changed interaction always produces a fresh token so every interaction
    /// restarts the full delay.
    func hideTaskToken(canAutoHide: Bool) -> Int? {
        guard canAutoHide, !isHidden else { return nil }
        return interaction
    }
}
