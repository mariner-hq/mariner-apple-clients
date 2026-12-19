import Foundation

/// Compatibility language for non-view callers, including API errors.
public enum AppLanguage {
    private static let storage = RuntimeSnapshot(AppLocale.en)

    public static var locale: AppLocale { storage.value }
    public static var strings: AppStrings { .forLocale(locale) }
    public static var direction: LocaleDirection { locale.direction }

    public static func apply(_ locale: AppLocale) {
        storage.value = locale
    }
}

/// Compatibility shorthand for code outside a view hierarchy.
public var strings: AppStrings { AppLanguage.strings }
