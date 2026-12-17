import Foundation

/// Local storage layout for downloaded copies. Copies are partitioned by
/// server and user, constrained to safe path components, protected when the
/// device is locked, and excluded from iCloud backup.
public enum OfflineDownloads {
    public static func directory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base
            .appendingPathComponent("Mariner", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
        secureDirectory(directory)
        return directory
    }

    /// Account-scoped folder: `Downloads/<encoded-server>/<safe-user>/`.
    public static func accountDirectory(
        serverURL: URL,
        userID: String,
        in base: URL? = nil
    ) -> URL {
        let root = base ?? directory()
        let directory = root
            .appendingPathComponent(encodedServerComponent(serverURL), isDirectory: true)
            .appendingPathComponent(safeComponent(userID), isDirectory: true)
        secureDirectory(directory)
        return directory
    }

    /// Keeps only path-safe characters and rejects traversal names.
    public static func folderName(for raw: String) -> String {
        safeComponent(raw)
    }

    public static func itemDirectory(for itemId: String, in root: URL) -> URL {
        let directory = root.appendingPathComponent(folderName(for: itemId), isDirectory: true)
        secureDirectory(directory)
        return directory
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
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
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
        let file = directory.appendingPathComponent("title.txt")
        try? title.write(to: file, atomically: true, encoding: .utf8)
        secureFile(file)
    }

    public static func removeLocalCopy(forItemId itemId: String, in root: URL) {
        let directory = root.appendingPathComponent(folderName(for: itemId), isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
    }

    public static func removeDirectory(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Applies locked-device data protection and iCloud backup exclusion.
    public static func secureDirectory(_ url: URL) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            excludeFromBackup(url)
        } catch {
            MarinerLog.downloads.error("Creating downloads directory failed")
        }
    }

    public static func secureFile(_ url: URL) {
        excludeFromBackup(url)
        #if os(iOS) || os(tvOS) || os(watchOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private static func safeComponent(_ raw: String) -> String {
        var safe = ""
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar) {
                safe.unicodeScalars.append(scalar)
            } else {
                safe.append("_")
            }
        }
        let trimmed = safe.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return "item" }
        return String(trimmed.prefix(96))
    }

    private static func encodedServerComponent(_ url: URL) -> String {
        let encoded = Data(url.absoluteString.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return "s-\(encoded)"
    }
}
