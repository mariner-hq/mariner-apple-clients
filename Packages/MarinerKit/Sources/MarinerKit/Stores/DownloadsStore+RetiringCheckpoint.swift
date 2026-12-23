import Foundation

struct OutgoingCheckpointAuthorization: Sendable {
    let copy: OfflineCopy
    let epoch: UInt64
    let token: UUID
}

extension DownloadsStore {
    /// Captures the active playback copy for an explicit sign-out. Must be
    /// followed synchronously by `invalidate()`; ordinary invalidation never
    /// authorizes a late write.
    func prepareOutgoingCheckpoint() {
        if let pending = pendingOutgoingCheckpoint {
            OfflineDirectoryLedger.shared.endOutgoingCheckpoint(
                in: directory,
                token: pending.token
            )
            pendingOutgoingCheckpoint = nil
        }
        guard !isInvalidated,
              let active = activePlaybackCopy,
              let current = copies[active.downloadID],
              current.generation == active.generation,
              current.item.mediaItemId == active.itemID,
              current.url == active.url
        else { return }
        let checkpoint = OfflineDirectoryLedger.shared.beginOutgoingCheckpoint(
            in: directory
        )
        pendingOutgoingCheckpoint = OutgoingCheckpointAuthorization(
            copy: current,
            epoch: checkpoint.epoch,
            token: checkpoint.token
        )
    }

    func trackActivePlaybackCopy(_ copy: OfflinePlaybackCopy) {
        guard !isInvalidated else { return }
        activePlaybackCopy = copy
    }

    /// Ends the one-shot retiring checkpoint window once teardown finishes or
    /// its bounded sign-out deadline expires. Any later writer is rejected.
    func finishOutgoingCheckpoint() {
        if let pending = pendingOutgoingCheckpoint {
            OfflineDirectoryLedger.shared.endOutgoingCheckpoint(
                in: directory,
                token: pending.token
            )
        }
        if let outgoing = outgoingCheckpoint {
            OfflineDirectoryLedger.shared.endOutgoingCheckpoint(
                in: directory,
                token: outgoing.token
            )
        }
        pendingOutgoingCheckpoint = nil
        outgoingCheckpoint = nil
        outgoingCheckpointConsumed = false
        activePlaybackCopy = nil
    }

    /// Shared implementation for local resume writes. The captured copy
    /// generation fences stale writers after delete or resave, and is checked
    /// again after the repository await before the published copy is updated.
    /// After explicit sign-out revocation, only the single final write for the
    /// authorized active copy can complete while its bounded window, open
    /// token and directory epoch remain current; it never republishes state.
    func saveLocalResumeCheckpoint(
        for copy: OfflinePlaybackCopy,
        position: Double,
        duration: Double
    ) async -> Bool {
        guard position.isFinite,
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
        if isInvalidated {
            guard PlaybackProgressScope.isFinalWrite,
                  let authorization = outgoingCheckpoint,
                  !outgoingCheckpointConsumed,
                  authorization.copy.generation == copy.generation,
                  authorization.copy.item.id == copy.downloadID,
                  authorization.copy.item.mediaItemId == copy.itemID,
                  authorization.copy.url == copy.url
            else { return false }
            outgoingCheckpointConsumed = true
            defer {
                OfflineDirectoryLedger.shared.endOutgoingCheckpoint(
                    in: directory,
                    token: authorization.token
                )
            }
            do {
                _ = try await repository.saveRetiringResume(
                    record,
                    copy: authorization.copy,
                    authorizedEpoch: authorization.epoch,
                    authorizedToken: authorization.token
                )
                return true
            } catch {
                offlineResumeLog(error)
                return false
            }
        }
        guard let active = copies[copy.downloadID],
              active.generation == copy.generation,
              active.item.mediaItemId == copy.itemID
        else { return false }
        if !PlaybackProgressScope.isFinalWrite {
            activePlaybackCopy = copy
        }
        do {
            let saved = try await repository.saveResume(record, copy: active)
            guard !isInvalidated,
                  let latest = copies[copy.downloadID],
                  latest.generation == copy.generation,
                  latest.item.mediaItemId == copy.itemID
            else { return false }
            var updated = latest
            updated.resume = saved
            copies[copy.downloadID] = updated
            localResumeRevision &+= 1
            return true
        } catch {
            offlineResumeLog(error)
            return false
        }
    }

    private func offlineResumeLog(_ error: Error) {
        if !(error is CancellationError), !(error is StaleOfflineCopy) {
            MarinerLog.downloads.error("Saving offline resume failed")
        }
    }
}
