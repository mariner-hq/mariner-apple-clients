import Foundation

/// One audible option AVFoundation actually exposes for the installed
/// `AVPlayerItem`. Identity is an ephemeral per-load token mapped to the real
/// `AVMediaSelectionOption`, never a serialized property list or technical
/// track index.
public struct PlaybackAudioOption: Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let languageCode: String?
    public let languageTag: String?
    public let isAudioDescription: Bool
    public let isOriginal: Bool
    public let isDefault: Bool

    public init(
        id: String,
        displayName: String,
        languageCode: String? = nil,
        languageTag: String? = nil,
        isAudioDescription: Bool = false,
        isOriginal: Bool = false,
        isDefault: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.languageCode = languageCode
        self.languageTag = languageTag
        self.isAudioDescription = isAudioDescription
        self.isOriginal = isOriginal
        self.isDefault = isDefault
    }

    /// Localized language name in the requested app locale when AVFoundation
    /// supplied a usable language tag or code.
    public func localizedLanguageName(locale: Locale) -> String? {
        let identifier = languageTag?.trimmedNonEmpty ?? languageCode?.trimmedNonEmpty
        guard let identifier else { return nil }
        let target = Locale(identifier: locale.identifier)
        if let name = target.localizedString(forIdentifier: identifier)?.trimmedNonEmpty {
            return name
        }
        if let code = languageCode?.trimmedNonEmpty,
           let name = target.localizedString(forLanguageCode: code)?.trimmedNonEmpty {
            return name
        }
        return nil
    }
}

/// The audible selection state read back from the current `AVPlayerItem`.
public struct PlaybackAudioSelection: Sendable, Equatable {
    public let options: [PlaybackAudioOption]
    public let selectedOptionID: String?

    public init(
        options: [PlaybackAudioOption] = [],
        selectedOptionID: String? = nil
    ) {
        self.options = options
        if let selectedOptionID, options.contains(where: { $0.id == selectedOptionID }) {
            self.selectedOptionID = selectedOptionID
        } else {
            self.selectedOptionID = nil
        }
    }

    public static let empty = PlaybackAudioSelection()

    /// A selector is only meaningful when AVFoundation exposes more than one
    /// playable audible option. A single option keeps the control hidden.
    public var hasMeaningfulChoices: Bool {
        options.count > 1
    }

    public var selectedOption: PlaybackAudioOption? {
        guard let selectedOptionID else { return nil }
        return options.first { $0.id == selectedOptionID }
    }

    /// Lowercased primary language code of the effective option, when reliable.
    public var selectedLanguageCode: String? {
        selectedOption?.languageCode?.trimmedNonEmpty?.lowercased()
    }
}

/// Resolves the audio language used by `foreign_audio` subtitles. Once an
/// effective AVFoundation option exists, an unknown language stays unknown
/// instead of falling back to technical track zero's language.
public enum PlaybackAudioLanguage {
    public static func subtitleAudioLanguage(
        effectiveOption: PlaybackAudioOption?,
        technicalPrimary: String?
    ) -> String? {
        if let effectiveOption {
            return effectiveOption.languageCode?.trimmedNonEmpty?.lowercased()
        }
        return technicalPrimary?.trimmedNonEmpty?.lowercased()
    }
}

/// Result of asking the player to apply an option. `.pending` means AVFoundation
/// accepted the request and `mediaSelectionDidChangeNotification` will settle
/// it; `.notApplied` carries the actual effective snapshot read back after a
/// genuine failure.
public enum PlaybackAudioApplyOutcome: Sendable, Equatable {
    case applied(PlaybackAudioSelection)
    case pending(PlaybackAudioSelection)
    case notApplied(PlaybackAudioSelection)
    case unavailable
}

/// Result surfaced to the player UI. Stale menu actions are ignored; genuine
/// apply failures are observable and displayed by the settings sheet.
public enum PlaybackAudioSelectionResult: Sendable, Equatable {
    case applied
    case settling
    case failed
    case stale
    case unavailable
}

