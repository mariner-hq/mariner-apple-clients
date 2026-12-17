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
        try Task.checkCancellation()
        let request = try makeRequest(endpoint: .downloadFile(downloadId: downloadId))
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
        let size = try tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, http.expectedContentLength < 0 || http.expectedContentLength == Int64(size),
              http.mimeType != "text/html", http.mimeType != "application/json"
        else { throw MarinerError.invalidResponse }
        accepted = true
        return tempURL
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
