import Foundation
import Observation

/// One lifetime per signed-in shell. Invalidation is terminal, even if a
/// cancelled request ignores cancellation and eventually returns success.
@MainActor
@Observable
public final class DownloadsStore {
    public private(set) var items: [DownloadItem] = []
    public private(set) var isLoading = false
    public private(set) var isRefreshing = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false
    public private(set) var downloadingIds: Set<String> = []
    public private(set) var busyIds: Set<String> = []
    public private(set) var isStartingDownload = false
    public private(set) var localFiles: [String: URL] = [:]
    public private(set) var localCopiesSnapshot = OfflineLocalCopiesSnapshot.empty
    public private(set) var isInvalidated = false
    public let directory: URL

    typealias Transfer = @Sendable (MarinerClient, String) async throws -> URL
    private let transfer: Transfer
    private let repository: OfflineRepository
    private let userID: String?
    private var copies: [String: OfflineCopy] = [:]
    private var preferredDownloadIDs: [String: String] = [:]
    private var remote: [DownloadItem] = []
    private var deleted: Set<String> = []
    private var revision = 0
    /// Mirrors the server's ignore floor and completion threshold so local
    /// resume playback matches online resume semantics.
    private static let offlineResumeFloor = 0.05
    private static let offlineResumeCompletion = 0.95
    @ObservationIgnored private var pendingEventRefresh = false
    @ObservationIgnored private var syncWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var restoration: Task<[OfflineCopy], Error>?
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var cancellations: [UUID: () -> Void] = [:]
    @ObservationIgnored private var transfers: [String: Task<OfflineCopy, Error>] = [:]
    @ObservationIgnored private var purge: Task<Bool, Never>?
    // A rapid re-login must not read an account before its previous purge.
    private static var purges: [URL: (id: UUID, work: Task<Bool, Never>)] = [:]

    public convenience init(directory: URL) {
        self.init(directory: directory, userID: nil)
    }

    public convenience init(serverURL: URL, userID: String) {
        self.init(serverURL: serverURL, userID: userID, base: OfflineDownloads.root)
    }

    convenience init(serverURL: URL, userID: String, base: URL) {
        self.init(
            directory: OfflineDownloads.accountPath(serverURL: serverURL, userID: userID, in: base),
            userID: userID,
            legacy: OfflineDownloads.legacyPath(serverURL: serverURL, userID: userID, in: base)
        )
    }

    init(directory: URL, userID: String?, legacy: URL? = nil,
         transfer: @escaping Transfer = { try await $0.stageDownload(downloadId: $1) }) {
        self.directory = directory
        self.userID = userID
        self.transfer = transfer
        repository = OfflineRepository(directory: directory, legacy: legacy, userID: userID)
    }

    public var hasActiveDownloads: Bool { items.contains(where: \.isActive) }

