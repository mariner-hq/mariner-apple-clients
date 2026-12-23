import Foundation
import Observation

/// Item-scoped summary of the current saved copies and their playability
/// verdicts. Raw saved-copy lookup stays available for management and export;
/// playback and eligibility use this validated view instead.
public struct OfflineLocalPlaybackSummary: Sendable, Equatable {
    public let playableDownloadID: String?
    public let validation: DownloadPlaybackValidation
    public let isOriginalCopy: Bool
    public let hasSavedCopies: Bool

    public init(
        playableDownloadID: String?,
        validation: DownloadPlaybackValidation,
        isOriginalCopy: Bool,
        hasSavedCopies: Bool
    ) {
        self.playableDownloadID = playableDownloadID
        self.validation = validation
        self.isOriginalCopy = isOriginalCopy
        self.hasSavedCopies = hasSavedCopies
    }
}

/// Cancellation-aware completion signal shared by all callers waiting on one
/// generation-scoped probe. A caller that stops waiting does not cancel the
/// shared probe; store invalidation or copy removal finishes the signal so no
/// waiter hangs on a probe that ignores cancellation.
final class PlaybackProbeCompletionSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var cancelledWaiters: Set<UUID> = []

    func finish() {
        let resuming = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            finished = true
            let continuations = Array(waiters.values)
            waiters.removeAll()
            cancelledWaiters.removeAll()
            return continuations
        }
        for continuation in resuming {
            continuation.resume()
        }
    }

    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    if finished || cancelledWaiters.remove(id) != nil {
                        return true
                    }
                    waiters[id] = continuation
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                if let existing = waiters.removeValue(forKey: id) {
                    return existing
                }
                if !finished {
                    cancelledWaiters.insert(id)
                }
                return nil
            }
            continuation?.resume()
        }
    }
}

extension DownloadsStore {
    static func savedCopyOrder(_ lhs: OfflineCopy, _ rhs: OfflineCopy) -> Bool {
        if lhs.item.createdAt == rhs.item.createdAt {
            return lhs.item.id < rhs.item.id
        }
        return lhs.item.createdAt > rhs.item.createdAt
    }

