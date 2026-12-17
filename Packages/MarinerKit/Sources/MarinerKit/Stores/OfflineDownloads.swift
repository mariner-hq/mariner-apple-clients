import CryptoKit
import Foundation

/// Local storage layout for downloaded copies. Copies are partitioned by
/// server and user, constrained to safe path components, protected when the
/// device is locked, and excluded from iCloud backup.
public enum OfflineDownloads {
    public static func directory() -> URL {
        let directory = root
        secureDirectory(directory)
        return directory
    }

    static var root: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Mariner", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
    }

    /// Compatibility entry point for callers that need a prepared directory.
    public static func accountDirectory(
        serverURL: URL,
        userID: String,
        in base: URL? = nil
    ) -> URL {
        let root = base ?? directory()
        let directory = accountPath(serverURL: serverURL, userID: userID, in: root)
        secureDirectory(directory)
        return directory
    }

    static func accountPath(serverURL: URL, userID: String, in root: URL) -> URL {
        root.appendingPathComponent("v2-\(digest(serverURL.absoluteString))-\(digest(userID))", isDirectory: true)
    }

    static func legacyPath(serverURL: URL, userID: String, in root: URL) -> URL? {
        // A lossy legacy name cannot establish ownership.
        guard safeComponent(userID) == userID, userID.utf8.count < 96, userID != "item",
              !userID.contains("_"),
              encodedServerComponent(serverURL).utf8.count <= 255 else { return nil }
        return root.appendingPathComponent(encodedServerComponent(serverURL), isDirectory: true)
            .appendingPathComponent(userID, isDirectory: true)
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func storageName(_ value: String) -> String {
        if value == safeComponent(value), value.utf8.count < 96,
           value.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) {
            return value
        }
        return "id_" + digest(value)
    }

    /// Keeps only path-safe characters and rejects traversal names.
    public static func folderName(for raw: String) -> String {
        safeComponent(raw)
    }

    public static func itemDirectory(for itemId: String, in root: URL) -> URL {
        let directory = root.appendingPathComponent(storageName(itemId), isDirectory: true)
        secureDirectory(directory)
        return directory
    }

    public static func localFileURL(forItemId itemId: String, in root: URL = directory()) -> URL? {
        let itemDirectory = root.appendingPathComponent(storageName(itemId), isDirectory: true)
        guard isDirectory(root), isDirectory(itemDirectory) else { return nil }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: itemDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return contents
            .filter { DownloadItem.isMediaExtension($0.pathExtension) && fileSize($0) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first
    }

    public static func localTitle(forItemId itemId: String, in root: URL = directory()) -> String? {
        let folder = root.appendingPathComponent(storageName(itemId), isDirectory: true)
        let file = folder.appendingPathComponent("title.txt")
        guard isDirectory(root), isDirectory(folder), let size = fileSize(file), size < 65536 else { return nil }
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
        let directory = root.appendingPathComponent(storageName(itemId), isDirectory: true)
        guard isDirectory(root) else { return }
        removeDirectory(directory)
    }

    public static func removeDirectory(_ directory: URL) {
        do { try remove(directory) } catch { MarinerLog.downloads.error("Offline removal failed") }
    }

    /// Applies locked-device data protection and iCloud backup exclusion.
    public static func secureDirectory(_ url: URL) {
        do {
            try prepare(url)
        } catch {
            MarinerLog.downloads.error("Creating downloads directory failed")
        }
    }

    public static func secureFile(_ url: URL) {
        do { try protect(url) } catch { MarinerLog.downloads.error("Offline protection failed") }
    }

    static func isDirectory(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeDirectory
    }

    static func fileSize(_ url: URL) -> Int? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? Int, size > 0 else { return nil }
        return size
    }

    static func exists(_ url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch CocoaError.fileReadNoSuchFile { return false }
    }

    static func remove(_ url: URL) throws {
        if try exists(url) { try FileManager.default.removeItem(at: url) }
        guard try !exists(url) else { throw MarinerError.invalidResponse }
    }

    static func prepare(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        guard isDirectory(url) else { throw MarinerError.invalidResponse }
        try protect(url)
    }

    static func protect(_ url: URL) throws {
        #if os(iOS) || os(tvOS) || os(watchOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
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
