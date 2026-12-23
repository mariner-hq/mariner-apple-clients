import Foundation

struct OfflineResumeRecord: Codable, Sendable, Equatable {
    static let currentVersion = 1

    let version: Int
    let downloadId: String
    let mediaItemId: String
    let positionSeconds: Double
    let durationSeconds: Double
    let completed: Bool
    let updatedAt: Int

    init(
        downloadId: String,
        mediaItemId: String,
        positionSeconds: Double,
        durationSeconds: Double,
        completed: Bool,
        updatedAt: Int
    ) {
        version = Self.currentVersion
        self.downloadId = downloadId
        self.mediaItemId = mediaItemId
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.completed = completed
        self.updatedAt = updatedAt
    }

    var isValid: Bool {
        version == Self.currentVersion
            && !downloadId.isEmpty
            && !mediaItemId.isEmpty
            && positionSeconds.isFinite
            && durationSeconds.isFinite
            && durationSeconds > 0
            && positionSeconds >= 0
            && positionSeconds <= durationSeconds
            && updatedAt >= 0
    }

    var playbackState: PlaybackState {
        PlaybackState(
            mediaItemId: mediaItemId,
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds,
            completed: completed,
            updatedAt: updatedAt
        )
    }
}

struct OfflineCopy: Sendable {
    let item: DownloadItem
    let url: URL
    var resume: OfflineResumeRecord?
    let generation: UUID
}

struct StaleOfflineCopy: Error, Equatable {}

