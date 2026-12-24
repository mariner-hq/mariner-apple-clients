import Foundation
import MarinerKit

/// Pure metadata and format text for iOS Downloads rows, kept out of the view
/// so the manager stays within its file budget and formatting is reusable.
enum DownloadRowMetadata {
    static func text(
        for download: DownloadItem,
        strings: AppStrings,
        locale: Locale
    ) -> String {
        var parts: [String] = []
        if download.isOriginalLocalCopy {
            parts.append(strings.downloads.original)
        } else {
            let tier = download.tierName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tier.isEmpty { parts.append(tier.uppercased()) }
        }
        if !download.formatLabel.isEmpty { parts.append(download.formatLabel) }
        if let fileSize = download.fileSize, fileSize > 0 {
            parts.append(byteText(Int64(fileSize), locale: locale))
        } else if download.estimatedBytes > 0 {
            parts.append(
                strings.downloadEstimatedSize(
                    byteText(Int64(download.estimatedBytes), locale: locale)
                )
            )
        }
        if let device = download.deviceLabel?.trimmedNonEmpty {
            parts.append(device)
        }
        if download.isReady && !download.isOriginalLocalCopy {
            if let expiry = download.readyExpiryDate {
                let expiryText = expiry.formatted(
                    Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale)
                )
                parts.append(strings.downloadExpiresOn(expiryText))
            } else {
                parts.append(strings.downloads.noExpiry)
            }
        }
        return MediaFormatting.metadataLine(parts, locale: locale)
    }

    static func byteText(_ bytes: Int64, locale: Locale) -> String {
        bytes.formatted(.byteCount(style: .file).locale(locale))
    }

    static func percentText(_ fraction: Double, locale: Locale) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
}