    public func startMonitoring(client: MarinerClient, interval: Duration = .seconds(2)) {
        guard !isInvalidated, monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            await self?.restoreLocalCopies()
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, !Task.isCancelled, !self.isInvalidated else { return }
                if self.hasActiveDownloads { await self.refresh(client: client) }
            }
        }
    }

    public func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    public func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        stopMonitoring()
        restoration?.cancel()
        restoration = nil
        for cancel in cancellations.values { cancel() }
        cancellations.removeAll()
        for task in transfers.values { task.cancel() }
        transfers.removeAll()
        downloadingIds.removeAll()
        busyIds.removeAll()
        isStartingDownload = false
        remote.removeAll()
        copies.removeAll()
        publish()
        pendingEventRefresh = false
        isLoading = false
        isRefreshing = false
        errorMessage = nil
        authExpired = false
        resumeSyncWaiters()
        Task { [repository] in await repository.close() }
    }

    @discardableResult
    public func clearLocalCopies() -> Task<Bool, Never> {
        if let purge { return purge }
        invalidate()
        let id = UUID()
        let previous = Self.purges[directory]?.work
        let task = Task { [weak self, repository, directory] in
            _ = await previous?.value
            let success = await repository.purge()
            if success, Self.purges[directory]?.id == id { Self.purges[directory] = nil }
            if !success { self?.purge = nil }
            return success
        }
        Self.purges[directory] = (id, task)
        purge = task
        return task
    }

    /// Local launch and player lookups share a single disk read. No client,
    /// network validation or server listing is required to publish copies.
    public func restoreLocalCopies() async {
        guard !isInvalidated, !restored else { return }
        let pending = Self.purges[directory]?.work
        let task = restoration ?? Task { [repository] in
            if await pending?.value == false { throw MarinerError.invalidResponse }
            return try await repository.restore()
        }
        restoration = task
        do {
            let saved = try await task.value
            guard !isInvalidated, !restored else { return }
            restored = true
            for copy in saved { copies[copy.item.id] = copy }
            publish()
        } catch { report(error, fallback: AppLanguage.strings.downloads.downloadsFailed) }
        restoration = nil
    }

    private func localCopy(for itemId: String, downloadID: String?) -> OfflineCopy? {
        guard let id = downloadID ?? preferredDownloadIDs[itemId],
              let copy = copies[id], copy.item.mediaItemId == itemId else { return nil }
        return copy
    }

    public func localURL(for itemId: String, downloadID: String? = nil) -> URL? {
        localCopy(for: itemId, downloadID: downloadID)?.url
    }

    public func localTitle(for itemId: String, downloadID: String? = nil) -> String? {
        localCopy(for: itemId, downloadID: downloadID)?.item.title
    }

    /// Resolves the saved download id that `localURL(for:downloadID:)` chose
    /// so offline resume stays scoped to that exact rendition.
    public func localDownloadID(for itemId: String, downloadID: String? = nil) -> String? {
        localCopy(for: itemId, downloadID: downloadID)?.item.id
    }

    public func localPlaybackCopy(
        for itemId: String,
        downloadID: String? = nil
    ) -> OfflinePlaybackCopy? {
        guard let copy = localCopy(for: itemId, downloadID: downloadID) else { return nil }
        return makePlaybackCopy(copy)
    }

    public func currentLocalCopy(matching copy: OfflinePlaybackCopy) -> OfflinePlaybackCopy? {
        guard let current = copies[copy.downloadID],
              current.generation == copy.generation,
              current.item.mediaItemId == copy.itemID
        else { return nil }
        return makePlaybackCopy(current)
    }

    public func localResume(for downloadID: String, itemID: String? = nil) -> PlaybackState? {
        guard let copy = copies[downloadID],
              itemID == nil || copy.item.mediaItemId == itemID
        else { return nil }
        return playbackState(for: copy)
    }

    public func localResume(for copy: OfflinePlaybackCopy) -> PlaybackState? {
        currentLocalCopy(matching: copy)?.resume
    }

    /// Saves one copy rendition's resume position locally without any network
    /// request. The captured copy generation fences stale writers after delete
    /// or resave, and is checked again after the repository await before the
    /// published copy is updated.
    @discardableResult
    public func saveLocalResume(
        for copy: OfflinePlaybackCopy,
        position: Double,
        duration: Double
    ) async -> Bool {
        guard !isInvalidated,
              let current = copies[copy.downloadID],
              current.generation == copy.generation,
              current.item.mediaItemId == copy.itemID,
              position.isFinite,
              duration.isFinite,
              duration > 0,
              position >= 0
        else { return false }
        let clamped = min(position, duration)
        guard clamped >= duration * Self.offlineResumeFloor else { return false }
        let record = OfflineResumeRecord(
            downloadId: copy.downloadID,
            mediaItemId: copy.itemID,
            positionSeconds: clamped,
            durationSeconds: duration,
            completed: clamped >= duration * Self.offlineResumeCompletion,
            updatedAt: Int(Date().timeIntervalSince1970)
        )
        do {
            let saved = try await repository.saveResume(record, copy: current)
            guard !isInvalidated,
                  let latest = copies[copy.downloadID],
                  latest.generation == copy.generation,
                  latest.item.mediaItemId == copy.itemID
            else { return false }
            var updated = latest
            updated.resume = saved
            copies[copy.downloadID] = updated
            return true
        } catch {
            if !(error is CancellationError), !(error is StaleOfflineCopy) {
                MarinerLog.downloads.error("Saving offline resume failed")
            }
            return false
        }
    }

    /// Convenience for callers holding only the current download id. New
    /// playback should keep the returned capability so stale writers stay
    /// fenced across deletion and resave.
    @discardableResult
    public func saveLocalResume(
        downloadID: String,
        itemID: String,
        position: Double,
        duration: Double
    ) async -> Bool {
        guard let copy = localPlaybackCopy(for: itemID, downloadID: downloadID) else { return false }
        return await saveLocalResume(for: copy, position: position, duration: duration)
    }

    public func isSaved(_ item: DownloadItem) -> Bool {
        copies[item.id]?.item.mediaItemId == item.mediaItemId
    }

    public func load(client: MarinerClient) async {
        await synchronize(client, refreshing: false)
    }

    public func refresh(client: MarinerClient) async {
        await synchronize(client, refreshing: true)
    }

    /// Authoritative refresh driven by realtime hints and stream reconnects.
    /// A hint arriving while a refresh (for example active-download polling) is
    /// already in flight waits and runs one trailing follow-up, preserving rows
    /// and errors through the normal refresh path.
    public func refreshIfActive(client: MarinerClient) async {
        repeat {
            guard !isInvalidated, !authExpired, !Task.isCancelled else { return }
            if isLoading || isRefreshing {
                pendingEventRefresh = true
                await waitForSyncIdle()
            } else {
                pendingEventRefresh = false
                await synchronize(client, refreshing: true)
            }
        } while pendingEventRefresh && !isInvalidated && !authExpired && !Task.isCancelled
    }

    private func waitForSyncIdle() async {
        guard isLoading || isRefreshing else { return }
        let waiter = UUID()
        await withCheckedContinuation { continuation in
            if isLoading || isRefreshing {
                syncWaiters[waiter] = continuation
            } else {
                continuation.resume()
            }
        }
    }

    private func resumeSyncWaiters() {
        guard !syncWaiters.isEmpty else { return }
        let waiting = syncWaiters
        syncWaiters.removeAll()
        for continuation in waiting.values {
            continuation.resume()
        }
    }

    private func synchronize(_ client: MarinerClient, refreshing: Bool) async {
        guard !isInvalidated, !isLoading, !isRefreshing else { return }
        isLoading = !refreshing
        isRefreshing = refreshing
        defer {
            isLoading = false
            isRefreshing = false
            resumeSyncWaiters()
        }
        errorMessage = nil
        await restoreLocalCopies()
        let version = revision
        do {
            let records = try await request { try await client.downloads() }
            guard !isInvalidated, version == revision else { return }
            var seen = Set<String>()
            remote = records.filter { accepts($0) && seen.insert($0.id).inserted }
            publish()
            for item in remote where item.isReady && !isSaved(item) {
                guard !isInvalidated, !Task.isCancelled else { return }
                await save(item, client: client)
            }
        } catch { report(error, fallback: AppLanguage.strings.downloads.downloadsFailed) }
    }

    @discardableResult
    public func startDownload(
        itemId: String, title: String, tier: String?, videoCodec: String?,
        subtitleTrackId: String? = nil, hdr: Bool = false, client: MarinerClient
    ) async -> DownloadItem? {
        guard !isInvalidated, !isStartingDownload else { return nil }
        isStartingDownload = true
        defer { isStartingDownload = false }
        return await update(client: client, fallback: AppLanguage.strings.downloads.actionFailed) {
            try await client.requestDownload(itemId: itemId, tier: tier, videoCodec: videoCodec,
                                             subtitleTrackId: subtitleTrackId, hdr: hdr)
        }
    }

    public func cancel(_ download: DownloadItem, client: MarinerClient) async {
        guard !isInvalidated, busyIds.insert(download.id).inserted else { return }
        defer { busyIds.remove(download.id) }
        await update(client: client, fallback: AppLanguage.strings.downloads.actionFailed) {
            try await client.cancelDownload(id: download.id)
        }
    }

    public func retry(_ download: DownloadItem, client: MarinerClient) async {
        guard !isInvalidated, busyIds.insert(download.id).inserted else { return }
        defer { busyIds.remove(download.id) }
        await update(client: client, fallback: AppLanguage.strings.downloads.actionFailed) {
            try await client.retryDownload(id: download.id)
        }
    }

    @discardableResult
    private func update(
        client: MarinerClient,
        fallback: String,
        action: @escaping @Sendable () async throws -> DownloadItem
    ) async -> DownloadItem? {
        guard !isInvalidated else { return nil }
        errorMessage = nil
        await restoreLocalCopies()
        do {
            let item = try await request(action)
            guard !isInvalidated, accepts(item) else { return nil }
            revision += 1
            // Keep action targets in server order between polls.
            if let index = remote.firstIndex(where: { $0.id == item.id }) {
                remote[index] = item
            } else {
                remote.insert(item, at: 0)
            }
            publish()
            if item.isReady { await save(item, client: client) }
            return isInvalidated ? nil : item
        } catch { report(error, fallback: fallback); return nil }
    }

    public func delete(_ download: DownloadItem, client: MarinerClient) async {
        guard !isInvalidated, busyIds.insert(download.id).inserted else { return }
        defer { busyIds.remove(download.id) }
        errorMessage = nil
        do {
            if remote.contains(where: { $0.id == download.id }) {
                try await request { try await client.deleteDownload(id: download.id) }
            }
            guard !isInvalidated else { return }
            revision += 1
            deleted.insert(download.id)
            remote.removeAll { $0.id == download.id }
            let active = transfers[download.id]
            active?.cancel()
            let completed = try? await active?.value
            guard !isInvalidated else { return }
            let targets = Self.deletionTargets(
                existing: copies[download.id],
                completed: completed
            )
            var deletedURLs = Set<URL>()
            for target in targets where deletedURLs.insert(target.url).inserted {
                try await repository.delete(target)
            }
            guard !isInvalidated else { return }
            copies[download.id] = nil
            publish()
        } catch { report(error, fallback: AppLanguage.strings.downloads.deleteFailed) }
    }

    public func localFileName(for download: DownloadItem) -> String {
        OfflineRepository.fileName(download)
    }

    public func save(_ item: DownloadItem, client: MarinerClient) async {
        guard !isInvalidated, restored, accepts(item), item.isReady, !isSaved(item),
              transfers[item.id] == nil else { return }
        errorMessage = nil
        let task = Task { [transfer, repository] in
            try Task.checkCancellation()
            let file = try await transfer(client, item.id)
            return try await repository.commit(file, item: item)
        }
        transfers[item.id] = task
        downloadingIds.insert(item.id)
        defer {
            transfers[item.id] = nil
            downloadingIds.remove(item.id)
        }
        do {
            let copy = try await task.value
            guard !isInvalidated, accepts(item) else { return }
            copies[item.id] = copy
            publish()
        } catch {
            if !deleted.contains(item.id) {
                report(error, fallback: AppLanguage.strings.downloads.actionFailed)
            }
        }
    }

    private func request<Value: Sendable>(_ action: @escaping @Sendable () async throws -> Value) async throws -> Value {
        guard !isInvalidated else { throw CancellationError() }
        try Task.checkCancellation()
        let id = UUID()
        let task = Task {
            try Task.checkCancellation()
            return try await action()
        }
        cancellations[id] = { task.cancel() }
        defer { cancellations[id] = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private func accepts(_ item: DownloadItem) -> Bool {
        !deleted.contains(item.id) && !item.id.isEmpty && !item.mediaItemId.isEmpty
            && (userID == nil || userID == item.userId)
    }

    /// A just-committed transfer is the authoritative copy for this download
    /// id. When it replaced a stale in-memory copy generation, delete the new
    /// copy first and then remove any old physical copy left behind.
    static func deletionTargets(existing: OfflineCopy?, completed: OfflineCopy?) -> [OfflineCopy] {
        guard let completed else { return existing.map { [$0] } ?? [] }
        guard let existing, existing.generation != completed.generation else {
            return existing.map { [$0] } ?? [completed]
        }
        return [completed, existing]
    }

    private func makePlaybackCopy(_ copy: OfflineCopy) -> OfflinePlaybackCopy {
        OfflinePlaybackCopy(
            itemID: copy.item.mediaItemId,
            downloadID: copy.item.id,
            url: copy.url,
            title: copy.item.title,
            resume: playbackState(for: copy),
            generation: copy.generation
        )
    }

    private func playbackState(for copy: OfflineCopy) -> PlaybackState? {
        guard let resume = copy.resume,
              resume.isValid,
              resume.mediaItemId == copy.item.mediaItemId,
              resume.downloadId == copy.item.id
        else { return nil }
        return resume.playbackState
    }

    private func publish() {
        let ids = Set(remote.map(\.id))
        let saved = copies.values.sorted {
            if $0.item.createdAt == $1.item.createdAt { return $0.item.id < $1.item.id }
            return $0.item.createdAt > $1.item.createdAt
        }
        items = remote + saved.map(\.item).filter { !ids.contains($0.id) }
        let preferred = Dictionary(saved.lazy.map { ($0.item.mediaItemId, $0) }, uniquingKeysWith: { first, _ in first })
        preferredDownloadIDs = preferred.mapValues { $0.item.id }
        localFiles = preferred.mapValues(\.url)
        let localCopies = saved.map {
            OfflineLocalCopy(
                downloadID: $0.item.id,
                mediaItemID: $0.item.mediaItemId,
                url: $0.url,
                generation: $0.generation
            )
        }.sorted { $0.downloadID < $1.downloadID }
        if localCopiesSnapshot.isInvalidated != isInvalidated
            || localCopiesSnapshot.copies != localCopies {
            localCopiesSnapshot = OfflineLocalCopiesSnapshot(
                generation: localCopiesSnapshot.generation &+ 1,
                isInvalidated: isInvalidated,
                copies: localCopies
            )
        }
    }

    private func report(_ error: Error, fallback: String = AppLanguage.strings.downloads.downloadsFailed) {
        guard !isInvalidated, !Task.isCancelled, !(error is CancellationError) else { return }
        if let failure = error as? MarinerError {
            if failure == .unauthorized { authExpired = true }
            errorMessage = failure.localizedDescription
        } else {
            errorMessage = fallback
        }
    }
}
