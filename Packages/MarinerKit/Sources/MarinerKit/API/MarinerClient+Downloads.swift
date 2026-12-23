import Foundation

extension MarinerClient {
    /// `GET /api/v1/downloads/{id}/file` -- stream a ready prepared copy to
    /// disk. The destination is replaced atomically only after the response
    /// validates; failures leave an existing destination untouched.
    public func downloadFile(
        downloadId: String,
        to destination: URL,
        expectedBytes: Int? = nil,
        policy: DownloadTransferPolicy = .standard,
        progress: (@Sendable (Int64, Int64?) -> Void)? = nil
    ) async throws {
        let manager = FileManager.default
        let folder = destination.deletingLastPathComponent()
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw LocalStorageFailure.mapLocal(error)
        }
        let temporary = folder.appendingPathComponent(".download-\(UUID().uuidString).part")
        do {
            try await streamDownloadEndpoint(
                endpoint: .downloadFile(downloadId: downloadId),
                to: temporary,
                expectedBytes: expectedBytes,
                policy: policy,
                progress: progress
            )
            try Task.checkCancellation()
            do {
                if manager.fileExists(atPath: destination.path) {
                    _ = try manager.replaceItemAt(destination, withItemAt: temporary)
                } else {
                    try manager.moveItem(at: temporary, to: destination)
                }
            } catch {
                throw LocalStorageFailure.mapLocal(error)
            }
        } catch {
            await Self.removeTemporaryDownloadFileOffMain(temporary)
            throw error
        }
    }

    /// Streams a prepared copy into the repository's protected staging file.
    func streamDownloadItem(
        downloadId: String,
        to destination: URL,
        expectedBytes: Int? = nil,
        policy: DownloadTransferPolicy = .standard,
        timing: DownloadTransferTiming = .continuous,
        progress: (@Sendable (Int64, Int64?) -> Void)? = nil
    ) async throws {
        try await streamDownloadEndpoint(
            endpoint: .downloadFile(downloadId: downloadId),
            to: destination,
            expectedBytes: expectedBytes,
            policy: policy,
            timing: timing,
            progress: progress
        )
    }

    /// Streams the unmodified original file into the repository's protected
    /// staging file.
    func streamOriginalItem(
        itemId: String,
        to destination: URL,
        expectedBytes: Int? = nil,
        policy: DownloadTransferPolicy = .standard,
        timing: DownloadTransferTiming = .continuous,
        progress: (@Sendable (Int64, Int64?) -> Void)? = nil
    ) async throws {
        try await streamDownloadEndpoint(
            endpoint: .originalDownload(itemId: itemId),
            to: destination,
            expectedBytes: expectedBytes,
            policy: policy,
            timing: timing,
            progress: progress
        )
    }

    /// Only the repository or a direct caller temp file receives staged
    /// bytes. The transfer removes its own partial file on every failure.
    func stageDownload(
        downloadId: String,
        policy: DownloadTransferPolicy = .standard
    ) async throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarinerDownload-\(UUID().uuidString)")
        do {
            try await streamDownloadItem(
                downloadId: downloadId,
                to: destination,
                policy: policy
            )
            return destination
        } catch {
            await Self.removeTemporaryDownloadFileOffMain(destination)
            throw error
        }
    }

    /// Stages the unmodified source file from
    /// `GET /api/v1/items/{id}/download/original` inside a UUID temporary
    /// folder under a sanitized filename. The caller presents the file with
    /// the native share/save sheet and removes it with
    /// `removeStagedOriginalFile(at:)` when finished.
    func stageOriginalDownload(
        itemId: String,
        filename: String,
        expectedBytes: Int? = nil,
        policy: DownloadTransferPolicy = .standard,
        progress: (@Sendable (Int64, Int64?) -> Void)? = nil,
        staging: OriginalStaging = .system
    ) async throws -> URL {
        let paths = Self.originalStagingPaths(filename: filename, staging: staging)
        do {
            try Task.checkCancellation()
            try staging.prepare(staging.root)
            try staging.prepare(paths.folder)
            try await streamOriginalItem(
                itemId: itemId,
                to: paths.destination,
                expectedBytes: expectedBytes,
                policy: policy,
                progress: progress
            )
            try Self.validateOriginalFile(
                at: paths.destination,
                expectedBytes: expectedBytes,
                staging: staging
            )
            return paths.destination
        } catch {
            if FileManager.default.fileExists(atPath: paths.folder.path) {
                await Self.discardStagingFolderOffMain(paths.folder, using: staging)
            }
            throw LocalStorageFailure.mapStaging(error)
        }
    }

    /// Copies an already-saved original into a fresh protected staging folder
    /// with a sanitized filename for the native share/save sheet. The source
    /// stays untouched, so dismissing the sheet can only remove the temporary
    /// copy and never the published offline file.
    static func stageOriginalExport(
        from source: URL,
        filename: String,
        expectedBytes: Int? = nil,
        staging: OriginalStaging = .system
    ) throws -> URL {
        guard source.isFileURL else { throw MarinerError.invalidResponse }
        let paths = Self.originalStagingPaths(filename: filename, staging: staging)
        do {
            try Task.checkCancellation()
            try staging.prepare(staging.root)
            try staging.prepare(paths.folder)
            let sourceValues = try staging.inspect(source)
            guard sourceValues.isRegularFile == true,
                  let sourceSize = sourceValues.fileSize,
                  sourceSize > 0,
                  expectedBytes.map({ $0 <= 0 || $0 == sourceSize }) ?? true
            else { throw MarinerError.invalidResponse }
            try staging.copy(source, paths.destination)
            try Self.validateOriginalFile(
                at: paths.destination,
                expectedBytes: expectedBytes,
                staging: staging
            )
            try Task.checkCancellation()
            return paths.destination
        } catch {
            if FileManager.default.fileExists(atPath: paths.folder.path) {
                Self.discardStagingFolder(paths.folder, using: staging)
            }
            throw LocalStorageFailure.mapStaging(error)
        }
    }

    private static func originalStagingPaths(
        filename: String,
        staging: OriginalStaging
    ) -> (folder: URL, destination: URL) {
        let folder = staging.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent(
            DownloadFileNaming.safeFilename(filename)
        )
        return (folder, destination)
    }

    private static func validateOriginalFile(
        at url: URL,
        expectedBytes: Int?,
        staging: OriginalStaging
    ) throws {
        let values = try staging.inspect(url)
        guard values.isRegularFile == true,
              let size = values.fileSize,
              size > 0,
              expectedBytes.map({ $0 <= 0 || $0 == size }) ?? true
        else { throw MarinerError.invalidResponse }
        try staging.protect(url)
    }

    private static func discardStagingFolder(_ folder: URL, using staging: OriginalStaging) {
        let removed = OriginalStaging.removeOwnedFolder(
            folder,
            attempts: 2,
            remove: staging.remove
        )
        if !removed {
            MarinerLog.downloads.error("Staged original cleanup failed")
        }
    }

    private static func discardStagingFolderOffMain(
        _ folder: URL,
        using staging: OriginalStaging
    ) async {
        await Task.detached(priority: .utility) {
            discardStagingFolder(folder, using: staging)
        }.value
    }

    private func streamDownloadEndpoint(
        endpoint: MarinerEndpoint,
        to destination: URL,
        expectedBytes: Int?,
        policy: DownloadTransferPolicy,
        timing: DownloadTransferTiming = .continuous,
        progress: (@Sendable (Int64, Int64?) -> Void)?
    ) async throws {
        try Task.checkCancellation()
        var request = try makeRequest(endpoint: endpoint)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let expected = expectedBytes.flatMap { $0 > 0 ? Int64($0) : nil }
        _ = try await MarinerDownloadTransfer.perform(
            request: request,
            destination: destination,
            configuration: session.configuration,
            scope: scope,
            expectedBytes: expected,
            policy: policy,
            timing: timing,
            progress: progress
        )
        OfflineDownloads.secureFile(destination)
    }

    private static var originalStagingRoot: URL {
        OriginalStaging.system.root
    }

    /// Removes one staged original and its UUID folder. Only paths created by
    /// `stageOriginalDownload` are touched. Returns false when an owned folder
    /// could not be removed.
    @discardableResult
    static func removeStagedOriginalFile(at url: URL) -> Bool {
        let root = originalStagingRoot
        guard let folder = OriginalStaging.ownedFolder(for: url, root: root) else {
            return true
        }
        let removed = OriginalStaging.removeOwnedFolder(
            folder,
            attempts: 2,
            remove: { try FileManager.default.removeItem(at: $0) }
        )
        if !removed {
            MarinerLog.downloads.error("Staged original cleanup failed")
        }
        return removed
    }

    static func removeTemporaryDownloadFile(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            MarinerLog.network.error("Temporary download file cleanup failed")
        }
    }

    private static func removeTemporaryDownloadFileOffMain(_ url: URL) async {
        await Task.detached(priority: .utility) {
            removeTemporaryDownloadFile(at: url)
        }.value
    }
}
