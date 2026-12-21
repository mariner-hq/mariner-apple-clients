import CoreGraphics
import Foundation
import ImageIO
import MarinerKit
import SwiftUI

/// Track options for one solo playback session: native AVFoundation audio
/// selection and subtitle discovery, burn-in requests and stale-state fencing.
extension MacPlayerModel {
    @discardableResult
    func selectAudioOption(
        _ id: String,
        state: PlaybackAudioState
    ) -> PlaybackAudioSelectionResult {
        engine.selectAudioOption(id, state: state)
    }

    func selectSubtitle(
        _ id: String?,
        client: MarinerClient,
        state: SubtitleState? = nil
    ) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await burnInController.selectSubtitle(id, itemID: itemId, using: client)
    }

    var canBurnInImageSubtitles: Bool {
        engine.sourceKind == .hls && !isOfflinePlayback
    }

    var requestedBurnSubtitleTrackId: String? {
        engine.requestedBurnSubtitleTrackId
    }

    var isSubtitleBurnInPending: Bool { burnInController.isPending }

    var pendingBurnSubtitleTrackId: String? { burnInController.pendingBurnTrackId }

    var subtitleBurnFailure: SubtitleBurnInFailure? { burnInController.failure }

    func canSelectSubtitleTrack(_ track: SubtitleTrack) -> Bool {
        if track.servable { return true }
        guard subtitleSession.allowsImageBurnInSelection,
              canBurnInImageSubtitles
        else { return false }
        return SubtitleSelection.isVerifiedBurnableImageTrack(track, itemID: itemId)
    }

    func retrySubtitleBurn(client: MarinerClient, state: SubtitleState? = nil) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await burnInController.retry(itemID: itemId, using: client)
    }

    func revertSubtitleBurn(client: MarinerClient, state: SubtitleState? = nil) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await burnInController.revert(itemID: itemId, using: client)
    }

    /// Retries track discovery or the current subtitle track after its failure.
    func retrySubtitles(client: MarinerClient, state: SubtitleState? = nil) async {
        guard !isOfflinePlayback,
              !Task.isCancelled,
              !engine.isTornDown,
              isCurrentSubtitleState(state)
        else { return }
        _ = await subtitleSession.retry(
            using: client,
            preference: subtitlePreference
        )
    }

    func isCurrentSubtitleState(_ state: SubtitleState?) -> Bool {
        guard let state else { return true }
        return state == subtitleState
    }

    func markAuthExpired() {
        guard !engine.isTornDown else { return }
        engine.markAuthExpired()
    }

    var subtitlePreference: SubtitleSelectionPreference {
        SubtitleSelectionPreference(
            settings: settings,
            audioLanguage: activeAudioLanguage
        )
    }

    /// Prefer the effective AVFoundation option for direct/offline playback.
    /// An effective option with an unknown language stays unknown rather than
    /// falling back to technical track zero; technical metadata only fills in
    /// when AVFoundation exposes no effective option.
    private var activeAudioLanguage: String? {
        PlaybackAudioLanguage.subtitleAudioLanguage(
            effectiveOption: engine.selectedAudioOption,
            technicalPrimary: primaryAudioLanguage
        )
    }

    func cancelAudioPreferenceTask() {
        audioPreferenceRevision += 1
        audioPreferenceTask?.cancel()
        audioPreferenceTask = nil
    }

    /// Loads the seek preview manifest once playback is ready and polls while
    /// generation is pending, matching the shared player extras contract.
    func loadTrickplay(itemId: String, client: MarinerClient, generation: Int) async {
        guard isCurrent(generation), !Task.isCancelled else { return }
        do {
            if let manifest = try await client.trickplayManifest(itemId: itemId) {
                guard isCurrent(generation) else { return }
                updateTrickplay(manifest)
            } else if isCurrent(generation) {
                extrasPoller.startTrickplayPolling(
                    itemId: itemId,
                    client: client,
                    onManifest: { [weak self] manifest in
                        guard let self, self.isCurrent(generation) else { return }
                        self.updateTrickplay(manifest)
                    },
                    onUnauthorized: { [weak self] in
                        guard let self, self.isCurrent(generation) else { return }
                        self.engine.markAuthExpired()
                    }
                )
            }
        } catch MarinerError.unauthorized {
            guard isCurrent(generation) else { return }
            engine.markAuthExpired()
        } catch {
            // Trickplay is optional.
        }
    }

    func audioSelectionChanged() {
        guard !isOfflinePlayback, let client, !engine.isTornDown else { return }
        let language = activeAudioLanguage
        guard !hasPublishedSubtitleAudioLanguage || language != lastSubtitleAudioLanguage else {
            return
        }
        hasPublishedSubtitleAudioLanguage = true
        lastSubtitleAudioLanguage = language
        cancelAudioPreferenceTask()
        let revision = audioPreferenceRevision
        let generation = loadGeneration
        let preference = subtitlePreference
        audioPreferenceTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.isCurrent(generation),
                  self.audioPreferenceRevision == revision,
                  !self.isOfflinePlayback,
                  self.activeAudioLanguage == language
            else { return }
            _ = await self.subtitleSession.updatePreference(preference, using: client)
        }
    }
}

