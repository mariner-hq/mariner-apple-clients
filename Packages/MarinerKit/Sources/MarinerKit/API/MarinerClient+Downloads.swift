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
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".download-\(UUID().uuidString).part")
        defer { Self.removeTemporaryDownloadFile(at: temporary) }
        try await streamDownloadEndpoint(
            endpoint: .downloadFile(downloadId: downloadId),
            to: temporary,
            expectedBytes: expectedBytes,
            policy: policy,
            progress: progress
        )
        try Task.checkCancellation()
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: destination)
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
            Self.removeTemporaryDownloadFile(at: destination)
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
        progress: (@Sendable (Int64, Int64?) -> Void)? = nil
    ) async throws -> URL {
        let manager = FileManager.default
        var folder: URL?
        do {
            let staging = try Self.makeOriginalStagingFolder(filename: filename)
            folder = staging.folder
            try await streamOriginalItem(
                itemId: itemId,
                to: staging.destination,
                expectedBytes: expectedBytes,
                policy: policy,
                progress: progress
            )
            try Self.validateOriginalFile(at: staging.destination, expectedBytes: expectedBytes)
            return staging.destination
        } catch {
            if let folder { try? manager.removeItem(at: folder) }
            if let failure = error as? MarinerError { throw failure }
            if let failure = error as? DownloadTransferError { throw failure }
            if error is CancellationError { throw error }
            throw MarinerError.invalidResponse
        }
    }

    /// Copies an already-saved original into a fresh protected staging folder
    /// with a sanitized filename for the native share/save sheet. The source
    /// stays untouched, so dismissing the sheet can only remove the temporary
    /// copy and never the published offline file.
    static func stageOriginalExport(
        from source: URL,
        filename: String,
        expectedBytes: Int? = nil
    ) throws -> URL {
        let manager = FileManager.default
        guard source.isFileURL else { throw MarinerError.invalidResponse }
        var folder: URL?
        do {
            try Task.checkCancellation()
            let staging = try Self.makeOriginalStagingFolder(filename: filename)
            folder = staging.folder
            let sourceValues = try source.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey]
            )
            guard sourceValues.isRegularFile == true,
                  let sourceSize = sourceValues.fileSize,
                  sourceSize > 0,
                  expectedBytes.map({ $0 <= 0 || $0 == sourceSize }) ?? true
            else { throw MarinerError.invalidResponse }
            try manager.copyItem(at: source, to: staging.destination)
            try Self.validateOriginalFile(
                at: staging.destination,
                expectedBytes: expectedBytes
            )
            try Task.checkCancellation()
            return staging.destination
        } catch {
            if let folder { try? manager.removeItem(at: folder) }
            if let failure = error as? MarinerError { throw failure }
            if error is CancellationError { throw error }
            throw MarinerError.invalidResponse
        }
    }

    private static func makeOriginalStagingFolder(filename: String) throws -> (
        folder: URL,
        destination: URL
    ) {
        let root = originalStagingRoot
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent(
            DownloadFileNaming.safeFilename(filename)
        )
        try OfflineDownloads.prepare(root)
        try OfflineDownloads.prepare(folder)
        return (folder, destination)
    }

    private static func validateOriginalFile(at url: URL, expectedBytes: Int?) throws {
        let values = try url.resourceValues(
            forKeys: Set([URLResourceKey.fileSizeKey, URLResourceKey.isRegularFileKey])
        )
        guard values.isRegularFile == true,
              let size = values.fileSize,
              size > 0,
              expectedBytes.map({ $0 <= 0 || $0 == size }) ?? true
        else { throw MarinerError.invalidResponse }
        try OfflineDownloads.protect(url)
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
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MarinerOriginalDownload", isDirectory: true)
    }

    /// Removes one staged original and its UUID folder. Only paths created by
    /// `stageOriginalDownload` are touched.
    static func removeStagedOriginalFile(at url: URL) {
        let manager = FileManager.default
        let root = originalStagingRoot.standardizedFileURL
        let file = url.standardizedFileURL
        let folder = file.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().path == root.path,
              UUID(uuidString: folder.lastPathComponent) != nil else {
            return
        }
        try? manager.removeItem(at: folder)
    }

    static func removeTemporaryDownloadFile(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            MarinerLog.network.error("Temporary download file cleanup failed")
        }
    }
}
