import Foundation

extension MarinerClient {
    /// `GET /api/v1/downloads/{id}/file` -- stream a ready copy to disk.
    public func downloadFile(downloadId: String, to destination: URL) async throws {
        let file = try await stageDownload(downloadId: downloadId)
        defer { Self.removeTemporaryDownloadFile(at: file) }
        try Task.checkCancellation()
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: file)
        } else {
            try manager.moveItem(at: file, to: destination)
        }
    }

    /// Only the repository can publish a staged response to the account catalogue.
    func stageDownload(downloadId: String) async throws -> URL {
        try await stageAuthenticatedFile(endpoint: .downloadFile(downloadId: downloadId))
    }

    /// Stages the unmodified source file from
    /// `GET /api/v1/items/{id}/download/original` inside a UUID temporary
    /// folder under a sanitized filename. The caller presents the file with
    /// the native share/save sheet and removes it with
    /// `removeStagedOriginalFile(at:)` when finished.
    func stageOriginalDownload(
        itemId: String,
        filename: String,
        expectedBytes: Int? = nil
    ) async throws -> URL {
        let tempURL = try await stageAuthenticatedFile(
            endpoint: .originalDownload(itemId: itemId),
            expectedBytes: expectedBytes
        )
        var moved = false
        defer {
            if !moved { Self.removeTemporaryDownloadFile(at: tempURL) }
        }
        do {
            let destination = try Self.moveStagedOriginal(tempURL, filename: filename)
            moved = true
            return destination
        } catch {
            throw error as? MarinerError ?? MarinerError.invalidResponse
        }
    }

    private func stageAuthenticatedFile(
        endpoint: MarinerEndpoint,
        expectedBytes: Int? = nil
    ) async throws -> URL {
        try Task.checkCancellation()
        let request = try makeRequest(endpoint: endpoint)
        let transfer = longLivedSession()
        defer { transfer.finishTasksAndInvalidate() }
        let tempURL: URL
        let response: URLResponse
        do {
            (tempURL, response) = try await transfer.download(for: request)
        } catch {
            throw Self.transportError(error)
        }
        var accepted = false
        defer { if !accepted { Self.removeTemporaryDownloadFile(at: tempURL) } }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw MarinerError.invalidResponse }
        guard http.statusCode == 200 else {
            let handle = try? FileHandle(forReadingFrom: tempURL)
            defer { try? handle?.close() }
            let body = try? handle?.read(upToCount: 64 * 1024)
            throw Self.mapError(data: body ?? Data(), response: http, unauthorizedContext: .session)
        }
        let mime = http.mimeType?.lowercased() ?? ""
        guard mime != "text/html", mime != "application/json" else {
            throw MarinerError.invalidResponse
        }
        let size = try tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0,
              http.expectedContentLength < 0 || http.expectedContentLength == Int64(size),
              expectedBytes.map({ $0 <= 0 || $0 == size }) ?? true
        else { throw MarinerError.invalidResponse }
        accepted = true
        return tempURL
    }

    private static func moveStagedOriginal(_ tempURL: URL, filename: String) throws -> URL {
        let manager = FileManager.default
        let root = originalStagingRoot
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent(DownloadFileNaming.safeFilename(filename))
        let expectedSize = try tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try manager.moveItem(at: tempURL, to: destination)
            let values = try destination.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true,
                  values.fileSize == expectedSize,
                  expectedSize > 0
            else {
                try? manager.removeItem(at: folder)
                throw MarinerError.invalidResponse
            }
            OfflineDownloads.secureFile(destination)
            return destination
        } catch {
            try? manager.removeItem(at: folder)
            throw error is MarinerError ? error : MarinerError.invalidResponse
        }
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
        guard file.deletingLastPathComponent().deletingLastPathComponent().path == root.path else {
            return
        }
        try? manager.removeItem(at: file.deletingLastPathComponent())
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
