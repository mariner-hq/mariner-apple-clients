import MarinerKit
import SwiftUI

/// A request from a detail surface to open the prepared-copy download options
/// sheet for one item. The signed-in shell owns the sheet presentation.
struct MacDownloadRequest: Identifiable, Equatable, Sendable {
    let item: MediaItem

    var id: String { item.id }
}

/// Shared eligibility check for the macOS download callback. Music and
/// unavailable sources never open a download options sheet.
enum MacDownloadRequestPolicy {
    static func isEligible(_ item: MediaItem) -> Bool {
        ItemActionEligibility(item: item).canDownload
    }
}

/// The exact callback shape used by the macDownload environment entry. The
/// named alias keeps SwiftUI's @Entry declaration on a named handler type
/// while remaining a plain optional closure at every call site.
typealias MacDownloadAction = @MainActor @Sendable (MediaItem) -> Void

extension EnvironmentValues {
    /// Opens the download options sheet for an eligible item from detail.
    @Entry var macDownload: MacDownloadAction? = nil
}
