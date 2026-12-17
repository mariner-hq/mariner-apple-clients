import Foundation

/// Local storage layout for downloaded copies: one folder per media item
/// holding the prepared file plus a small `title.txt` for offline labels.
public enum OfflineDownloads {
    public static func directory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base
            .appendingPathComponent("Mariner", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    public static func folderName(for itemId: String) -> String {
        let safe = itemId.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return safe.isEmpty ? "item" : safe
    }

    public static func itemDirectory(for itemId: String, in root: URL) -> URL {
        root.appendingPathComponent(folderName(for: itemId), isDirectory: true)
    }

    public static func localFileURL(forItemId itemId: String, in root: URL = directory()) -> URL? {
        let itemDirectory = itemDirectory(for: itemId, in: root)
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: itemDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return contents
            .filter { $0.lastPathComponent != "title.txt" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first
    }

    public static func localTitle(forItemId itemId: String, in root: URL = directory()) -> String? {
        let file = itemDirectory(for: itemId, in: root).appendingPathComponent("title.txt")
        let raw = try? String(contentsOf: file, encoding: .utf8)
        return raw?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func writeTitle(_ title: String, forItemId itemId: String, in root: URL) {
        let directory = itemDirectory(for: itemId, in: root)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("title.txt")
        try? title.write(to: file, atomically: true, encoding: .utf8)
    }

    public static func removeLocalCopy(forItemId itemId: String, in root: URL) {
        let directory = itemDirectory(for: itemId, in: root)
        try? FileManager.default.removeItem(at: directory)
    }
}
