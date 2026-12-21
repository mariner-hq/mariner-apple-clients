import Foundation
import MarinerKit

/// Locale-aware metadata formatting shared by macOS library screens.
enum MacMediaFormatting {
    /// Joins metadata fields with the app separator while isolating each
    /// field in right-to-left locales so Latin ratings or durations keep
    /// their reading order beside Arabic or Hebrew values.
    static func metadataLine(_ fields: [String], locale: Locale) -> String {
        guard locale.language.characterDirection == .rightToLeft, fields.count > 1 else {
            return fields.joined(separator: " · ")
        }
        return "\u{200F}" + fields.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " · ")
    }
}
