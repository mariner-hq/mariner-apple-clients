import Foundation

/// One audible option AVFoundation actually exposes for the installed
/// `AVPlayerItem`. Identity comes from `AVMediaSelectionOption.propertyList()`,
/// never a technical track index, so menu actions stay tied to the option the
/// system loaded for this item.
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

/// Result of asking the player to apply an option. `.notApplied` carries the
/// snapshot read back from `currentMediaSelection`, so callers never display a
/// requested option as effective when AVFoundation reports another one.
public enum PlaybackAudioApplyOutcome: Sendable, Equatable {
    case applied(PlaybackAudioSelection)
    case notApplied(PlaybackAudioSelection)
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
    static func audioOptionPresentation(
        _ option: PlaybackAudioOption,
        locale: Locale
    ) -> PlaybackAudioOptionPresentation {
        let appLocale = LocaleResolver.matchLocale(locale.identifier) ?? .en
        let strings = AppStrings.forLocale(appLocale)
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
