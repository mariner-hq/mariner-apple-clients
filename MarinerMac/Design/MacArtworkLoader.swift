import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MarinerKit
import SwiftUI

/// Downsample targets for macOS artwork. Cards and rails decode at a smaller
/// ceiling than cinematic backdrops, mirroring the shared iOS pipeline.
enum MacArtworkRendition: String, Sendable, Hashable, CaseIterable {
    case thumbnail
    case poster
    case card
    case backdrop

    var maxPixel: Int? {
        switch self {
        case .thumbnail: 192
        case .poster: 560
        case .card: 800
        case .backdrop: 1920
        }
    }

    /// Standard poster cards fit within the poster ceiling on Retina displays;
    /// large-text and landscape cards can span wider columns and keep the card
    /// ceiling so accessibility and wide layouts stay sharp.
    static func posterCard(
        isAccessibilitySize: Bool,
        usesLandscapeCards: Bool
    ) -> MacArtworkRendition {
        if isAccessibilitySize || usesLandscapeCards {
            return .card
        }
        return .poster
    }
}

struct MacArtworkKey: Hashable, Sendable {
    let namespace: UUID
    let rendition: MacArtworkRendition
    private let digest: String

    init(namespace: UUID, path: String, rendition: MacArtworkRendition = .card) {
        self.namespace = namespace
        self.rendition = rendition
        digest = Data(SHA256.hash(data: Data(path.utf8))).base64EncodedString()
    }

    fileprivate var storageKey: NSString {
        "\(namespace.uuidString)|\(rendition.rawValue)|\(digest)" as NSString
    }
}

struct MacDecodedArtwork: @unchecked Sendable {
    let image: CGImage
    let cost: Int
}

private enum MacArtworkResult: Sendable {
    case loaded(MacDecodedArtwork)
    case retry(Duration)
    case unavailable
}

