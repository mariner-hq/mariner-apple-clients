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
    public var errorMessage: String? { operationError ?? listingErrorMessage }
    public private(set) var listingErrorMessage: String?
    private var operationError: String?
    public private(set) var authExpired = false
    public private(set) var downloadingIds: Set<String> = []
    public private(set) var busyIds: Set<String> = []
    public private(set) var isStartingDownload = false
    public private(set) var localFiles: [String: URL] = [:]
    public private(set) var localCopiesSnapshot = OfflineLocalCopiesSnapshot.empty
    /// Device-side save state keyed by download id. Active transfers update
    /// coalesced byte progress here; failed and cancelled saves stay visible
    /// for an explicit retry without changing the server row.
    public private(set) var localTransfers: [String: DownloadLocalTransfer] = [:]
    public private(set) var isInvalidated = false
    public let directory: URL

    typealias Transfer = @Sendable (
        MarinerClient,
        DownloadItem,
        URL,
        @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> Void
    typealias PlaybackProbe = @Sendable (URL) async throws -> Bool

    struct PlaybackProbeAttempt {
        let id: UUID
        let snapshot: OfflinePlaybackCopy
        let task: Task<Bool, Error>
        let completion: Task<Void, Never>
    }

    private let transfer: Transfer
    private let repository: OfflineRepository
    private let userID: String?
    private let automaticallySavesReadyCopies: Bool
    private let transferPolicy: DownloadTransferPolicy
    let playbackProbe: PlaybackProbe
    var copies: [String: OfflineCopy] = [:]
    var orderedCopiesByItem: [String: [OfflineCopy]] = [:]
    var playbackValidationStates: [String: DownloadPlaybackValidation] = [:]
    @ObservationIgnored var playbackValidationFences: [String: UUID] = [:]
    @ObservationIgnored var playbackProbes: [String: PlaybackProbeAttempt] = [:]
    private var pendingLocalItems: [String: DownloadItem] = [:]
    private var preferredDownloadIDs: [String: String] = [:]
    private var remote: [DownloadItem] = []
    private var deleted: Set<String> = []
    private var revision = 0
    /// Mirrors the server's ignore floor and completion threshold so local
    /// resume playback matches online resume semantics.
    private static let offlineResumeFloor = 0.05
    private static let offlineResumeCompletion = 0.95
    @ObservationIgnored private var pendingEventRefresh = false
    @ObservationIgnored private var syncWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var restoration: Task<[OfflineCopy], Error>?
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var restoreFailure: Error?
    @ObservationIgnored private var cancellations: [UUID: () -> Void] = [:]
    @ObservationIgnored private var transfers: [String: Task<OfflineCopy, Error>] = [:]
    @ObservationIgnored private var transferAttempts: [String: UUID] = [:]
    @ObservationIgnored private var lastProgressUpdate: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var purge: Task<Bool, Never>?
    // A rapid re-login must not read an account before its previous purge.
    private static var purges: [URL: (id: UUID, work: Task<Bool, Never>)] = [:]

    public convenience init(directory: URL) {
        self.init(directory: directory, userID: nil)
    }

    public convenience init(serverURL: URL, userID: String) {
        self.init(serverURL: serverURL, userID: userID, base: OfflineDownloads.root)
    }

    convenience init(
        serverURL: URL,
        userID: String,
        base: URL,
        automaticallySavesReadyCopies: Bool = true
    ) {
        self.init(
            directory: OfflineDownloads.accountPath(serverURL: serverURL, userID: userID, in: base),
            userID: userID,
            legacy: OfflineDownloads.legacyPath(serverURL: serverURL, userID: userID, in: base),
            automaticallySavesReadyCopies: automaticallySavesReadyCopies
        )
    }

    init(
        directory: URL,
        userID: String?,
        legacy: URL? = nil,
        automaticallySavesReadyCopies: Bool = true,
        transferPolicy: DownloadTransferPolicy = .standard,
        transferTiming: DownloadTransferTiming = .continuous,
        transfer: Transfer? = nil,
        playbackProbe: PlaybackProbe? = nil
    ) {
        self.directory = directory
        self.userID = userID
        self.automaticallySavesReadyCopies = automaticallySavesReadyCopies
        self.transferPolicy = transferPolicy
        self.playbackProbe = playbackProbe ?? { url in
            try await OfflineMediaProbe.shared.isPlayable(url)
        }
        let policy = transferPolicy
        let timing = transferTiming
        self.transfer = transfer ?? { client, item, destination, progress in
            let expected = item.fileSize.flatMap { $0 > 0 ? $0 : nil }
            if item.isOriginalLocalCopy {
                try await client.streamOriginalItem(
                    itemId: item.mediaItemId,
                    to: destination,
                    expectedBytes: expected,
                    policy: policy,
                    timing: timing,
                    progress: progress
                )
            } else {
                try await client.streamDownloadItem(
                    downloadId: item.id,
                    to: destination,
                    expectedBytes: expected,
                    policy: policy,
                    timing: timing,
                    progress: progress
                )
            }
        }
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
                if self.hasActiveDownloads { await self.poll(client: client) }
            }
        }
    }

    private func poll(client: MarinerClient) async {
        guard !isInvalidated, !isLoading, !isRefreshing else { return }
        await synchronize(client, refreshing: true)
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
        transferAttempts.removeAll()
        lastProgressUpdate.removeAll()
        for probe in playbackProbes.values { probe.task.cancel() }
        playbackProbes.removeAll()
        playbackValidationStates.removeAll()
        playbackValidationFences.removeAll()
        downloadingIds.removeAll()
        localTransfers.removeAll()
        pendingLocalItems.removeAll()
        busyIds.removeAll()
        isStartingDownload = false
        remote.removeAll()
        copies.removeAll()
        publish()
        pendingEventRefresh = false
        isLoading = false
        isRefreshing = false
        operationError = nil
        listingErrorMessage = nil
        authExpired = false
        restoreFailure = nil
        resumeSyncWaiters()
        Task { [repository] in await repository.close() }
    }

    @discardableResult
    public func clearLocalCopies(onVerified: (@MainActor @Sendable (Bool) -> Void)? = nil) -> Task<Bool, Never> {
        if let purge { return purge }
        invalidate()
        let id = UUID()
        let previous = Self.purges[directory]?.work
        let task = Task { [weak self, repository, directory] in
            _ = await previous?.value
            let success = await repository.purge()
            onVerified?(success)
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
            restoreFailure = nil
            for copy in saved { copies[copy.item.id] = copy }
            publish()
        } catch {
            restoreFailure = error
            report(error, fallback: AppLanguage.strings.downloads.downloadsFailed)
        }
        restoration = nil
    }

    private func ensureRestored() async throws {
        if !restored { await restoreLocalCopies() }
        guard restored else { throw restoreFailure ?? MarinerError.invalidResponse }
    }

    func localCopy(for itemId: String, downloadID: String?) -> OfflineCopy? {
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
        guard !isInvalidated else { return }
        if isLoading || isRefreshing {
            pendingEventRefresh = true
            await waitForSyncIdle()
        }
        guard !isInvalidated, !Task.isCancelled else { return }
        pendingEventRefresh = false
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
        await withCheckedContinuation { continuation in
            if isLoading || isRefreshing {
                syncWaiters.append(continuation)
            } else {
                continuation.resume()
            }
        }
    }

    private func resumeSyncWaiters() {
        let waiting = syncWaiters
        syncWaiters.removeAll()
        for continuation in waiting { continuation.resume() }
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
        operationError = nil
        await restoreLocalCopies()
        let version = revision
        do {
            let records = try await request { try await client.downloads() }
            guard !isInvalidated, !Task.isCancelled, version == revision else { return }
            // Only a current listing resolves its error, independent of local failures.
            listingErrorMessage = nil
            var seen = Set<String>()
            remote = records.filter { accepts($0) && seen.insert($0.id).inserted }
            publish()
            if automaticallySavesReadyCopies {
                for item in remote where item.isReady && !isSaved(item) {
                    guard !isInvalidated, !Task.isCancelled else { return }
                    await save(item, client: client)
                }
            }
        } catch { report(error, listing: true) }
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

    /// Starts an unmodified original download owned by the account store. The
    /// returned local record is published immediately so the options sheet and
    /// downloads manager both show device progress without waiting for bytes.
    @discardableResult
    public func startOriginalDownload(
        itemId: String,
        title: String,
        original: DownloadOriginal,
        client: MarinerClient
    ) -> DownloadItem? {
        guard !isInvalidated,
              let item = DownloadItem.localOriginal(
                  itemId: itemId,
                  title: title,
                  original: original,
                  userID: userID ?? ""
              )
        else { return nil }
        guard !busyIds.contains(item.id) else { return pendingLocalItems[item.id] }
        if let existing = copies[item.id], existing.item.mediaItemId == itemId {
            pendingLocalItems.removeValue(forKey: item.id)
            localTransfers.removeValue(forKey: item.id)
            publish()
            return existing.item
        }
        deleted.remove(item.id)
        guard accepts(item) else { return nil }
        if transfers[item.id] != nil {
            return pendingLocalItems[item.id] ?? item
        }
        pendingLocalItems[item.id] = item
        publish()
        guard let handle = beginSave(item, client: client) else {
            pendingLocalItems.removeValue(forKey: item.id)
            publish()
            return nil
        }
        Task { [weak self] in
            _ = await self?.finishSave(item, attempt: handle.attempt, task: handle.task)
        }
        return item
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

    /// Cancels only the device-side save. The prepared server copy stays
    /// available so the viewer can retry the local save or delete the server
    /// job separately.
    public func cancelSave(_ download: DownloadItem) {
        guard !isInvalidated, let task = transfers[download.id] else { return }
        task.cancel()
    }

    @discardableResult
    private func update(
        client: MarinerClient,
        fallback: String,
        action: @escaping @Sendable () async throws -> DownloadItem
    ) async -> DownloadItem? {
        guard !isInvalidated else { return nil }
        operationError = nil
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
            if item.isReady && automaticallySavesReadyCopies {
                saveInBackground(item, client: client)
            }
            return isInvalidated ? nil : item
        } catch { report(error, fallback: fallback); return nil }
    }

    private func saveInBackground(_ item: DownloadItem, client: MarinerClient) {
        guard let handle = beginSave(item, client: client) else { return }
        Task { [weak self] in
            _ = await self?.finishSave(item, attempt: handle.attempt, task: handle.task)
        }
    }

    public func delete(_ download: DownloadItem, client: MarinerClient) async {
        guard !isInvalidated, busyIds.insert(download.id).inserted else { return }
        defer { busyIds.remove(download.id) }
        operationError = nil
        let wasChecking = playbackValidationStates[download.id] == .checking
            || playbackProbes[download.id] != nil
        cancelPlaybackProbe(for: download.id)
        if wasChecking {
            playbackValidationStates.removeValue(forKey: download.id)
            playbackValidationFences.removeValue(forKey: download.id)
        }
        do {
            if remote.contains(where: { $0.id == download.id }) {
                try await request { try await client.deleteDownload(id: download.id) }
            }
            guard !isInvalidated else { return }
            revision += 1
            deleted.insert(download.id)
            remote.removeAll { $0.id == download.id }
            pendingLocalItems.removeValue(forKey: download.id)
            localTransfers.removeValue(forKey: download.id)
            lastProgressUpdate.removeValue(forKey: download.id)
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
            clearPlaybackValidation(for: download.id)
            copies[download.id] = nil
            transferAttempts.removeValue(forKey: download.id)
            downloadingIds.remove(download.id)
            transfers.removeValue(forKey: download.id)
            publish()
        } catch {
            report(error, fallback: AppLanguage.strings.downloads.deleteFailed)
            if wasChecking,
               let latest = items.first(where: { $0.id == download.id }),
               isSaved(latest) {
                Task { [weak self] in
                    await self?.validatePlaybackIfNeeded(for: latest)
                }
            }
        }
    }

    public func localFileName(for download: DownloadItem) -> String {
        OfflineRepository.fileName(download)
    }

    public func save(_ item: DownloadItem, client: MarinerClient) async {
        guard let handle = beginSave(item, client: client) else { return }
        _ = await finishSave(item, attempt: handle.attempt, task: handle.task)
    }

    private func beginSave(
        _ item: DownloadItem,
        client: MarinerClient
    ) -> (attempt: UUID, task: Task<OfflineCopy, Error>)? {
        guard !isInvalidated, accepts(item), item.isReady, !isSaved(item),
              transfers[item.id] == nil else { return nil }
        operationError = nil
        let attempt = UUID()
        transferAttempts[item.id] = attempt
        downloadingIds.insert(item.id)
        let expected = item.fileSize.flatMap { $0 > 0 ? Int64($0) : nil }
        localTransfers[item.id] = DownloadLocalTransfer(
            phase: .saving,
            receivedBytes: 0,
            expectedBytes: expected,
            message: nil
        )
        lastProgressUpdate.removeValue(forKey: item.id)
        let transfer = self.transfer
        let repository = self.repository
        let task = Task<OfflineCopy, Error> { [weak self] in
            try Task.checkCancellation()
            if let self {
                try await self.ensureRestored()
            } else {
                throw CancellationError()
            }
            try Task.checkCancellation()
            let staging = try await repository.makeStagingFile()
            do {
                try Task.checkCancellation()
                let progress: @Sendable (Int64, Int64?) -> Void = { [weak self] received, expected in
                    Task { @MainActor [weak self] in
                        self?.receiveProgress(
                            id: item.id,
                            attempt: attempt,
                            received: received,
                            expected: expected
                        )
                    }
                }
                try await transfer(client, item, staging, progress)
                try Task.checkCancellation()
                let copy = try await repository.commit(staging, item: item)
                return copy
            } catch {
                await repository.discardStagingFile(staging)
                throw error
            }
        }
        transfers[item.id] = task
        return (attempt, task)
    }

    private func finishSave(
        _ item: DownloadItem,
        attempt: UUID,
        task: Task<OfflineCopy, Error>
    ) async -> OfflineCopy? {
        do {
            let copy = try await task.value
            clearTransfer(item.id, attempt: attempt)
            guard !isInvalidated, accepts(item) else { return nil }
            clearPlaybackValidation(for: item.id)
            copies[item.id] = copy
            pendingLocalItems.removeValue(forKey: item.id)
            localTransfers.removeValue(forKey: item.id)
            publish()
            return copy
        } catch {
            clearTransfer(item.id, attempt: attempt)
            guard !isInvalidated, !deleted.contains(item.id), accepts(item) else { return nil }
            let expected = localTransfers[item.id]?.expectedBytes
                ?? item.fileSize.flatMap { $0 > 0 ? Int64($0) : nil }
            let received = localTransfers[item.id]?.receivedBytes ?? 0
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                localTransfers[item.id] = DownloadLocalTransfer(
                    phase: .cancelled,
                    receivedBytes: received,
                    expectedBytes: expected,
                    message: AppLanguage.strings.downloads.saveCancelled
                )
                return nil
            }
            if let failure = error as? MarinerError, failure == .unauthorized {
                authExpired = true
            }
            let message = Self.localizedMessage(
                for: error,
                fallback: AppLanguage.strings.downloads.transferFailed
            )
            localTransfers[item.id] = DownloadLocalTransfer(
                phase: .failed,
                receivedBytes: received,
                expectedBytes: expected,
                message: message
            )
            operationError = message
            return nil
        }
    }

    private func clearTransfer(_ id: String, attempt: UUID) {
        guard transferAttempts[id] == attempt else { return }
        transferAttempts.removeValue(forKey: id)
        transfers.removeValue(forKey: id)
        downloadingIds.remove(id)
        lastProgressUpdate.removeValue(forKey: id)
    }

    private func receiveProgress(
        id: String,
        attempt: UUID,
        received: Int64,
        expected: Int64?
    ) {
        guard !isInvalidated,
              transferAttempts[id] == attempt,
              let current = localTransfers[id],
              current.phase == .saving,
              received >= current.receivedBytes
        else { return }
        let effectiveExpected = expected.flatMap { $0 > 0 ? $0 : nil } ?? current.expectedBytes
        let complete = effectiveExpected.map { received >= $0 } ?? false
        let now = ContinuousClock.now
        if !complete, let last = lastProgressUpdate[id],
           now - last < transferPolicy.progressInterval {
            return
        }
        lastProgressUpdate[id] = now
        localTransfers[id] = DownloadLocalTransfer(
            phase: .saving,
            receivedBytes: received,
            expectedBytes: effectiveExpected,
            message: nil
        )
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

    private func publish() {
        let ids = Set(remote.map(\.id))
        let saved = copies.values.sorted(by: Self.savedCopyOrder)
        orderedCopiesByItem = Dictionary(grouping: saved, by: { $0.item.mediaItemId })
        let savedItems = saved.map(\.item).filter { !ids.contains($0.id) }
        let savedIDs = Set(savedItems.map(\.id))
        let pending = pendingLocalItems.values
            .filter { !ids.contains($0.id) && !savedIDs.contains($0.id) }
            .sorted {
                if $0.createdAt == $1.createdAt { return $0.id < $1.id }
                return $0.createdAt > $1.createdAt
            }
        items = remote + savedItems + pending
        let preferred = Dictionary(saved.lazy.map { ($0.item.mediaItemId, $0) }, uniquingKeysWith: { first, _ in first })
        preferredDownloadIDs = preferred.mapValues { $0.item.id }
        localFiles = preferred.mapValues(\.url)
        let localCopies = saved.map(OfflineLocalCopy.init).sorted { $0.downloadID < $1.downloadID }
        if localCopiesSnapshot.isInvalidated != isInvalidated
            || localCopiesSnapshot.copies != localCopies {
            localCopiesSnapshot = OfflineLocalCopiesSnapshot(
                generation: localCopiesSnapshot.generation &+ 1,
                isInvalidated: isInvalidated,
                copies: localCopies
            )
        }
    }

    private static func localizedMessage(for error: Error, fallback: String) -> String {
        if let failure = error as? MarinerError { return failure.localizedDescription }
        if let failure = error as? DownloadTransferError { return failure.localizedDescription }
        return fallback
    }

    private func report(_ error: Error, fallback: String = AppLanguage.strings.downloads.downloadsFailed,
                        listing: Bool = false) {
        guard !isInvalidated, !Task.isCancelled, !(error is CancellationError) else { return }
        if error as? MarinerError == .unauthorized { authExpired = true }
        let message = Self.localizedMessage(for: error, fallback: fallback)
        if listing { listingErrorMessage = message } else { operationError = message }
    }
}