/// Opaque account-local capability for one saved rendition. The generation
/// fences resume writes after deletion or replacement of the same download id.
public struct OfflinePlaybackCopy: Sendable, Equatable {
    public let itemID: String
    public let downloadID: String
    public let url: URL
    public let title: String
    public let resume: PlaybackState?
    let generation: UUID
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
        let replacedMedia: [String]?
    }

    private enum PlanState {
        case missing
        case invalid
        case valid(TransactionPlan)
    }

    private typealias Disk = OfflineDownloads
    private let directory: URL
    private let legacy: URL?
    private let userID: String?
    private let manager = FileManager.default
    private var closed = false
    private var generations: [String: UUID] = [:]

    private static let transactionPrefix = ".txn-"
    private static let stagePrefix = ".stage-"
    private static let resumePrefix = "resume_"
    private static let resumeSuffix = ".json"
    private static let resumeStagePrefix = ".resume-"
    private static let manifestName = "manifest.json"
    private static let preparedMarker = "prepared"
    private static let committedMarker = "committed"
    private static let rolledBackMarker = "rolledback"
    private static let mediaStagingName = "new-media"
    private static let recordStagingName = "new-record"
    private static let titleStagingName = "new-title"
    private static let backupPrefix = "backup-"
    private static let stagingDirectoryName = ".staging"

    init(directory: URL, legacy: URL? = nil, userID: String? = nil) {
        self.directory = directory
        self.legacy = legacy
        self.userID = userID
    }

    private var trash: URL {
        directory.deletingLastPathComponent().appendingPathComponent(".purge-" + directory.lastPathComponent)
    }

    private var stagingDirectory: URL {
        directory.appendingPathComponent(Self.stagingDirectoryName, isDirectory: true)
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

    /// Allocates one protected, backup-excluded staging file inside the
    /// account root. A download streams into this path before validation and
    /// atomic catalogue publication through `commit`.
    func makeStagingFile() throws -> URL {
        do {
            try prepare()
            try Disk.prepare(stagingDirectory)
        } catch {
            throw LocalStorageFailure.mapLocal(error)
        }
        let file = stagingDirectory.appendingPathComponent(UUID().uuidString + ".part")
        guard manager.createFile(atPath: file.path, contents: nil) else {
            throw DownloadTransferError.localStorageFailed
        }
        do {
            try Disk.protect(file)
            return file
        } catch {
            do {
                try manager.removeItem(at: file)
            } catch {
                MarinerLog.downloads.error("Staging file cleanup failed")
            }
            throw LocalStorageFailure.mapLocal(error)
        }
    }

    /// Removes only a partial file owned by the account staging directory,
    /// even after the repository has been closed or invalidated.
    func discardStagingFile(_ url: URL) {
        let folder = url.deletingLastPathComponent().standardizedFileURL
        guard folder.path == stagingDirectory.standardizedFileURL.path else { return }
        try? manager.removeItem(at: url)
    }

    func purge() -> Bool {
        closed = true
        generations.removeAll()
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
        generations.removeAll()
        if try Disk.exists(stagingDirectory) {
            try Disk.remove(stagingDirectory)
        }
        var copies: [OfflineCopy] = []
        for folder in try children(directory) where Disk.isDirectory(folder) {
            try Task.checkCancellation()
            try recoverTransactions(in: folder)
            let files = try children(folder)
            for url in files where Self.isOwnedResumeStageName(url.lastPathComponent) && isRegularFile(url) {
                try Disk.remove(url)
            }
            var owned: [(item: DownloadItem, url: URL)] = []
            for url in files {
                if Self.isOwnedStageName(url.lastPathComponent), isRegularFile(url) {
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
                } else {
                    guard let old = legacyItem(url, size: size) else { continue }
                    item = old
                }
                try Disk.protect(url)
                owned.append((item, url))
            }
            let validDigests = Set(owned.map { Disk.digest($0.item.id) })
            for url in files where Self.resumeDigest(of: url.lastPathComponent) != nil {
                guard isRegularFile(url) else { continue }
                if let digest = Self.resumeDigest(of: url.lastPathComponent),
                   !validDigests.contains(digest) {
                    try Disk.remove(url)
                }
            }
            for entry in owned {
                let resume = readResume(
                    downloadId: entry.item.id,
                    itemId: entry.item.mediaItemId,
                    in: folder
                )
                let generation = UUID()
                generations[entry.item.id] = generation
                copies.append(OfflineCopy(
                    item: entry.item,
                    url: entry.url,
                    resume: resume,
                    generation: generation
                ))
            }
        }
        return copies.sorted { $0.item.createdAt > $1.item.createdAt }
    }

    private func readResume(downloadId: String, itemId: String, in folder: URL) -> OfflineResumeRecord? {
        let url = folder.appendingPathComponent(Self.resumeFileName(for: downloadId))
        guard let size = Disk.fileSize(url), size < 65_536,
              let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(OfflineResumeRecord.self, from: data),
              record.isValid,
              record.downloadId == downloadId,
              record.mediaItemId == itemId
        else { return nil }
        try? Disk.protect(url)
        return record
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
            fileSize: size, jobId: nil, progress: nil, readyAt: nil, subtitleTrackId: nil,
            waitingReason: nil, hdr: nil, deliveredMode: nil
        )
    }

    nonisolated static func fileName(_ item: DownloadItem) -> String {
        "copy_\(Disk.digest(item.id)).\(item.fileExtension)"
    }

    nonisolated static func resumeFileName(for downloadId: String) -> String {
        "\(resumePrefix)\(Disk.digest(downloadId))\(resumeSuffix)"
    }

    /// Atomically replaces one download id's protected resume entry. A crash
    /// before the rename leaves the previous valid entry intact; a leftover
    /// staging file is ignored and removed on reopen.
    @discardableResult
    func saveResume(_ record: OfflineResumeRecord, copy: OfflineCopy) throws -> OfflineResumeRecord {
        guard !closed else { throw CancellationError() }
        guard generations[copy.item.id] == copy.generation else { throw StaleOfflineCopy() }
        guard record.isValid,
              record.downloadId == copy.item.id,
              record.mediaItemId == copy.item.mediaItemId
        else { throw MarinerError.invalidResponse }
        guard Disk.isDirectory(directory) else { throw MarinerError.invalidResponse }
        let folder = copy.url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL.path
                == directory.standardizedFileURL.path,
              folder.lastPathComponent == Disk.storageName(copy.item.mediaItemId),
              Disk.isDirectory(folder),
              isRegularFile(copy.url),
              DownloadItem.isMediaExtension(copy.url.pathExtension)
        else { throw MarinerError.invalidResponse }
        try recoverTransactions(in: folder)
        try removeResumeStageOrphans(in: folder)
        let destination = folder.appendingPathComponent(Self.resumeFileName(for: record.downloadId))
        if try Disk.exists(destination), !isRegularFile(destination) {
            throw MarinerError.invalidResponse
        }
        let data = try JSONEncoder().encode(record)
        guard !data.isEmpty, data.count < 65_536 else { throw MarinerError.invalidResponse }
        let temporary = folder.appendingPathComponent(Self.resumeStagePrefix + UUID().uuidString)
        defer { try? Disk.remove(temporary) }
        do {
            try data.write(to: temporary, options: .atomic)
            guard isRegularFile(temporary), Disk.fileSize(temporary) == data.count else {
                throw MarinerError.invalidResponse
            }
            try Disk.protect(temporary)
        } catch {
            throw LocalStorageFailure.mapLocal(error)
        }
        try move(temporary, to: destination)
        try Disk.protect(destination)
        return record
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
        let replaced = try children(folder).compactMap { entry -> String? in
            let name = entry.lastPathComponent
            guard name != destination,
                  let parts = Self.digestParts(of: name),
                  parts.digest == Disk.digest(item.id),
                  isRegularFile(entry) else { return nil }
            return name
        }.sorted()
        let plan = TransactionPlan(
            destination: destination,
            record: recordName(destination),
            title: "title.txt",
            replacedMedia: replaced.isEmpty ? nil : replaced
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
        try writeProtected(JSONEncoder().encode(plan), to: transaction.appendingPathComponent(Self.manifestName))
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
        try publish(plan: plan, in: folder, transaction: transaction)
        try Task.checkCancellation()
        try writeProtectedMarker(at: transaction.appendingPathComponent(Self.committedMarker))
        committed = true
        do {
            try finalizeCommitted(transaction: transaction)
        } catch {
            MarinerLog.downloads.error("Offline replacement cleanup incomplete")
        }
        let resume = readResume(downloadId: item.id, itemId: item.mediaItemId, in: folder)
        let generation = UUID()
        generations[item.id] = generation
        return OfflineCopy(
            item: item,
            url: folder.appendingPathComponent(destination),
            resume: resume,
            generation: generation
        )
    }

    func delete(_ copy: OfflineCopy) throws {
        guard !closed, Disk.isDirectory(directory) else { throw CancellationError() }
        if let current = generations[copy.item.id], current != copy.generation {
            throw StaleOfflineCopy()
        }
        let folder = copy.url.deletingLastPathComponent()
        guard Disk.isDirectory(folder) else { throw MarinerError.invalidResponse }
        try recoverTransactions(in: folder)
        let resume = folder.appendingPathComponent(Self.resumeFileName(for: copy.item.id))
        if try Disk.exists(resume), !isRegularFile(resume) {
            throw MarinerError.invalidResponse
        }
        try removeStageOrphans(in: folder)
        try Disk.remove(copy.url)
        try Disk.remove(copy.url.deletingPathExtension().appendingPathExtension("json"))
        if try Disk.exists(resume) {
            try Disk.remove(resume)
        }
        generations[copy.item.id] = nil
        if try children(folder).allSatisfy({ $0.lastPathComponent == "title.txt" }) {
            try Disk.remove(folder)
        }
    }

    /// Replaces only the same download id in one folder transaction. The
    /// previous files (including an older container extension) move inside the
    /// transaction before the new files are published, so an interruption
    /// before the commit marker rolls back to the exact previous copy.
    private func publish(plan: TransactionPlan, in folder: URL, transaction: URL) throws {
        let targets = (plan.replacedMedia ?? []) + [plan.destination, plan.record, plan.title]
        for name in targets {
            let url = folder.appendingPathComponent(name)
            if try Disk.exists(url), !isRegularFile(url) { throw MarinerError.invalidResponse }
        }
        for name in targets {
            let url = folder.appendingPathComponent(name)
            if try Disk.exists(url) {
                let backup = transaction.appendingPathComponent(Self.backupPrefix + name)
                try move(url, to: backup)
                guard isRegularFile(backup) else { throw MarinerError.invalidResponse }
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
            guard isRegularFile(from) else { throw MarinerError.invalidResponse }
            try move(from, to: folder.appendingPathComponent(name))
            try Disk.protect(folder.appendingPathComponent(name))
        }
    }

    private func finalizeCommitted(transaction: URL) throws {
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
        return UUID(uuidString: String(name.dropFirst(Self.transactionPrefix.count))) != nil
    }

    private func recoverTransaction(_ transaction: URL, in folder: URL) throws {
        guard Disk.isDirectory(transaction) else { return }
        let entries = try children(transaction)
        let names = entries.map(\.lastPathComponent)
        let hasBackups = names.contains { $0.hasPrefix(Self.backupPrefix) }
        let hasRollbackMarkers = names.contains { $0.hasPrefix("restore-") || $0.hasPrefix("discard-") }
        if try Disk.exists(transaction.appendingPathComponent(Self.rolledBackMarker)) {
            guard !hasBackups else { throw MarinerError.invalidResponse }
            try discardTransaction(transaction, keeping: Self.rolledBackMarker)
            return
        }
        let planState = try loadPlan(transaction)
        if try Disk.exists(transaction.appendingPathComponent(Self.committedMarker)) {
            switch planState {
            case .valid(let plan):
                // Cleanup can already have removed some backups. Never infer
                // that a committed file is disposable from a failed read.
                guard isValidPublishedCopy(plan: plan, in: folder) else {
                    throw MarinerError.invalidResponse
                }
                try finalizeCommitted(transaction: transaction)
            case .missing:
                guard !hasBackups, !hasRollbackMarkers else { throw MarinerError.invalidResponse }
                try discardTransaction(transaction, keeping: Self.committedMarker)
            case .invalid:
                throw MarinerError.invalidResponse
            }
            return
        }
        guard try Disk.exists(transaction.appendingPathComponent(Self.preparedMarker)) else {
            if hasBackups || hasRollbackMarkers {
                throw MarinerError.invalidResponse
            }
            if case .invalid = planState { throw MarinerError.invalidResponse }
            try discardTransaction(transaction, keeping: "")
            return
        }
        guard case .valid(let plan) = planState else { throw MarinerError.invalidResponse }
        try rollBack(plan: plan, in: folder, transaction: transaction)
        try writeProtected(Data(), to: transaction.appendingPathComponent(Self.rolledBackMarker))
        try discardTransaction(transaction, keeping: Self.rolledBackMarker)
    }

    private func rollBack(plan: TransactionPlan, in folder: URL, transaction: URL) throws {
        var items: [(name: String, stagedName: String?)] = (plan.replacedMedia ?? []).map { ($0, nil) }
        items.append((plan.destination, Self.mediaStagingName))
        items.append((plan.record, Self.recordStagingName))
        items.append((plan.title, Self.titleStagingName))
        let known = Set(items.map(\.name))
        for entry in try children(transaction) {
            let name = entry.lastPathComponent
            guard name.hasPrefix(Self.backupPrefix) else { continue }
            let original = String(name.dropFirst(Self.backupPrefix.count))
            guard !known.contains(original) else { continue }
            guard Self.isSameIDMediaName(original, as: plan.destination) else {
                throw MarinerError.invalidResponse
            }
            items.append((original, nil))
        }
        for item in items {
            try rollBackArtifact(item.name, stagedName: item.stagedName, in: folder, transaction: transaction)
        }
    }

    private func rollBackArtifact(
        _ name: String, stagedName: String?, in folder: URL, transaction: URL
    ) throws {
        let final = folder.appendingPathComponent(name)
        let backup = transaction.appendingPathComponent(Self.backupPrefix + name)
        let restoreMarker = transaction.appendingPathComponent("restore-" + name)
        let discardMarker = transaction.appendingPathComponent("discard-" + name)
        if try Disk.exists(restoreMarker) {
            if try Disk.exists(backup) {
                guard isRegularFile(backup) else { throw MarinerError.invalidResponse }
                try move(backup, to: final)
            }
            if try Disk.exists(final), isRegularFile(final) { try Disk.protect(final) }
            return
        }
        if try Disk.exists(discardMarker) {
            guard stagedName != nil else { throw MarinerError.invalidResponse }
            if try Disk.exists(final) {
                guard isRegularFile(final) else { throw MarinerError.invalidResponse }
                try Disk.remove(final)
            }
            return
        }
        if try Disk.exists(backup) {
            guard isRegularFile(backup) else { throw MarinerError.invalidResponse }
            try writeProtected(Data(), to: restoreMarker)
            try move(backup, to: final)
            try Disk.protect(final)
            return
        }
        guard let stagedName else { return }
        let staged = transaction.appendingPathComponent(stagedName)
        if try Disk.exists(staged) { return }
        // The new artifact was moved to its final path and no old artifact
        // existed, so removing it restores the pre-commit state.
        try writeProtected(Data(), to: discardMarker)
        if try Disk.exists(final) {
            guard isRegularFile(final) else { throw MarinerError.invalidResponse }
            try Disk.remove(final)
        }
    }

    private func discardTransaction(_ transaction: URL, keeping marker: String) throws {
        let entries = try children(transaction)
        let ordered = entries.sorted { lhs, rhs in
            let left = lhs.lastPathComponent
            let right = rhs.lastPathComponent
            if (left == Self.manifestName) != (right == Self.manifestName) {
                return right == Self.manifestName
            }
            return left < right
        }
        for entry in ordered where entry.lastPathComponent != marker {
            try Disk.remove(entry)
        }
        if !marker.isEmpty {
            let markerURL = transaction.appendingPathComponent(marker)
            if try Disk.exists(markerURL) { try Disk.remove(markerURL) }
        }
        try Disk.remove(transaction)
    }

    private func removeStageOrphans(in folder: URL) throws {
        for entry in try children(folder) {
            let name = entry.lastPathComponent
            if (Self.isOwnedStageName(name) || Self.isOwnedResumeStageName(name)),
               isRegularFile(entry) {
                try Disk.remove(entry)
            }
        }
    }

    private func removeResumeStageOrphans(in folder: URL) throws {
        for entry in try children(folder) where Self.isOwnedResumeStageName(entry.lastPathComponent) {
            if isRegularFile(entry) {
                try Disk.remove(entry)
            }
        }
    }

    private func loadPlan(_ transaction: URL) throws -> PlanState {
        let manifest = transaction.appendingPathComponent(Self.manifestName)
        guard try Disk.exists(manifest) else { return .missing }
        guard let count = Disk.fileSize(manifest), count < 65536,
              let data = try? Data(contentsOf: manifest),
              let plan = try? JSONDecoder().decode(TransactionPlan.self, from: data),
              Self.isValid(plan: plan) else { return .invalid }
        return .valid(plan)
    }

    private func recordName(_ mediaName: String) -> String {
        guard let parts = Self.digestParts(of: mediaName) else { return "" }
        return "copy_\(parts.digest).json"
    }

    private nonisolated static func digestParts(of name: String) -> (digest: String, ext: String)? {
        func safe(_ value: String) -> Bool {
            !value.isEmpty && value != "." && value != ".." && !value.contains("/")
                && URL(fileURLWithPath: value).lastPathComponent == value
        }
        guard safe(name), name.hasPrefix("copy_") else { return nil }
        let rest = name.dropFirst("copy_".count)
        guard let dot = rest.firstIndex(of: ".") else { return nil }
        let digest = String(rest[..<dot])
        let ext = String(rest[rest.index(after: dot)...])
        guard digest.count == 64,
              digest.unicodeScalars.allSatisfy({
                  (48...57).contains($0.value) || (97...102).contains($0.value)
              }),
              !ext.isEmpty, !ext.contains("."), ext == ext.lowercased(),
              DownloadItem.isMediaExtension(ext) else { return nil }
        return (digest, ext)
    }

    private nonisolated static func isSameIDMediaName(_ name: String, as destination: String) -> Bool {
        guard let reference = digestParts(of: destination),
              let candidate = digestParts(of: name),
              candidate.digest == reference.digest,
              name != destination else { return false }
        return true
    }

    private nonisolated static func isOwnedStageName(_ name: String) -> Bool {
        guard name.hasPrefix(stagePrefix) else { return false }
        let id = String(name.dropFirst(stagePrefix.count))
        return UUID(uuidString: id) != nil
    }

    private nonisolated static func isOwnedResumeStageName(_ name: String) -> Bool {
        guard name.hasPrefix(resumeStagePrefix) else { return false }
        let id = String(name.dropFirst(resumeStagePrefix.count))
        return UUID(uuidString: id) != nil
    }

    private nonisolated static func resumeDigest(of name: String) -> String? {
        guard name.hasPrefix(resumePrefix), name.hasSuffix(resumeSuffix) else { return nil }
        let start = name.index(name.startIndex, offsetBy: resumePrefix.count)
        let end = name.index(name.endIndex, offsetBy: -resumeSuffix.count)
        guard start <= end else { return nil }
        let digest = String(name[start..<end])
        guard digest.count == 64,
              digest.unicodeScalars.allSatisfy({
                  (48...57).contains($0.value) || (97...102).contains($0.value)
              }) else { return nil }
        return digest
    }

    private nonisolated static func isValid(plan: TransactionPlan) -> Bool {
        guard let parts = digestParts(of: plan.destination),
              plan.record == "copy_\(parts.digest).json",
              plan.title == "title.txt" else { return false }
        var seen = Set<String>()
        for name in plan.replacedMedia ?? [] {
            guard let old = digestParts(of: name), old.digest == parts.digest,
                  old.ext != parts.ext, seen.insert(name).inserted else { return false }
        }
        return true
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

    /// Protect the marker before publishing its final name, so a protection
    /// failure can never leave a committed marker behind for roll-forward.
    private func writeProtectedMarker(at url: URL) throws {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".marker-" + UUID().uuidString)
        defer { try? Disk.remove(temporary) }
        try Data().write(to: temporary, options: .atomic)
        guard isRegularFile(temporary) else { throw MarinerError.invalidResponse }
        try Disk.protect(temporary)
        try move(temporary, to: url)
    }
}
