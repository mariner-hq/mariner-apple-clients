import Foundation

extension AppStrings {
    public func preferenceSectionTitle(_ section: String) -> String {
        switch section {
        case "interface": preferences.sectionInterface
        case "playback": preferences.sectionPlayback
        case "subtitles": preferences.sectionSubtitles
        case "accessibility": preferences.sectionAccessibility
        case "discovery": preferences.sectionDiscovery
        default: section.capitalized
        }
    }

    public func preferenceKeyLabel(_ key: String) -> String {
        switch key {
        case "interface.language": preferences.language
        case "playback.autoplay_next": preferences.autoplayNext
        case "playback.next_up_wait": preferences.nextUpWait
        case "playback.on_finish": preferences.onFinish
        case "playback.resume_behaviour": preferences.resumeBehaviour
        case "playback.default_volume": preferences.defaultVolume
        case "subtitles.default_mode": preferences.subtitleDefaultMode
        case "subtitles.preferred_language": preferences.preferredSubtitleLanguage
        case "subtitles.prefer_forced": preferences.preferForced
        case "home.ordering": preferences.homeOrdering
        default: key.split(separator: ".").last.map { String($0).replacingOccurrences(of: "_", with: " ").capitalized } ?? key
        }
    }

    public func preferenceOptionLabel(key: String, option: String) -> String {
        switch (key, option) {
        case ("playback.on_finish", "stay"): preferences.onFinishStay
        case ("playback.on_finish", "home"): preferences.onFinishHome
        case ("playback.on_finish", "details"): preferences.onFinishDetails
        case ("playback.resume_behaviour", "ask"): preferences.resumeAsk
        case ("playback.resume_behaviour", "resume"): preferences.resumeResume
        case ("playback.resume_behaviour", "restart"): preferences.resumeRestart
        case ("subtitles.default_mode", "off"): preferences.subtitleOff
        case ("subtitles.default_mode", "always"): preferences.subtitleAlways
        case ("subtitles.default_mode", "foreign_audio"): preferences.subtitleForeignAudio
        case ("home.ordering", "smart"): preferences.orderingSmart
        case ("home.ordering", "recent"): preferences.orderingRecent
        default: option.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