// MARK: - Trickplay seek preview

struct MacTrickplaySpriteKey: Hashable, Sendable {
    let namespace: UUID
    let path: String

    fileprivate var storageKey: NSString {
        "\(namespace.uuidString)|\(path)" as NSString
    }
}

struct MacTrickplayDecodedSprite: @unchecked Sendable {
    let image: CGImage
    let cost: Int
}

enum MacTrickplayPreviewCrop {
    static func croppedImage(
        from sprite: CGImage,
        manifest: TrickplayManifest,
        seconds: Double
    ) -> CGImage? {
        guard manifest.thumbWidth > 0, manifest.thumbHeight > 0,
              let frame = manifest.frame(at: seconds)
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: sprite.width, height: sprite.height)
        let requested = CGRect(
            x: frame.x,
            y: frame.y,
            width: manifest.thumbWidth,
            height: manifest.thumbHeight
        )
        guard bounds.contains(requested) else { return nil }
        return sprite.cropping(to: requested)
    }
}

private final class MacCachedTrickplaySprite {
    let image: CGImage

    init(_ image: CGImage) {
        self.image = image
    }
}

private enum MacTrickplaySpriteLoadOutcome: Sendable {
    case loaded(MacTrickplayDecodedSprite)
    case unavailable
    case unauthorized
    case cancelled
}

private final class MacTrickplaySpriteJob: @unchecked Sendable {
    let id = UUID()
    var task: Task<MacTrickplaySpriteLoadOutcome, Never>?
    var waiters: [UUID: CheckedContinuation<MacTrickplaySpriteLoadOutcome, Never>] = [:]
}

private actor MacTrickplaySpriteDecoder {
    private let maxSourcePixels: Int64

    init(maxSourcePixels: Int) {
        self.maxSourcePixels = Int64(max(maxSourcePixels, 0))
    }

    func decode(_ data: Data) -> MacTrickplayDecodedSprite? {
        guard !Task.isCancelled, !data.isEmpty else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?,
              let widthNumber = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let heightNumber = properties[kCGImagePropertyPixelHeight] as? NSNumber
        else { return nil }
        let width = widthNumber.int64Value
        let height = heightNumber.int64Value
        guard width > 0, height > 0 else { return nil }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels > 0, pixels <= maxSourcePixels else { return nil }
        guard !Task.isCancelled else { return nil }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            return nil
        }
        let (cost, costOverflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        guard !costOverflow, cost > 0 else { return nil }
        return MacTrickplayDecodedSprite(image: image, cost: cost)
    }
}

/// Bounded trickplay sprite decoding: a 32 MiB payload ceiling, a 64 million
/// source-pixel ceiling, serialized off-main decode, in-flight deduplication
/// and a cost-bounded cache scoped by client namespace and sprite path. One
/// cancelled waiter returns promptly without cancelling the shared fetch while
/// other waiters remain; only the last waiter leaving cancels the load.
@MainActor
final class MacTrickplaySpriteLoader {
    static let defaultMaxDecodedPixels = 64_000_000
    static let defaultCacheCostLimit = 64 * 1024 * 1024

    private let cache = NSCache<NSString, MacCachedTrickplaySprite>()
    private let decoder: MacTrickplaySpriteDecoder
    private let maxPayloadBytes: Int
    private let cacheCostLimit: Int
    private var inFlight: [MacTrickplaySpriteKey: MacTrickplaySpriteJob] = [:]

    init(
        maxDecodedPixels: Int = MacTrickplaySpriteLoader.defaultMaxDecodedPixels,
        cacheCostLimit: Int = MacTrickplaySpriteLoader.defaultCacheCostLimit,
        maxPayloadBytes: Int = MarinerClient.maxSpriteBytes
    ) {
        decoder = MacTrickplaySpriteDecoder(maxSourcePixels: maxDecodedPixels)
        self.maxPayloadBytes = max(0, maxPayloadBytes)
        self.cacheCostLimit = max(0, cacheCostLimit)
        cache.totalCostLimit = max(0, cacheCostLimit)
    }

    /// Compatibility entry point: non-expiry failures degrade to no preview.
    func image(
        for key: MacTrickplaySpriteKey,
        loader: @escaping @Sendable () async throws -> Data
    ) async -> CGImage? {
        (try? await loadImage(for: key, loader: loader)) ?? nil
    }

