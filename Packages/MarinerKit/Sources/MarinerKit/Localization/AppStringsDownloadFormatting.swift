import Foundation

extension AppStrings {
    public func downloadSummary(saved: Int, total: Int) -> String {
        String(format: downloads.summaryFormat, saved, total)
    }

    public func downloadBytesProgress(received: String, expected: String) -> String {
        String(format: downloads.bytesProgressFormat, received, expected)
    }

    public func downloadBytesReceived(_ received: String) -> String {
        String(format: downloads.bytesReceivedFormat, received)
    }
}
