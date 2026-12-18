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

    private struct TransactionPlan: Codable {
        let destination: String
        let record: String
        let title: String
    }

    private typealias Disk = OfflineDownloads
    private let directory: URL
    private let legacy: URL?
    private let userID: String?
    private let manager = FileManager.default
    private var closed = false

    private static let transactionPrefix = ".txn-"
    private static let manifestName = "manifest.json"
    private static let preparedMarker = "prepared"
    private static let committedMarker = "committed"
    private static let rolledBackMarker = "rolledback"
    private static let mediaStagingName = "new-media"
    private static let recordStagingName = "new-record"
    private static let titleStagingName = "new-title"
    private static let backupPrefix = "backup-"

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
            try recoverTransactions(in: folder)
            let files = try children(folder)
            var validRecords = Set<String>()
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
                    guard let decoded = ownedItem(record: record, media: url, size: size, in: folder)
                    else { continue }
                    item = decoded
                    validRecords.insert(record.lastPathComponent)
                } else {
                    guard let old = legacyItem(url, size: size) else { continue }
                    item = old
                }
                try Disk.protect(url)
                copies.append(OfflineCopy(item: item, url: url))
            }
            try removeOrphanRecords(in: folder, keeping: validRecords)
        }
        return copies.sorted { $0.item.createdAt > $1.item.createdAt }
    }

    private func ownedItem(record: URL, media: URL, size: Int, in folder: URL) -> DownloadItem? {
        guard let count = Disk.fileSize(record), count < 1_048_576,
              let entry = try? JSONDecoder().decode(Record.self, from: Data(contentsOf: record)),
              entry.bytes == size else { return nil }
        let decoded = entry.item
        guard decoded.isReady, userID == nil || decoded.userId == userID,
              Disk.storageName(decoded.mediaItemId) == folder.lastPathComponent,
              Self.fileName(decoded) == media.lastPathComponent,
              decoded.fileSize == nil || decoded.fileSize == size else { return nil }
        return decoded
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
        try recoverTransactions(in: folder)
        try removeStageOrphans(in: folder)
        let destination = Self.fileName(item)
        let plan = TransactionPlan(
            destination: destination,
            record: URL(fileURLWithPath: destination).deletingPathExtension()
                .appendingPathExtension("json").lastPathComponent,
            title: "title.txt"
        )
        guard Self.isValid(plan: plan) else { throw MarinerError.invalidResponse }
        let transaction = folder.appendingPathComponent(
            Self.transactionPrefix + UUID().uuidString,
            isDirectory: true
        )
        var committed = false
        defer {
            if !committed {
                try? recoverTransaction(transaction, in: folder)
            }
        }
        try Disk.prepare(transaction)
        let manifest = try JSONEncoder().encode(plan)
        try writeProtected(manifest, to: transaction.appendingPathComponent(Self.manifestName))
        let stagedMedia = transaction.appendingPathComponent(Self.mediaStagingName)
        try manager.moveItem(at: staged, to: stagedMedia)
        try Disk.protect(stagedMedia)
        guard Disk.fileSize(stagedMedia) == size else { throw MarinerError.invalidResponse }
        let record = try JSONEncoder().encode(Record(item: item, bytes: size))
        guard record.count < 1_048_576 else { throw MarinerError.invalidResponse }
        try writeProtected(record, to: transaction.appendingPathComponent(Self.recordStagingName))
        let stagedTitle = transaction.appendingPathComponent(Self.titleStagingName)
        try item.title.write(to: stagedTitle, atomically: true, encoding: .utf8)
        try Disk.protect(stagedTitle)
        try Task.checkCancellation()
        try writeProtected(Data(), to: transaction.appendingPathComponent(Self.preparedMarker))
        do {
            try publish(plan: plan, in: folder, transaction: transaction)
            try writeProtected(Data(), to: transaction.appendingPathComponent(Self.committedMarker))
            committed = true
        } catch {
            try? recoverTransaction(transaction, in: folder)
            throw error
        }
        do {
            try finalizeCommitted(plan: plan, in: folder, transaction: transaction)
        } catch {
            MarinerLog.downloads.error("Offline replacement cleanup incomplete")
        }
        return OfflineCopy(item: item, url: folder.appendingPathComponent(destination))
    }

    func delete(_ copy: OfflineCopy) throws {
        guard !closed, Disk.isDirectory(directory) else { throw CancellationError() }
        let folder = copy.url.deletingLastPathComponent()
        guard Disk.isDirectory(folder) else { throw MarinerError.invalidResponse }
        try recoverTransactions(in: folder)
        try Disk.remove(copy.url)
        try Disk.remove(copy.url.deletingPathExtension().appendingPathExtension("json"))
        if try children(folder).allSatisfy({ $0.lastPathComponent == "title.txt" }) {
            try Disk.remove(folder)
        }
    }

    /// Replaces both media and index in one folder transaction. The previous
    /// files are moved inside the transaction before the new files are
    /// published, so an interruption before the commit marker rolls back to
    /// the exact previous copy.
    private func publish(plan: TransactionPlan, in folder: URL, transaction: URL) throws {
        let targets = [plan.destination, plan.record, plan.title]
        for name in targets {
            let url = folder.appendingPathComponent(name)
            if try Disk.exists(url), !isRegularFile(url) { throw MarinerError.invalidResponse }
        }
        for name in targets {
            let url = folder.appendingPathComponent(name)
            if try Disk.exists(url) {
                let backup = transaction.appendingPathComponent(Self.backupPrefix + name)
                try move(url, to: backup)
                try Disk.protect(backup)
            }
        }
        let moves = [
            (Self.mediaStagingName, plan.destination),
            (Self.recordStagingName, plan.record),
            (Self.titleStagingName, plan.title)
        ]
        for (staged, name) in moves {
            let from = transaction.appendingPathComponent(staged)
            let to = folder.appendingPathComponent(name)
            try move(from, to: to)
            try Disk.protect(to)
        }
    }

    private func finalizeCommitted(plan: TransactionPlan, in folder: URL, transaction: URL) throws {
        try removeSupersededCopies(in: folder, keeping: plan)
        try discardTransaction(transaction, keeping: Self.committedMarker)
    }

    private func recoverTransactions(in folder: URL) throws {
        for entry in try children(folder) where isTransaction(entry) {
            try recoverTransaction(entry, in: folder)
        }
    }

    private func isTransaction(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix(Self.transactionPrefix), Disk.isDirectory(url) else { return false }
        let id = String(name.dropFirst(Self.transactionPrefix.count))
        return UUID(uuidString: id) != nil
    }

    private func recoverTransaction(_ transaction: URL, in folder: URL) throws {
        guard Disk.isDirectory(transaction) else { return }
        if try Disk.exists(transaction.appendingPathComponent(Self.rolledBackMarker)) {
            try discardTransaction(transaction, keeping: Self.rolledBackMarker)
            return
        }
        let plan = loadPlan(transaction)
        if try Disk.exists(transaction.appendingPathComponent(Self.committedMarker)) {
            if let plan, isValidPublishedCopy(plan: plan, in: folder) {
                try finalizeCommitted(plan: plan, in: folder, transaction: transaction)
            } else if let plan {
                try rollBack(plan: plan, in: folder, transaction: transaction)
                try writeProtected(Data(), to: transaction.appendingPathComponent(Self.rolledBackMarker))
                try discardTransaction(transaction, keeping: Self.rolledBackMarker)
            } else {
                try discardTransaction(transaction, keeping: Self.committedMarker)
            }
            return
        }
        guard try Disk.exists(transaction.appendingPathComponent(Self.preparedMarker)) else {
            try discardTransaction(transaction, keeping: "")
            return
        }
        guard let plan else {
            // A prepared transaction always has a valid manifest. Leave an
            // unreadable one untouched rather than deleting unknown files.
            return
        }
        try rollBack(plan: plan, in: folder, transaction: transaction)
        try writeProtected(Data(), to: transaction.appendingPathComponent(Self.rolledBackMarker))
        try discardTransaction(transaction, keeping: Self.rolledBackMarker)
    }

    private func rollBack(plan: TransactionPlan, in folder: URL, transaction: URL) throws {
        let items = [
            (plan.destination, Self.mediaStagingName),
            (plan.record, Self.recordStagingName),
            (plan.title, Self.titleStagingName)
        ]
        for (name, stagedName) in items {
            try rollBackArtifact(name, stagedName: stagedName, in: folder, transaction: transaction)
        }
    }

    private func rollBackArtifact(
        _ name: String, stagedName: String, in folder: URL, transaction: URL
    ) throws {
        let final = folder.appendingPathComponent(name)
        let backup = transaction.appendingPathComponent(Self.backupPrefix + name)
        let staged = transaction.appendingPathComponent(stagedName)
        let restoreMarker = transaction.appendingPathComponent("restore-" + name)
        let discardMarker = transaction.appendingPathComponent("discard-" + name)
        if try Disk.exists(restoreMarker) {
            if try Disk.exists(backup) { try move(backup, to: final) }
            if try Disk.exists(final), isRegularFile(final) { try Disk.protect(final) }
            return
        }
        if try Disk.exists(discardMarker) {
            try Disk.remove(final)
            return
        }
        if try Disk.exists(backup) {
            try writeProtected(Data(), to: restoreMarker)
            try move(backup, to: final)
            try Disk.protect(final)
            return
        }
        if try Disk.exists(staged) { return }
        // The new artifact was moved to its final path and no old artifact
        // existed, so removing it restores the pre-commit state.
        try writeProtected(Data(), to: discardMarker)
        try Disk.remove(final)
    }

    private func discardTransaction(_ transaction: URL, keeping marker: String) throws {
        let entries = try children(transaction)
        for entry in entries where entry.lastPathComponent != marker {
            try Disk.remove(entry)
        }
        if !marker.isEmpty {
            let markerURL = transaction.appendingPathComponent(marker)
            if try Disk.exists(markerURL) { try Disk.remove(markerURL) }
        }
        try Disk.remove(transaction)
    }

    private func removeSupersededCopies(in folder: URL, keeping plan: TransactionPlan) throws {
        let entries = try children(folder)
        var removals: [(media: URL, record: URL?)] = []
        for url in entries {
            let name = url.lastPathComponent
            if name == plan.destination || name == plan.record || name == plan.title
                || name.hasPrefix(Self.transactionPrefix) || name.hasPrefix(".stage-") {
                continue
            }
            if DownloadItem.isMediaExtension(url.pathExtension) {
                guard let size = Disk.fileSize(url) else { continue }
                let record = url.deletingPathExtension().appendingPathExtension("json")
                if ownedItem(record: record, media: url, size: size, in: folder) != nil {
                    removals.append((url, record))
                } else if legacyItem(url, size: size) != nil {
                    removals.append((url, nil))
                }
            }
        }
        for removal in removals {
            try Disk.remove(removal.media)
            if let record = removal.record { try Disk.remove(record) }
        }
        try removeOrphanRecords(in: folder, keeping: [plan.record])
    }

    private func removeOrphanRecords(in folder: URL, keeping keep: Set<String>) throws {
        for entry in try children(folder) where entry.pathExtension == "json" {
            if keep.contains(entry.lastPathComponent) { continue }
            guard let owned = ownedRecord(entry, in: folder) else { continue }
            let media = folder.appendingPathComponent(Self.fileName(owned))
            if try !Disk.exists(media) { try Disk.remove(entry) }
        }
    }

    private func ownedRecord(_ url: URL, in folder: URL) -> DownloadItem? {
        guard let count = Disk.fileSize(url), count < 1_048_576,
              let entry = try? JSONDecoder().decode(Record.self, from: Data(contentsOf: url)) else {
            return nil
        }
        let item = entry.item
        guard item.isReady, userID == nil || item.userId == userID,
              Disk.storageName(item.mediaItemId) == folder.lastPathComponent,
              URL(fileURLWithPath: Self.fileName(item)).deletingPathExtension()
                .appendingPathExtension("json").lastPathComponent == url.lastPathComponent else {
            return nil
        }
        return item
    }

    private func removeStageOrphans(in folder: URL) throws {
        for entry in try children(folder) where entry.lastPathComponent.hasPrefix(".stage-") {
            try Disk.remove(entry)
        }
    }

    private func loadPlan(_ transaction: URL) -> TransactionPlan? {
        let manifest = transaction.appendingPathComponent(Self.manifestName)
        guard let count = Disk.fileSize(manifest), count < 65536,
              let data = try? Data(contentsOf: manifest),
              let plan = try? JSONDecoder().decode(TransactionPlan.self, from: data),
              Self.isValid(plan: plan) else { return nil }
        return plan
    }

    private nonisolated static func isValid(plan: TransactionPlan) -> Bool {
        func safe(_ name: String) -> Bool {
            !name.isEmpty && name != "." && name != ".." && !name.contains("/")
                && URL(fileURLWithPath: name).lastPathComponent == name
        }
        return safe(plan.destination) && safe(plan.record) && safe(plan.title)
            && plan.title == "title.txt"
            && plan.destination.hasPrefix("copy_")
            && DownloadItem.isMediaExtension(URL(fileURLWithPath: plan.destination).pathExtension)
            && URL(fileURLWithPath: plan.destination).deletingPathExtension()
                .appendingPathExtension("json").lastPathComponent == plan.record
    }

    private func isValidPublishedCopy(plan: TransactionPlan, in folder: URL) -> Bool {
        let media = folder.appendingPathComponent(plan.destination)
        let record = folder.appendingPathComponent(plan.record)
        guard let size = Disk.fileSize(media),
              ownedItem(record: record, media: media, size: size, in: folder) != nil else {
            return false
        }
        return true
    }

    private func isRegularFile(_ url: URL) -> Bool {
        let attributes = try? manager.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeRegular
    }

    private func move(_ source: URL, to destination: URL) throws {
        guard rename(source.path, destination.path) == 0 else { throw MarinerError.invalidResponse }
    }

    private func writeProtected(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try Disk.protect(url)
    }
}
