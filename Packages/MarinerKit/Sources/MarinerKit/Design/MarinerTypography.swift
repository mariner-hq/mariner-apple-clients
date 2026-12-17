import SwiftUI

/// Semantic type ramp shared by Apple clients. Every text style uses a system
/// Dynamic Type text style so accessibility text sizes scale automatically.
public enum MarinerTypography {
    public static let hero = Font.system(.largeTitle, design: .default, weight: .bold)
    public static let screenTitle = Font.system(.title, design: .default, weight: .bold)
    public static let itemTitle = Font.system(.title2, design: .default, weight: .bold)
    public static let itemTitleSemibold = Font.system(.title2, design: .default, weight: .semibold)
    public static let sectionTitle = Font.system(.title3, design: .default, weight: .semibold)
    public static let heading = Font.system(.headline, design: .default, weight: .semibold)
    public static let headingRegular = Font.system(.headline, design: .default, weight: .regular)
    public static let body = Font.system(.body, design: .default, weight: .regular)
    public static let bodySemibold = Font.system(.body, design: .default, weight: .semibold)
    public static let bodyMedium = Font.system(.body, design: .default, weight: .medium)
    public static let subheadline = Font.system(.subheadline, design: .default, weight: .regular)
    public static let subheadlineSemibold = Font.system(.subheadline, design: .default, weight: .semibold)
    public static let footnote = Font.system(.footnote, design: .default, weight: .regular)
    public static let footnoteSemibold = Font.system(.footnote, design: .default, weight: .semibold)
    public static let caption = Font.system(.caption, design: .default, weight: .regular)
    public static let captionSemibold = Font.system(.caption, design: .default, weight: .semibold)
    public static let caption2 = Font.system(.caption2, design: .default, weight: .regular)
    public static let clock = Font.system(.title, design: .rounded, weight: .bold)
    public static let iconHero = Font.system(.largeTitle, design: .default, weight: .regular)
    public static let iconTitle = Font.system(.title, design: .default, weight: .semibold)
    public static let iconTitleRegular = Font.system(.title, design: .default, weight: .regular)
    public static let iconTitle2 = Font.system(.title2, design: .default, weight: .semibold)
    public static let iconTitle2Regular = Font.system(.title2, design: .default, weight: .regular)
    public static let iconHeadline = Font.system(.headline, design: .default, weight: .semibold)
    public static let iconBody = Font.system(.body, design: .default, weight: .medium)
}
