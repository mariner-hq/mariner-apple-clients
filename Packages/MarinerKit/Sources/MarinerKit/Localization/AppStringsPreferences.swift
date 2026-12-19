import Foundation

extension AppStrings {
    /// Localized section heading for a registry section; unknown sections keep
    /// their raw server token so new server groups are never hidden.
    public func preferenceSectionTitle(_ section: String) -> String {
        switch section {
        case "interface": preferences.sectionInterface
        case "playback": preferences.sectionPlayback
        case "subtitles": preferences.sectionSubtitles
        case "accessibility": preferences.sectionAccessibility
        case "discovery": preferences.sectionDiscovery
        default: section
        }
    }

    /// Localized label for a preference key; unknown keys render their raw key.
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
        default: key
        }
    }

    /// Optional helper copy for a known preference key.
    public func preferenceHint(_ key: String) -> String? {
        switch key {
        case "interface.language": preferences.hintLanguage
        case "playback.autoplay_next": preferences.hintAutoplayNext
        case "playback.next_up_wait": preferences.hintNextUpWait
        case "playback.resume_behaviour": preferences.hintResumeBehaviour
        case "playback.default_volume": preferences.hintDefaultVolume
        case "playback.on_finish": preferences.hintOnFinish
        case "subtitles.default_mode": preferences.hintSubtitleDefaultMode
        case "subtitles.preferred_language": preferences.hintPreferredSubtitleLanguage
        case "subtitles.prefer_forced": preferences.hintPreferForced
        case "home.ordering": preferences.hintHomeOrdering
        default: nil
        }
    }

    /// Localized label for a `oneof` token; unknown tokens stay raw.
    public func preferenceOptionLabel(key: String, option: String) -> String {
        switch option {
        case "stay": preferences.onFinishStay
        case "home": preferences.onFinishHome
        case "details": preferences.onFinishDetails
        case "ask": preferences.resumeAsk
        case "resume": preferences.resumeResume
        case "restart": preferences.resumeRestart
        case "off": preferences.subtitleOff
        case "always": preferences.subtitleAlways
        case "foreign_audio": preferences.subtitleForeignAudio
        case "smart": preferences.orderingSmart
        case "recent": preferences.orderingRecent
        default: option
        }
    }

    /// Where a preference's effective value came from.
    public func preferenceSourceLabel(_ source: String) -> String {
        source == "profile" ? preferences.sourceProfile : preferences.sourceDefault
    }

    /// Label for a preference language code, including the "no preference"
    /// option and raw fallback for codes outside the bundled list.
    public func preferenceLanguageLabel(_ code: String) -> String {
        switch code.lowercased() {
        case "": preferences.languageNone
        case "en": preferences.languageEn
        case "es": preferences.languageEs
        case "fr": preferences.languageFr
        case "de": preferences.languageDe
        case "it": preferences.languageIt
        case "pt": preferences.languagePt
        case "nl": preferences.languageNl
        case "pl": preferences.languagePl
        case "sv": preferences.languageSv
        case "ru": preferences.languageRu
        case "ar": preferences.languageAr
        case "hi": preferences.languageHi
        case "ja": preferences.languageJa
        case "ko": preferences.languageKo
        case "zh": preferences.languageZh
        default: code
        }
    }

    /// Language codes offered by language preferences other than the
    /// interface language, mirroring the Web preference registry.
    public static let preferenceLanguageCodes: [String] = [
        "en", "es", "fr", "de", "it", "pt", "nl", "pl", "sv", "ru", "ar", "hi", "ja", "ko", "zh",
    ]

    /// Accessible label for a built-in avatar key, the initials fallback, or
    /// an unknown key's fallback label.
    public func avatarLabel(for key: String?) -> String {
        guard let key = AvatarCatalog.normalizedKey(key) else {
            return account.avatarInitials
        }
        if let index = AvatarCatalog.portraitKeys.firstIndex(of: key) {
            return index == 0 ? account.avatarPortraitNour : account.avatarPortraitZaina
        }
        if let index = AvatarCatalog.crewKeys.firstIndex(of: key) {
            return String(format: account.avatarOptionFormat, index + 1)
        }
        return account.avatarInitials
    }
}
