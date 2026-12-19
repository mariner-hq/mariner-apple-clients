import Foundation

/// Effective playback-related profile preferences, derived from the registry
/// snapshot returned by `GET /api/v1/me/preferences`.
public struct PlaybackPreferences: Sendable, Equatable {
    public var autoplayNext: Bool
    public var nextUpWait: Int
    public var onFinish: String
    public var resumeBehaviour: String
    public var defaultVolume: Int
    public var subtitleDefaultMode: String
    public var preferredSubtitleLanguage: String
    public var preferForced: Bool
    public var homeOrdering: String

    public init(
        autoplayNext: Bool = true,
        nextUpWait: Int = 10,
        onFinish: String = "stay",
        resumeBehaviour: String = "ask",
        defaultVolume: Int = 70,
        subtitleDefaultMode: String = "always",
        preferredSubtitleLanguage: String = "",
        preferForced: Bool = false,
        homeOrdering: String = "smart"
    ) {
        self.autoplayNext = autoplayNext
        self.nextUpWait = nextUpWait
        self.onFinish = onFinish
        self.resumeBehaviour = resumeBehaviour
        self.defaultVolume = defaultVolume
        self.subtitleDefaultMode = subtitleDefaultMode
        self.preferredSubtitleLanguage = preferredSubtitleLanguage
        self.preferForced = preferForced
        self.homeOrdering = homeOrdering
    }

    public init(response: PreferencesResponse) {
        self.init()
        for pref in response.preferences {
            switch pref.key {
            case "playback.autoplay_next":
                if let value = pref.boolValue { autoplayNext = value }
            case "playback.next_up_wait":
                if let value = pref.intValue { nextUpWait = value }
            case "playback.on_finish":
                if let value = pref.stringValue { onFinish = value }
            case "playback.resume_behaviour":
                if let value = pref.stringValue { resumeBehaviour = value }
            case "playback.default_volume":
                if let value = pref.intValue { defaultVolume = value }
            case "subtitles.default_mode":
                if let value = pref.stringValue { subtitleDefaultMode = value }
            case "subtitles.preferred_language":
                if let value = pref.stringValue { preferredSubtitleLanguage = value }
            case "subtitles.prefer_forced":
                if let value = pref.boolValue { preferForced = value }
            case "home.ordering":
                if let value = pref.stringValue, !value.isEmpty { homeOrdering = value }
            default:
                break
            }
        }
        // Mirror the WebUI player preference reader: clamp numeric bounds and
        // normalize unknown one-of values so malformed or newer values keep the
        // documented defaults rather than changing playback behavior.
        defaultVolume = min(100, max(0, defaultVolume))
        nextUpWait = min(30, max(0, nextUpWait))
        if onFinish != "home" && onFinish != "details" {
            onFinish = "stay"
        }
        if resumeBehaviour != "resume" && resumeBehaviour != "restart" {
            resumeBehaviour = "ask"
        }
        if subtitleDefaultMode != "off" && subtitleDefaultMode != "foreign_audio" {
            subtitleDefaultMode = "always"
        }
    }
}
