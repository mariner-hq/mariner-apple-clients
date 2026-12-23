import Foundation

extension DownloadsStore {
    /// Prunes automatic attempt markers for items that are no longer ready or
    /// still pending, so a new server preparation can auto-save once later.
    func scheduleAutomaticSaves(for items: [DownloadItem], client: MarinerClient) {
        guard automaticallySavesReadyCopies, !isInvalidated else { return }
        var readyByID: [String: DownloadItem] = [:]
        for item in items where item.isReady && accepts(item) && !isSaved(item) {
            readyByID[item.id] = item
        }
        for index in automaticSaveQueue.indices {
            if let current = readyByID[automaticSaveQueue[index].id] {
                automaticSaveQueue[index] = current
            }
        }
        automaticSaveQueue.removeAll { readyByID[$0.id] == nil }
        let ready = Set(readyByID.values.map {
            AutomaticSaveAttempt(id: $0.id, mediaItemId: $0.mediaItemId)
        })
        let queued = Set(automaticSaveQueue.map {
            AutomaticSaveAttempt(id: $0.id, mediaItemId: $0.mediaItemId)
        })
        let activeIDs = Set(transfers.keys)
        automaticSaveAttempts = automaticSaveAttempts.filter { attempt in
            ready.contains(attempt) || queued.contains(attempt) || activeIDs.contains(attempt.id)
        }
        for item in items where item.isReady && accepts(item) && !isSaved(item) {
            scheduleAutomaticSave(item, client: client)
        }
    }

    /// Enqueues one ready item at most once per attempt identity. Failures and
    /// cancellations stay visible in row state until the viewer explicitly
    /// retries, while repeated listing refreshes cannot cause retry storms.
    func scheduleAutomaticSave(_ item: DownloadItem, client: MarinerClient) {
        guard automaticallySavesReadyCopies, !isInvalidated else { return }
        guard item.isReady else {
            automaticSaveQueue.removeAll { $0.id == item.id }
            if transfers[item.id] == nil {
                automaticSaveAttempts = automaticSaveAttempts.filter { $0.id != item.id }
            }
            return
        }
        guard accepts(item), !isSaved(item), transfers[item.id] == nil else { return }
        let attempt = AutomaticSaveAttempt(id: item.id, mediaItemId: item.mediaItemId)
        if let index = automaticSaveQueue.firstIndex(where: { $0.id == item.id }) {
            automaticSaveQueue[index] = item
            automaticSaveAttempts.insert(attempt)
            return
        }
        guard !automaticSaveAttempts.contains(attempt) else { return }
        automaticSaveAttempts.insert(attempt)
        automaticSaveQueue.append(item)
        startAutomaticSaveDrain(client: client)
    }

    private func startAutomaticSaveDrain(client: MarinerClient) {
        guard automaticSaveTask == nil, !isInvalidated, !automaticSaveQueue.isEmpty else { return }
        automaticSaveTask = Task { [weak self] in
            await self?.drainAutomaticSaves(client: client)
        }
    }

    /// One serial drain keeps automatic ready-copy materialization bounded to
    /// a single transfer without holding listing completion or sync flags.
    private func drainAutomaticSaves(client: MarinerClient) async {
        defer { automaticSaveTask = nil }
        while !Task.isCancelled, !isInvalidated, !automaticSaveQueue.isEmpty {
            let item = automaticSaveQueue.removeFirst()
            guard accepts(item), item.isReady, !isSaved(item), transfers[item.id] == nil else {
                continue
            }
            guard let handle = beginSave(item, client: client) else { continue }
            _ = await finishSave(item, attempt: handle.attempt, task: handle.task)
        }
        if isInvalidated || Task.isCancelled {
            automaticSaveQueue.removeAll()
        }
    }

    /// Cancellation-aware sync waiter. A caller that stops waiting returns
    /// promptly without cancelling the listing refresh it was waiting on.
    func waitForSyncIdle() async {
        guard isLoading || isRefreshing, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isLoading || isRefreshing, !Task.isCancelled {
                    syncWaiters[id] = continuation
                } else {
                    continuation.resume()
                }
            }
        } onCancel: {
            Task { @MainActor in self.removeSyncWaiter(id) }
        }
    }

    private func removeSyncWaiter(_ id: UUID) {
        let waiter = syncWaiters.removeValue(forKey: id)
        waiter?.resume()
    }

    func resumeSyncWaiters() {
        let waiting = syncWaiters
        syncWaiters.removeAll()
        for continuation in waiting.values {
            continuation.resume()
        }
    }
}