    func orderedCopies(for itemID: String) -> [OfflineCopy] {
        orderedCopiesByItem[itemID] ?? []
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

    /// Stable identity for one published copy generation. Views use it to run
    /// on-demand playability checks when a copy first appears or is replaced.
    public func localCopyToken(for download: DownloadItem) -> String? {
        guard let copy = copies[download.id],
              copy.item.mediaItemId == download.mediaItemId
        else { return nil }
        return copy.generation.uuidString
    }

    /// Stable token for all saved copies of one item. A copy appearing,
    /// disappearing or being replaced changes the token so a view task runs
    /// once per new copy set instead of on every validation state change.
    public func localCopyToken(for itemID: String) -> String? {
        let matching = orderedCopiesByItem[itemID] ?? []
        guard !matching.isEmpty else { return nil }
        return matching
            .map { "\($0.item.id):\($0.generation.uuidString)" }
            .joined(separator: "|")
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
        guard let copy = copies[download.id],
              copy.item.mediaItemId == download.mediaItemId
        else { return nil }
        return validatedPlayableCopy(copy)
    }

    /// Resolves the newest validated playable local rendition for an item.
    /// Raw saved copies, unsupported files and unchecked bytes never qualify.
    /// An explicit download id targets only that exact copy.
    public func playableLocalCopy(
        for itemID: String,
        downloadID: String? = nil
    ) -> OfflinePlaybackCopy? {
        if let downloadID {
            guard let copy = copies[downloadID],
                  copy.item.mediaItemId == itemID
            else { return nil }
            return validatedPlayableCopy(copy)
        }
        for copy in orderedCopies(for: itemID) {
            if let playable = validatedPlayableCopy(copy) {
                return playable
            }
        }
        return nil
    }

    public func playableLocalDownloadID(
        for itemID: String,
        downloadID: String? = nil
    ) -> String? {
        playableLocalCopy(for: itemID, downloadID: downloadID)?.downloadID
    }

    /// Generation-fenced validated lookup for an already captured playback
    /// capability. Returns nil after deletion, replacement or a lost verdict.
    public func currentPlayableLocalCopy(
        matching copy: OfflinePlaybackCopy
    ) -> OfflinePlaybackCopy? {
        guard let current = copies[copy.downloadID],
              current.generation == copy.generation,
              current.item.mediaItemId == copy.itemID
        else { return nil }
        guard let playable = validatedPlayableCopy(current),
              playable.url == copy.url
        else { return nil }
        trackActivePlaybackCopy(playable)
        return playable
    }

    /// Aggregate validated state used by detail screens for honest checking,
    /// unsupported and failed guidance. A playable rendition always wins.
    public func playbackSummary(for itemID: String) -> OfflineLocalPlaybackSummary? {
        let ordered = orderedCopies(for: itemID)
        guard !ordered.isEmpty else { return nil }
        var firstUnavailable: (DownloadPlaybackValidation, Bool)?
        for copy in ordered {
            let state = playbackValidationState(for: copy.item)
            if state == .playable, validatedPlayableCopy(copy) != nil {
                return OfflineLocalPlaybackSummary(
                    playableDownloadID: copy.item.id,
                    validation: .playable,
                    isOriginalCopy: copy.item.isOriginalLocalCopy,
                    hasSavedCopies: true
                )
            }
            if firstUnavailable == nil,
               state == .checking || state == .unsupported || state == .failed {
                firstUnavailable = (state, copy.item.isOriginalLocalCopy)
            }
        }
        return OfflineLocalPlaybackSummary(
            playableDownloadID: nil,
            validation: firstUnavailable?.0 ?? .notChecked,
            isOriginalCopy: firstUnavailable?.1 ?? false,
            hasSavedCopies: true
        )
    }

    public func itemActionEligibility(
        for item: MediaItem,
        libraryType: String? = nil
    ) -> ItemActionEligibility {
        ItemActionEligibility(
            item: item,
            libraryType: libraryType,
            hasLocalCopy: playableLocalDownloadID(for: item.id) != nil
        )
    }

    public func cardActionEligibility(
        for item: MediaItem,
        libraryType: String? = nil
    ) -> MediaCardActionEligibility {
        let hasLocalCopy = item.missingSince != nil
            && playableLocalDownloadID(for: item.id) != nil
        return item.cardActionEligibility(
            libraryType: libraryType,
            hasLocalCopy: hasLocalCopy
        )
    }

    public func cardActionEligibility(
        for entry: LibraryEntry,
        libraryType: String? = nil
    ) -> MediaCardActionEligibility {
        switch entry {
        case let .movie(item), let .music(item):
            return cardActionEligibility(for: item, libraryType: libraryType)
        case .tv:
            return entry.cardActionEligibility(
                libraryType: libraryType,
                hasLocalCopy: false
            )
        }
    }

    private func validatedPlayableCopy(_ copy: OfflineCopy) -> OfflinePlaybackCopy? {
        // Read the published map before the generation guard so Observation
        // tracks verdict updates even before a publication exists.
        let published = playbackValidationStates[copy.item.id]
        guard published == .playable,
              playbackValidationFences[copy.item.id] == copy.generation,
              let currentCopy = copies[copy.item.id],
              currentCopy.generation == copy.generation,
              currentCopy.item.mediaItemId == copy.item.mediaItemId
        else { return nil }
        let snapshot = makePlaybackCopy(currentCopy)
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

    /// Validates saved copies for one item on demand using the same coalesced
    /// generation-scoped probes. With an explicit download id only that exact
    /// copy is checked; without one, copies are checked newest first and stop
    /// at the first playable rendition. Cancellation and copy-set changes stop
    /// further probes without publishing stale results. Refresh-driven callers
    /// pass `retryingTransientFailure: true` to retry a previous `.failed`
    /// transient probe once while permanent `.unsupported` copies stay
    /// terminal; default callers keep the explicit retry contract.
    public func validatePlaybackIfNeeded(
        for itemID: String,
        downloadID: String? = nil,
        retryingTransientFailure: Bool = false
    ) async {
        guard !isInvalidated, !Task.isCancelled else { return }
        if let downloadID {
            guard let copy = copies[downloadID],
                  copy.item.mediaItemId == itemID
            else { return }
            let generation = copy.generation
            let current = currentPlaybackValidationState(
                downloadID: downloadID,
                generation: generation
            )
            if current == .playable {
                return
            }
            await validatePlayback(
                for: copy.item,
                force: retryingTransientFailure && current == .failed
            )
            guard !isInvalidated, !Task.isCancelled,
                  let current = copies[downloadID],
                  current.generation == generation,
                  current.item.mediaItemId == itemID
            else { return }
            return
        }
        if playableLocalCopy(for: itemID) != nil { return }
        let ordered = orderedCopies(for: itemID)
        guard !ordered.isEmpty else { return }
        let token = localCopyToken(for: itemID)
        guard token != nil else { return }
        for entry in ordered {
            guard !isInvalidated, !Task.isCancelled,
                  localCopyToken(for: itemID) == token
            else { return }
            guard let current = copies[entry.item.id],
                  current.generation == entry.generation,
                  current.item.mediaItemId == itemID
            else { return }
            let state = currentPlaybackValidationState(
                downloadID: current.item.id,
                generation: current.generation
            )
            if state == .playable {
                return
            }
            await validatePlayback(
                for: current.item,
                force: retryingTransientFailure && state == .failed
            )
            guard !isInvalidated, !Task.isCancelled,
                  localCopyToken(for: itemID) == token
            else { return }
            if currentPlaybackValidationState(
                downloadID: current.item.id,
                generation: current.generation
            ) == .playable {
                return
            }
        }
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
                await existing.completionSignal.wait()
                return
            }
            existing.task.cancel()
            existing.completionSignal.finish()
            playbackProbes[download.id] = nil
        }
        let current = currentPlaybackValidationState(
            downloadID: download.id,
            generation: copy.generation
        )
        // Permanent outcomes and cached transient failures are skipped unless
        // the caller explicitly forces a retry.
        if !force, current == .playable || current == .unsupported || current == .failed {
            return
        }
        let attemptID = UUID()
        let signal = PlaybackProbeCompletionSignal()
        publishPlayback(.checking, for: snapshot)
        let probe = playbackProbe
        let url = snapshot.url
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try await probe(url)
        }
        _ = Task { @MainActor [weak self] in
            let result: Result<Bool, Error>
            do {
                result = .success(try await task.value)
            } catch {
                result = .failure(error)
            }
            self?.finishPlaybackProbe(
                downloadID: download.id,
                attemptID: attemptID,
                snapshot: snapshot,
                result: result
            )
            signal.finish()
        }
        playbackProbes[download.id] = PlaybackProbeAttempt(
            id: attemptID,
            snapshot: snapshot,
            task: task,
            completionSignal: signal
        )
        await signal.wait()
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

    func abortPlaybackProbes() {
        for probe in playbackProbes.values {
            probe.task.cancel()
            probe.completionSignal.finish()
        }
        playbackProbes.removeAll()
    }

    func cancelPlaybackProbe(for downloadID: String) {
        guard let probe = playbackProbes.removeValue(forKey: downloadID) else { return }
        probe.task.cancel()
        probe.completionSignal.finish()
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

    /// Every currently published saved rendition with its validated resume
    /// record, ordered newest copy first. Reads only in-memory state.
    public var localPlaybackCopies: [OfflinePlaybackCopy] {
        copies.values.sorted(by: Self.savedCopyOrder).map(makePlaybackCopy)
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