private actor MacArtworkWaiter {
    private var continuation: CheckedContinuation<MacArtworkResult, Never>?
    private var result: MacArtworkResult?

    func wait() async -> MacArtworkResult {
        await withCheckedContinuation { continuation in
            if let result {
                continuation.resume(returning: result)
            } else {
                self.continuation = continuation
            }
        }
    }

    func resolve(_ outcome: MacArtworkResult) {
        guard result == nil else { return }
        result = outcome
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}

private enum MacArtworkPriority: Int, Sendable, Comparable {
    case normal = 0
    case high = 1

    static func < (lhs: MacArtworkPriority, rhs: MacArtworkPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// Cinema spotlights fetch a backdrop before the poster rails; when the
    /// bounded window is full that work jumps ahead of queued cards.
    static func defaultPriority(for rendition: MacArtworkRendition) -> MacArtworkPriority {
        switch rendition {
        case .backdrop: .high
        case .thumbnail, .poster, .card: .normal
        }
    }

    var taskPriority: TaskPriority {
        switch self {
        case .high: .userInitiated
        case .normal: .medium
        }
    }
}

@MainActor
private final class MacArtworkLoadJob {
    let id = UUID()
    let key: MacArtworkKey
    let loader: @Sendable () async throws -> Data
    var priority: MacArtworkPriority
    var task: Task<Void, Never>?
    var waiters: [UUID: MacArtworkWaiter] = [:]
    var started = false

    init(
        key: MacArtworkKey,
        priority: MacArtworkPriority,
        loader: @escaping @Sendable () async throws -> Data
    ) {
        self.key = key
        self.priority = priority
        self.loader = loader
    }
}

private final class MacCachedArtwork: @unchecked Sendable {
    let image: CGImage

    init(_ image: CGImage) {
        self.image = image
    }
}

/// Main-actor bookkeeping makes account switches synchronous and immediate.
/// Network and decode work runs off the main actor through a bounded
/// priority window (ten slots by default), independent concurrent decoders,
/// in-flight deduplication and a cost-bounded cache. Spotlight backdrops are
/// prioritized ahead of queued rail cards. Switching login identity fences
/// callbacks, resolves old waiters nil, clears the cache and cancels old tasks;
/// running slots stay occupied until their tasks exit so non-cooperative work
/// cannot widen the window.
@MainActor
final class MacArtworkLoader {
    static let shared = MacArtworkLoader()
    static let defaultMaxConcurrentLoads = 10
    static let defaultMaxDecodedPixels = 64_000_000
    static let defaultCacheCostLimit = 64 * 1024 * 1024
    static let defaultCacheCountLimit = 300

    private let cache = NSCache<NSString, MacCachedArtwork>()
    private let decoder: any MacArtworkDecoding
    private let maxConcurrentLoads: Int
    private let maxPayloadBytes: Int
    private let cacheCostLimit: Int
    private let waitForRetry: @Sendable (Duration) async throws -> Void
    private let onWaiterCountChange: (@MainActor @Sendable (MacArtworkKey, Int) -> Void)?
    private var activeNamespace: UUID?
    private var pending: [MacArtworkKey: MacArtworkLoadJob] = [:]
    private var running: [UUID: MacArtworkLoadJob] = [:]
    private var queue: [MacArtworkLoadJob] = []

    init(
        namespace: UUID? = nil,
        maxConcurrentLoads: Int = MacArtworkLoader.defaultMaxConcurrentLoads,
        maxDecodedPixels: Int = MacArtworkLoader.defaultMaxDecodedPixels,
        cacheCostLimit: Int = MacArtworkLoader.defaultCacheCostLimit,
        cacheCountLimit: Int = MacArtworkLoader.defaultCacheCountLimit,
        maxPayloadBytes: Int = MarinerClient.maxArtworkBytes,
        decoder: (any MacArtworkDecoding)? = nil,
        waitForRetry: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onWaiterCountChange: (@MainActor @Sendable (MacArtworkKey, Int) -> Void)? = nil
    ) {
        activeNamespace = namespace
        self.maxConcurrentLoads = max(1, maxConcurrentLoads)
        self.maxPayloadBytes = max(0, maxPayloadBytes)
        self.cacheCostLimit = max(0, cacheCostLimit)
        self.waitForRetry = waitForRetry
        self.onWaiterCountChange = onWaiterCountChange
        self.decoder = decoder ?? MacArtworkDecoder(maxSourcePixels: maxDecodedPixels)
        cache.countLimit = max(0, cacheCountLimit)
        cache.totalCostLimit = max(0, cacheCostLimit)
    }

    var activeLoadCount: Int { running.count }
    var queuedLoadCount: Int { queue.count }
    var activeSessionNamespace: UUID? { activeNamespace }

    /// Synchronous cache lookup for the active account so remounted artwork
    /// (for example a Home rail scrolling back into view) renders the decoded
    /// image on its first frame instead of flashing the placeholder.
    func cachedImage(for key: MacArtworkKey) -> CGImage? {
        guard activeNamespace == key.namespace else { return nil }
        return cache.object(forKey: key.storageKey)?.image
    }

    func setSession(_ namespace: UUID?) {
        guard activeNamespace != namespace else { return }
        activeNamespace = namespace
        let pendingJobs = Array(pending.values)
        pending.removeAll()
        queue.removeAll()
        cache.removeAllObjects()
        for job in pendingJobs {
            let waiters = Array(job.waiters.values)
            job.waiters.removeAll()
            notifyWaiterCount(for: job.key)
            for waiter in waiters {
                Task { await waiter.resolve(.unavailable) }
            }
        }
        // Running jobs keep their slot until their task actually exits, even
        // after cancellation. Pending entries are already gone, which fences
        // all late callbacks from the previous account.
        for job in running.values {
            job.task?.cancel()
        }
    }

    func image(
        for key: MacArtworkKey,
        loader: @escaping @Sendable () async throws -> Data
    ) async -> CGImage? {
        for attempt in 0...1 {
            guard activeNamespace == key.namespace, !Task.isCancelled else { return nil }
            if let cached = cache.object(forKey: key.storageKey) { return cached.image }
            let result = await enqueue(key, loader: loader)
            guard activeNamespace == key.namespace, !Task.isCancelled else { return nil }
            switch result {
            case let .loaded(artwork):
                return artwork.image
            case let .retry(delay) where attempt == 0:
                do {
                    try await waitForRetry(delay)
                } catch {
                    return nil
                }
            case .retry, .unavailable:
                return nil
            }
        }
        return nil
    }

    /// Fetches authenticated artwork bytes through the shared client boundary,
    /// then decodes and caches the result for the client's account namespace.
    func image(for key: MacArtworkKey, path: String, client: MarinerClient) async -> CGImage? {
        await image(for: key) {
            try await client.fetchImageData(path: path)
        }
    }

    private func enqueue(
        _ key: MacArtworkKey,
        loader: @escaping @Sendable () async throws -> Data
    ) async -> MacArtworkResult {
        let priority = MacArtworkPriority.defaultPriority(for: key.rendition)
        let job: MacArtworkLoadJob
        if let existing = pending[key] {
            job = existing
            if priority > existing.priority {
                existing.priority = priority
            }
        } else {
            let newJob = MacArtworkLoadJob(key: key, priority: priority, loader: loader)
            pending[key] = newJob
            queue.append(newJob)
            job = newJob
        }
        let waiterID = UUID()
        let jobID = job.id
        let waiter = MacArtworkWaiter()
        job.waiters[waiterID] = waiter
        notifyWaiterCount(for: key)
        pump()
        return await withTaskCancellationHandler {
            await waiter.wait()
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiterCancelled(jobID: jobID, waiterID: waiterID, key: key)
            }
        }
    }

    private func start(_ job: MacArtworkLoadJob) {
        job.started = true
        let jobID = job.id
        let key = job.key
        let loader = job.loader
        let decoder = decoder
        let maxPayloadBytes = maxPayloadBytes
        let taskPriority = job.priority.taskPriority
        running[jobID] = job
        job.task = Task.detached(priority: taskPriority) { [weak self] in
            let result = await Self.load(
                key: key,
                loader: loader,
                decoder: decoder,
                maxPayloadBytes: maxPayloadBytes
            )
            await self?.finish(
                jobID: jobID,
                key: key,
                outcome: Task.isCancelled ? .unavailable : result
            )
        }
    }

    private func finish(jobID: UUID, key: MacArtworkKey, outcome: MacArtworkResult) {
        guard let job = running.removeValue(forKey: jobID) else { return }
        if pending[key]?.id == jobID {
            pending[key] = nil
            if case let .loaded(decoded) = outcome, decoded.cost <= cacheCostLimit {
                cache.setObject(MacCachedArtwork(decoded.image), forKey: key.storageKey, cost: decoded.cost)
            }
            let waiters = Array(job.waiters.values)
            job.waiters.removeAll()
            notifyWaiterCount(for: key)
            for waiter in waiters {
                Task { await waiter.resolve(outcome) }
            }
        }
        pump()
    }

    private func waiterCancelled(jobID: UUID, waiterID: UUID, key: MacArtworkKey) {
        guard let job = pending[key], job.id == jobID,
              let waiter = job.waiters.removeValue(forKey: waiterID)
        else { return }
        if job.waiters.isEmpty {
            pending[key] = nil
            if job.started {
                job.task?.cancel()
            } else {
                queue.removeAll { $0.id == jobID }
            }
        }
        notifyWaiterCount(for: key)
        Task { await waiter.resolve(.unavailable) }
    }

    private func notifyWaiterCount(for key: MacArtworkKey) {
        onWaiterCountChange?(key, pending[key]?.waiters.count ?? 0)
    }

    private func pump() {
        while running.count < maxConcurrentLoads, let index = nextQueuedIndex() {
            let job = queue.remove(at: index)
            guard pending[job.key]?.id == job.id else { continue }
            start(job)
        }
    }

    private func nextQueuedIndex() -> Int? {
        guard !queue.isEmpty else { return nil }
        var best = 0
        for index in queue.indices.dropFirst() where queue[index].priority > queue[best].priority {
            best = index
        }
        return best
    }

    private nonisolated static func load(
        key: MacArtworkKey,
        loader: @escaping @Sendable () async throws -> Data,
        decoder: any MacArtworkDecoding,
        maxPayloadBytes: Int
    ) async -> MacArtworkResult {
        do {
            try Task.checkCancellation()
            let data = try await loader()
            try Task.checkCancellation()
            guard !data.isEmpty, data.count <= maxPayloadBytes,
                  let decoded = await decoder.decode(data, rendition: key.rendition)
            else { return .unavailable }
            return .loaded(decoded)
        } catch MarinerError.transport {
            return .retry(.seconds(2))
        } catch let MarinerError.rateLimited(seconds), let MarinerError.unavailable(seconds) {
            let delay = max(2, seconds ?? 5)
            return delay <= 60 ? .retry(.seconds(delay)) : .unavailable
        } catch {
            return .unavailable
        }
    }
}

extension EnvironmentValues {
    /// Optional account-scoped loader override for hosted rendering and
    /// previews; production views use the shared loader when unset.
    @Entry var macArtworkLoader: MacArtworkLoader?
}

protocol MacArtworkDecoding: Sendable {
    func decode(_ data: Data, rendition: MacArtworkRendition) async -> MacDecodedArtwork?
}

/// Stateless ImageIO downsampler. Each active artwork job calls it from its
/// own detached task, so independent images decode concurrently without a
/// serialized actor hop; the loader's bounded window caps in-flight decodes.
struct MacArtworkDecoder: MacArtworkDecoding, Sendable {
    private let maxSourcePixels: Int64

    init(maxSourcePixels: Int) {
        self.maxSourcePixels = Int64(max(maxSourcePixels, 0))
    }

    func decode(_ data: Data, rendition: MacArtworkRendition) async -> MacDecodedArtwork? {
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

        let cgImage: CGImage
        if let maxPixel = rendition.maxPixel {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                options as CFDictionary
            ) else { return nil }
            cgImage = thumbnail
        } else {
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let full = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
            cgImage = full
        }
        return MacDecodedArtwork(
            image: cgImage,
            cost: cgImage.bytesPerRow * cgImage.height
        )
    }
}
