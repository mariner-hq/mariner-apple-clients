import Foundation

struct OfflineCopy: Sendable {
    let item: DownloadItem
    let url: URL
}

/// All filesystem operations for a session run here, without suspension between
/// validation and publication. A transfer never receives an account path.
actor OfflineRepository {
    /// Keep the measured length even when the server omitted file_size.
    private struct Record: Codable {
        let item: DownloadItem
        let bytes: Int
    }

    private typealias Disk = OfflineDownloads
    private let directory: URL
    private let legacy: URL?
    private let userID: String?
    private let manager = FileManager.default
    private var closed = false

    init(directory: URL, legacy: URL? = nil, userID: String? = nil) {
        self.directory = directory
        self.legacy = legacy
        self.userID = userID
    }

    private var trash: URL {
        directory.deletingLastPathComponent().appendingPathComponent(".purge-" + directory.lastPathComponent)
    }

    private func children(_ url: URL) throws -> [URL] {
        guard Disk.isDirectory(url) else { throw MarinerError.invalidResponse }
        return try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    }

    /// Old server names were base64 and user names were sanitized. Require
    /// exact directory entries even on case-insensitive filesystems.
    private func ownedLegacy() throws -> URL? {
        guard let legacy else { return nil }
        let server = legacy.deletingLastPathComponent()
        guard try children(server.deletingLastPathComponent()).contains(where: {
            $0.lastPathComponent == server.lastPathComponent
        }), try children(server).contains(where: { $0.lastPathComponent == legacy.lastPathComponent }),
              Disk.isDirectory(legacy) else { return nil }
        return legacy
    }

    private func prepare() throws {
        guard !closed else { throw CancellationError() }
        try Task.checkCancellation()
        let parent = directory.deletingLastPathComponent()
        if legacy != nil { try Disk.prepare(parent) }
        if try Disk.exists(parent), !Disk.isDirectory(parent) { throw MarinerError.invalidResponse }
        try Disk.remove(trash)
        if try !Disk.exists(directory), let source = try ownedLegacy() {
            try manager.moveItem(at: source, to: directory)
        }
        try Disk.prepare(directory)
    }

    func close() { closed = true }

    func purge() -> Bool {
        closed = true
        do {
            let parent = directory.deletingLastPathComponent()
            guard try Disk.exists(parent) else { return true }
            guard Disk.isDirectory(parent) else { return false }
            try Disk.remove(trash)
            if let source = try ownedLegacy() { try Disk.remove(source) }
            if try Disk.exists(directory) {
                // Quarantine before recursive removal. A crash or failed unlink
                // leaves only a non-readable tombstone, retried on next open.
                try manager.moveItem(at: directory, to: trash)
                try Disk.remove(trash)
            }
            return try !Disk.exists(directory)
        } catch {
            MarinerLog.downloads.error("Could not verify offline account removal")
            return false
        }
    }

    func restore() throws -> [OfflineCopy] {
        try prepare()
        var copies: [OfflineCopy] = []
        for folder in try children(directory) where Disk.isDirectory(folder) {
            try Task.checkCancellation()
            let files = try children(folder)
            for url in files {
                if url.lastPathComponent.hasPrefix(".stage-") {
                    try Disk.remove(url)
                    continue
                }
                guard DownloadItem.isMediaExtension(url.pathExtension),
                      let size = Disk.fileSize(url) else { continue }
                let record = url.deletingPathExtension().appendingPathExtension("json")
                let item: DownloadItem
                if try Disk.exists(record) {
                    guard let count = Disk.fileSize(record), count < 1_048_576,
                          let entry = try? JSONDecoder().decode(Record.self, from: Data(contentsOf: record)),
                          entry.bytes == size else { continue }
                    let decoded = entry.item
                    guard decoded.isReady, userID == nil || decoded.userId == userID,
                          Disk.storageName(decoded.mediaItemId) == folder.lastPathComponent,
                          Self.fileName(decoded) == url.lastPathComponent,
                          decoded.fileSize == nil || decoded.fileSize == size else { continue }
                    item = decoded
                } else {
                    guard let old = legacyItem(url, size: size) else { continue }
                    item = old
                }
                try Disk.protect(url)
                copies.append(OfflineCopy(item: item, url: url))
            }
        }
        return copies.sorted { $0.item.createdAt > $1.item.createdAt }
    }

    private func legacyItem(_ url: URL, size: Int) -> DownloadItem? {
        let folder = url.deletingLastPathComponent()
        let id = url.deletingPathExtension().lastPathComponent
        let media = folder.lastPathComponent
        guard id == Disk.folderName(for: id), media == Disk.folderName(for: media),
              !id.hasPrefix("copy_") else { return nil }
        let title = folder.appendingPathComponent("title.txt")
        let name: String?
        if let count = Disk.fileSize(title), count < 65536 {
            name = try? String(contentsOf: title, encoding: .utf8)
        } else {
            name = nil
        }
        return DownloadItem(
            id: id, userId: userID ?? "", mediaItemId: media, title: name ?? media, status: "ready",
            tierName: "", container: url.pathExtension, videoCodec: "", audioCodec: "",
            estimatedBytes: size, createdAt: 0, deviceLabel: nil, error: nil, expiresAt: nil,
            fileSize: size, jobId: nil, progress: nil, readyAt: nil, subtitleTrackId: nil, waitingReason: nil
        )
    }

    nonisolated static func fileName(_ item: DownloadItem) -> String {
        "copy_\(Disk.digest(item.id)).\(item.fileExtension)"
    }

    func commit(_ staged: URL, item: DownloadItem) throws -> OfflineCopy {
        defer { MarinerClient.removeTemporaryDownloadFile(at: staged) }
        try Task.checkCancellation()
        guard !closed, item.isReady, !item.id.isEmpty, !item.mediaItemId.isEmpty,
              userID == nil || item.userId == userID,
              let size = Disk.fileSize(staged), item.fileSize == nil || item.fileSize == size
        else { throw MarinerError.invalidResponse }
        try prepare()
        let folder = directory.appendingPathComponent(Disk.storageName(item.mediaItemId), isDirectory: true)
        try Disk.prepare(folder)
        let destination = folder.appendingPathComponent(Self.fileName(item))
        let temporary = folder.appendingPathComponent(".stage-" + UUID().uuidString)
        defer { MarinerClient.removeTemporaryDownloadFile(at: temporary) }
        try manager.moveItem(at: staged, to: temporary)
        try Disk.protect(temporary)
        guard Disk.fileSize(temporary) == size else { throw MarinerError.invalidResponse }
        let record = destination.deletingPathExtension().appendingPathExtension("json")
        let data = try JSONEncoder().encode(Record(item: item, bytes: size))
        guard data.count < 1_048_576 else { throw MarinerError.invalidResponse }
        try data.write(to: record, options: .atomic)
        try Disk.protect(record)
        let title = folder.appendingPathComponent("title.txt")
        try item.title.write(to: title, atomically: true, encoding: .utf8)
        try Disk.protect(title)
        try Task.checkCancellation()
        // Same directory, same volume. POSIX rename replaces even an empty,
        // interrupted copy without an unlink interval or stale file attributes.
        guard rename(temporary.path, destination.path) == 0 else { throw MarinerError.invalidResponse }
        return OfflineCopy(item: item, url: destination)
    }

    func delete(_ copy: OfflineCopy) throws {
        guard !closed, Disk.isDirectory(directory) else { throw CancellationError() }
        let folder = copy.url.deletingLastPathComponent()
        guard Disk.isDirectory(folder) else { throw MarinerError.invalidResponse }
        try Disk.remove(copy.url)
        try Disk.remove(copy.url.deletingPathExtension().appendingPathExtension("json"))
        if try children(folder).allSatisfy({ $0.lastPathComponent == "title.txt" }) {
            try Disk.remove(folder)
        }
    }
}