    /// Loads a decoded sprite, throwing `MarinerError.unauthorized` so the
    /// player can expire the session while other failures show no preview.
    func loadImage(
        for key: MacTrickplaySpriteKey,
        loader: @escaping @Sendable () async throws -> Data
    ) async throws -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cache.object(forKey: key.storageKey) {
            return cached.image
        }
        let job: MacTrickplaySpriteJob
        if let existing = inFlight[key] {
            job = existing
        } else {
            let newJob = MacTrickplaySpriteJob()
            let decoder = self.decoder
            let maxPayloadBytes = self.maxPayloadBytes
            let task = Task.detached(priority: .utility) { () -> MacTrickplaySpriteLoadOutcome in
                do {
                    try Task.checkCancellation()
                    let data = try await loader()
                    try Task.checkCancellation()
                    guard !data.isEmpty, data.count <= maxPayloadBytes else { return .unavailable }
                    guard let sprite = await decoder.decode(data) else { return .unavailable }
                    return .loaded(sprite)
                } catch let error as MarinerError where error.isUnauthorized {
                    return .unauthorized
                } catch is CancellationError {
                    return .cancelled
                } catch {
                    return .unavailable
                }
            }
            newJob.task = task
            inFlight[key] = newJob
            job = newJob
            Task { @MainActor [weak self] in
                let outcome = await task.value
                self?.finish(key: key, jobID: newJob.id, outcome: outcome)
            }
        }
        let waiterID = UUID()
        let jobID = job.id
        let outcome: MacTrickplaySpriteLoadOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .cancelled)
                } else {
                    job.waiters[waiterID] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(waiterID, key: key, jobID: jobID)
            }
        }
        guard !Task.isCancelled else { return nil }
        switch outcome {
        case let .loaded(sprite):
            return sprite.image
        case .unauthorized:
            throw MarinerError.unauthorized
        case .unavailable, .cancelled:
            return nil
        }
    }

    private func finish(
        key: MacTrickplaySpriteKey,
        jobID: UUID,
        outcome: MacTrickplaySpriteLoadOutcome
    ) {
        guard let job = inFlight[key], job.id == jobID else { return }
        inFlight[key] = nil
        let waiters = Array(job.waiters.values)
        job.waiters.removeAll()
        if case let .loaded(sprite) = outcome, sprite.cost <= cacheCostLimit {
            cache.setObject(
                MacCachedTrickplaySprite(sprite.image),
                forKey: key.storageKey,
                cost: sprite.cost
            )
        }
        for waiter in waiters {
            waiter.resume(returning: outcome)
        }
    }

    private func cancelWaiter(
        _ waiterID: UUID,
        key: MacTrickplaySpriteKey,
        jobID: UUID
    ) {
        guard let job = inFlight[key], job.id == jobID else { return }
        let waiter = job.waiters.removeValue(forKey: waiterID)
        if job.waiters.isEmpty {
            inFlight[key] = nil
            job.task?.cancel()
        }
        waiter?.resume(returning: .cancelled)
    }
}

private struct MacLoadedTrickplaySprite {
    let key: MacTrickplaySpriteKey
    let image: CGImage
}

/// Crops one trickplay frame from the authenticated sprite sheet while the
/// viewer scrubs. Sprite bytes are fetched only when a preview is requested,
/// and an unauthorized sprite fetch reports expiry through the player.
struct MacTrickplayPreviewView: View {
    let manifest: TrickplayManifest
    let client: MarinerClient
    let seconds: Double
    let loader: MacTrickplaySpriteLoader
    var onUnauthorized: () -> Void = {}
    @State private var sprite: MacLoadedTrickplaySprite?

    private var key: MacTrickplaySpriteKey {
        MacTrickplaySpriteKey(namespace: client.cacheNamespace, path: manifest.spriteUrl)
    }

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerHigh
            if let sprite, sprite.key == key,
               let cropped = MacTrickplayPreviewCrop.croppedImage(
                   from: sprite.image,
                   manifest: manifest,
                   seconds: seconds
               ) {
                Image(decorative: cropped, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .task(id: key) {
            await loadSprite()
        }
        .accessibilityHidden(true)
    }

    private func loadSprite() async {
        guard !Task.isCancelled else { return }
        let key = key
        let path = manifest.spriteUrl
        let client = client
        do {
            let loaded = try await loader.loadImage(for: key) {
                try await client.trickplaySpriteData(path: path)
            }
            guard !Task.isCancelled else { return }
            sprite = loaded.map { MacLoadedTrickplaySprite(key: key, image: $0) }
        } catch MarinerError.unauthorized {
            guard !Task.isCancelled else { return }
            onUnauthorized()
        } catch {
        }
    }
}