/// Stale-action context captured when the audio menu is rendered. Item,
/// source generation and option-load revision must still match when the action
/// is performed, otherwise the action belongs to an earlier item or group.
public struct PlaybackAudioState: Sendable, Equatable {
    public let itemID: String
    public let sourceGeneration: Int
    public let selectionRevision: Int

    public init(itemID: String = "", sourceGeneration: Int = 0, selectionRevision: Int = 0) {
        self.itemID = itemID
        self.sourceGeneration = sourceGeneration
        self.selectionRevision = selectionRevision
    }
}

/// Localized presentation for one audible option. The accessibility label
/// always carries the option title, language name when reliable, and metadata
/// badges such as audio description or original language.
public struct PlaybackAudioOptionPresentation: Sendable, Equatable {
    public let title: String
    public let detail: String?
    public let badges: [String]
    public let accessibilityLabel: String

    public init(title: String, detail: String?, badges: [String], accessibilityLabel: String) {
        self.title = title
        self.detail = detail
        self.badges = badges
        self.accessibilityLabel = accessibilityLabel
    }
}

public extension MediaFormatting {
    /// Presents one audible option in the active locale.
    static func audioOptionPresentation(
        _ option: PlaybackAudioOption,
        locale: Locale
    ) -> PlaybackAudioOptionPresentation {
        let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
        return baseAudioOptionPresentation(
            option,
            locale: locale,
            strings: AppStrings.forLocale(appLocale)
        )
    }

    /// Presents the full option list, disambiguating options whose visible
    /// labels and metadata collide (for example two English stereo tracks)
    /// with a localized ordinal suffix.
    static func audioOptionPresentations(
        for options: [PlaybackAudioOption],
        locale: Locale
    ) -> [String: PlaybackAudioOptionPresentation] {
        let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
        let strings = AppStrings.forLocale(appLocale)
        let bases = options.map {
            (
                option: $0,
                presentation: baseAudioOptionPresentation(
                    $0,
                    locale: locale,
                    strings: strings
                )
            )
        }
        var counts: [String: Int] = [:]
        for base in bases {
            counts[base.presentation.accessibilityLabel, default: 0] += 1
        }
        var seen: [String: Int] = [:]
        var result: [String: PlaybackAudioOptionPresentation] = [:]
        for base in bases {
            let key = base.presentation.accessibilityLabel
            guard counts[key, default: 0] > 1 else {
                result[base.option.id] = base.presentation
                continue
            }
            let ordinal = (seen[key] ?? 0) + 1
            seen[key] = ordinal
            let ordinalLabel = strings.audioOptionNumber(ordinal, locale: locale)
            let detail = base.presentation.detail.map { "\($0), \(ordinalLabel)" } ?? ordinalLabel
            result[base.option.id] = PlaybackAudioOptionPresentation(
                title: base.presentation.title,
                detail: detail,
                badges: base.presentation.badges,
                accessibilityLabel: "\(key), \(ordinalLabel)"
            )
        }
        return result
    }

    private static func baseAudioOptionPresentation(
        _ option: PlaybackAudioOption,
        locale: Locale,
        strings: AppStrings
    ) -> PlaybackAudioOptionPresentation {
        let language = option.localizedLanguageName(locale: locale)
        let title = option.displayName.trimmedNonEmpty ?? language ?? strings.player.audio

        var parts = [title]
        var detail: String?
        if let language, !title.localizedCaseInsensitiveContains(language) {
            detail = language
            parts.append(language)
        }

        var badges: [String] = []
        if option.isAudioDescription {
            badges.append(strings.player.audioDescription)
        }
        if option.isOriginal {
            badges.append(strings.player.audioOriginal)
        }
        if option.isDefault {
            badges.append(strings.player.audioDefault)
        }
        parts.append(contentsOf: badges)
        return PlaybackAudioOptionPresentation(
            title: title,
            detail: detail,
            badges: badges,
            accessibilityLabel: parts.joined(separator: ", ")
        )
    }
}
