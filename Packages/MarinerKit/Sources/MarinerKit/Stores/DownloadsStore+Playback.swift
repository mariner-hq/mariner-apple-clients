import Foundation
import Observation

extension DownloadsStore {
    /// Stable identity for one published copy generation. Views use it to run
    /// on-demand playability checks when a copy first appears or is replaced.
    public func localCopyToken(for download: DownloadItem) -> String? {
        guard let copy = copies[download.id],
              copy.item.mediaItemId == download.mediaItemId
        else { return nil }
        return copy.generation.uuidString
    }

    /// Published playability for the exact current copy generation. A stale
    /// verdict from a deleted or replaced copy can never leak into a new row.
    public func playbackValidationState(
        for download: DownloadItem
    ) -> DownloadPlaybackValidation {
        // Read the published map before the fence guard so Observation tracks
        // state updates even when no verdict exists for this generation yet.
        let published = playbackValidationStates[download.id]
        guard let copy = copies[download.id],
              copy.item.mediaItemId == download.mediaItemId,
              playbackValidationFences[download.id] == copy.generation
        else { return .notChecked }
        return published ?? .notChecked
    }

    /// Current file URL for this exact row after generation fencing, for
    /// actions such as staging an export copy.
    public func currentLocalFileURL(for download: DownloadItem) -> URL? {
        guard let copy = copies[download.id],
              copy.item.mediaItemId == download.mediaItemId
        else { return nil }
        let snapshot = makePlaybackCopy(copy)
        guard let current = currentLocalCopy(matching: snapshot),
              current.url == snapshot.url
        else { return nil }
        return current.url
    }

    /// Returns a current validated local copy for an action, or nil when the
    /// bytes have not been proven playable for this exact generation.
    public func playableLocalCopy(for download: DownloadItem) -> OfflinePlaybackCopy? {
        guard playbackValidationState(for: download) == .playable,
              let copy = copies[download.id],
              copy.item.mediaItemId == download.mediaItemId
        else { return nil }
        let snapshot = makePlaybackCopy(copy)
        guard let current = currentLocalCopy(matching: snapshot),
              current.url == snapshot.url
        else { return nil }
        return current
    }

    /// Runs the shared off-main probe once per copy generation on demand.
    /// Concurrent callers for the same generation coalesce onto one probe; no
    /// probes start at launch or restore.
    public func validatePlaybackIfNeeded(for download: DownloadItem) async {
        await validatePlayback(for: download, force: false)
    }

    /// Explicit retry after a transient probe failure.
    public func retryPlaybackValidation(for download: DownloadItem) async {
        await validatePlayback(for: download, force: true)
    }

    private func validatePlayback(for download: DownloadItem, force: Bool) async {
        guard !isInvalidated, !Task.isCancelled,
              let copy = copies[download.id],
              copy.item.mediaItemId == download.mediaItemId
        else { return }
        let snapshot = makePlaybackCopy(copy)
        if let existing = playbackProbes[download.id] {
            if existing.snapshot.generation == snapshot.generation,
               existing.snapshot.itemID == snapshot.itemID,
               existing.snapshot.url == snapshot.url {
                _ = try? await existing.task.value
                return
            }
            existing.task.cancel()
            playbackProbes[download.id] = nil
        }
        let current = currentPlaybackValidationState(
            downloadID: download.id,
            generation: copy.generation
        )
        if !force, current == .playable || current == .unsupported || current == .failed {
            return
        }
        let attemptID = UUID()
        publishPlayback(.checking, for: snapshot)
        let probe = playbackProbe
        let url = snapshot.url
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try await probe(url)
        }
        playbackProbes[download.id] = PlaybackProbeAttempt(
            id: attemptID,
            snapshot: snapshot,
            task: task
        )
        do {
            let playable = try await task.value
            finishPlaybackProbe(
                downloadID: download.id,
                attemptID: attemptID,
                snapshot: snapshot,
                result: .success(playable)
            )
        } catch {
            finishPlaybackProbe(
                downloadID: download.id,
                attemptID: attemptID,
                snapshot: snapshot,
                result: .failure(error)
            )
        }
    }

    private func currentPlaybackValidationState(
        downloadID: String,
        generation: UUID
    ) -> DownloadPlaybackValidation {
        guard let copy = copies[downloadID], copy.generation == generation,
              playbackValidationFences[downloadID] == generation
        else { return .notChecked }
        return playbackValidationStates[downloadID] ?? .notChecked
    }

    private func publishPlayback(
        _ state: DownloadPlaybackValidation,
        for snapshot: OfflinePlaybackCopy
    ) {
        guard !isInvalidated,
              let current = currentLocalCopy(matching: snapshot),
              current.url == snapshot.url
        else { return }
        playbackValidationFences[snapshot.downloadID] = snapshot.generation
        playbackValidationStates[snapshot.downloadID] = state
    }

    private func finishPlaybackProbe(
        downloadID: String,
        attemptID: UUID,
        snapshot: OfflinePlaybackCopy,
        result: Result<Bool, Error>
    ) {
        guard let active = playbackProbes[downloadID], active.id == attemptID else { return }
        playbackProbes[downloadID] = nil
        guard !isInvalidated,
              let current = currentLocalCopy(matching: snapshot),
              current.url == snapshot.url
        else { return }
        let state: DownloadPlaybackValidation
        switch result {
        case let .success(playable):
            state = playable ? .playable : .unsupported
        case .failure:
            state = .failed
        }
        publishPlayback(state, for: snapshot)
    }

    func cancelPlaybackProbe(for downloadID: String) {
        playbackProbes.removeValue(forKey: downloadID)?.task.cancel()
    }

    func clearPlaybackValidation(for downloadID: String) {
        cancelPlaybackProbe(for: downloadID)
        playbackValidationStates.removeValue(forKey: downloadID)
        playbackValidationFences.removeValue(forKey: downloadID)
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

    func makePlaybackCopy(_ copy: OfflineCopy) -> OfflinePlaybackCopy {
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
}
