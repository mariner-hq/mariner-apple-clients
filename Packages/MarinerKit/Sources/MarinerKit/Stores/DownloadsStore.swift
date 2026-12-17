import Foundation
import Observation

/// Owns the viewer's download records and their local offline copies.
@MainActor
@Observable
public final class DownloadsStore {
    public private(set) var items: [DownloadItem] = []
    public private(set) var isLoading = false
    public private(set) var isRefreshing = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false
    public private(set) var downloadingIds: Set<String> = []
    public private(set) var localFiles: [String: URL] = [:]

    @ObservationIgnored private var monitorTask: Task<Void, Never>?

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public convenience init(serverURL: URL, userID: String) {
        self.init(directory: OfflineDownloads.accountDirectory(serverURL: serverURL, userID: userID))
    }

    public var hasActiveDownloads: Bool {
        items.contains(where: \.isActive)
    }

    /// Polls the server while a preparation or local copy is in flight. The
    /// store is app-owned, so polling survives individual screen changes.
    public func startMonitoring(client: MarinerClient) {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard let self else { return }
                if self.hasActiveDownloads || !self.downloadingIds.isEmpty {
                    await self.refresh(client: client)
                }
            }
        }
    }

    public func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    /// Removes all local offline copies for this account (used on sign-out).
    public func clearLocalCopies() {
        stopMonitoring()
        OfflineDownloads.removeDirectory(directory)
        localFiles.removeAll()
        downloadingIds.removeAll()
        items.removeAll()
    }

    public func localURL(for itemId: String) -> URL? {
        if let cached = localFiles[itemId] { return cached }
        if let found = OfflineDownloads.localFileURL(forItemId: itemId, in: directory) {
            localFiles[itemId] = found
            return found
        }
        return nil
    }

    public func load(client: MarinerClient) async {
        guard !isLoading, !isRefreshing else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            items = try await client.downloads()
            authExpired = false
            await materializeReadyDownloads(client: client)
        } catch MarinerError.unauthorized {
            authExpired = true
            errorMessage = (MarinerError.unauthorized as Error).localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func refresh(client: MarinerClient) async {
        guard !isLoading, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            items = try await client.downloads()
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
            return
        } catch {
            MarinerLog.downloads.info("Download refresh failed transiently")
            return
        }
        await materializeReadyDownloads(client: client)
    }

    @discardableResult
    public func startDownload(
        itemId: String,
        title: String,
        tier: String?,
        videoCodec: String?,
        subtitleTrackId: String? = nil,
        client: MarinerClient
    ) async -> DownloadItem? {
        errorMessage = nil
        do {
            let created = try await client.requestDownload(
                itemId: itemId,
                tier: tier,
                videoCodec: videoCodec,
                subtitleTrackId: subtitleTrackId
            )
            insertOrReplace(created)
            OfflineDownloads.writeTitle(title, forItemId: itemId, in: directory)
            if created.isReady {
                await materialize(created, client: client)
            }
            authExpired = false
            return created
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
        return nil
    }

    public func cancel(_ download: DownloadItem, client: MarinerClient) async {
        await mutate(download, client: client) { client in
            try await client.cancelDownload(id: download.id)
        }
    }

    public func retry(_ download: DownloadItem, client: MarinerClient) async {
        await mutate(download, client: client) { client in
            try await client.retryDownload(id: download.id)
        }
    }

    public func delete(_ download: DownloadItem, client: MarinerClient) async {
        errorMessage = nil
        do {
            try await client.deleteDownload(id: download.id)
            items.removeAll { $0.id == download.id }
            removeLocalFileIfUnused(itemId: download.mediaItemId)
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func localFileName(for download: DownloadItem) -> String {
        "\(OfflineDownloads.folderName(for: download.id)).\(download.fileExtension)"
    }

    private func mutate(
        _ download: DownloadItem,
        client: MarinerClient,
        action: (MarinerClient) async throws -> DownloadItem
    ) async {
        errorMessage = nil
        do {
            let updated = try await action(client)
            insertOrReplace(updated)
            authExpired = false
            if updated.isReady {
                await materialize(updated, client: client)
            }
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func insertOrReplace(_ download: DownloadItem) {
        if let index = items.firstIndex(where: { $0.id == download.id }) {
            items[index] = download
        } else {
            items.insert(download, at: 0)
        }
    }

    private func materializeReadyDownloads(client: MarinerClient) async {
        for item in items where item.isReady {
            if localURL(for: item.mediaItemId) == nil {
                await materialize(item, client: client)
            }
        }
    }

    private func materialize(_ download: DownloadItem, client: MarinerClient) async {
        guard !downloadingIds.contains(download.id) else { return }
        let itemDirectory = OfflineDownloads.itemDirectory(for: download.mediaItemId, in: directory)
        OfflineDownloads.secureDirectory(itemDirectory)
        let destination = itemDirectory.appendingPathComponent(localFileName(for: download), isDirectory: false)
        if FileManager.default.fileExists(atPath: destination.path) {
            OfflineDownloads.secureFile(destination)
            localFiles[download.mediaItemId] = destination
            return
        }
        downloadingIds.insert(download.id)
        defer { downloadingIds.remove(download.id) }
        do {
            try await client.downloadFile(downloadId: download.id, to: destination)
            OfflineDownloads.secureFile(destination)
            OfflineDownloads.writeTitle(download.title, forItemId: download.mediaItemId, in: directory)
            localFiles[download.mediaItemId] = destination
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
            MarinerLog.downloads.error("Saving an offline copy failed")
        }
    }

    private func removeLocalFileIfUnused(itemId: String) {
        let stillReferenced = items.contains { $0.mediaItemId == itemId }
        if !stillReferenced {
            localFiles.removeValue(forKey: itemId)
            OfflineDownloads.removeLocalCopy(forItemId: itemId, in: directory)
        }
    }
}
