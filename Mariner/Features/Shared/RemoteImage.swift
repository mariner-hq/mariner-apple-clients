import CryptoKit
import ImageIO
import MarinerKit
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var artworkRefresh: UInt64 = 0
    /// Optional account-scoped loader override for hosted rendering; production
    /// views use the shared loader when unset.
    @Entry var artworkImageLoader: ArtworkImageLoader?
}

/// What to render while artwork loads, is absent, or fails.
enum RemoteImagePlaceholder {
    case artwork
    case initials(String)
}

private struct DecodedArtwork: Sendable {
    let image: UIImage
    let cost: Int
}

enum ArtworkRendition: String, Sendable, CaseIterable {
    case card, backdrop, sprite

    var maxPixel: Int? {
        switch self {
        case .card: 800
        case .backdrop: 1920
        case .sprite: nil // Trickplay coordinates refer to the original sheet.
        }
    }

    var maxBytes: Int {
        switch self {
        case .card, .backdrop: MarinerClient.maxArtworkBytes
        case .sprite: MarinerClient.maxSpriteBytes
        }
    }
}

struct ArtworkKey: Hashable, Sendable {
    let namespace: UUID
    let rendition: ArtworkRendition
    private let digest: String

    init(namespace: UUID, path: String, rendition: ArtworkRendition = .card) {
        self.namespace = namespace
        self.rendition = rendition
        digest = Data(SHA256.hash(data: Data(path.utf8))).base64EncodedString()
    }

    fileprivate var storageKey: NSString {
        "\(namespace)|\(rendition.rawValue)|\(digest)" as NSString
    }
}

struct LoadedArtwork {
    let key: ArtworkKey
    let image: UIImage
}

private enum ArtworkResult: Sendable {
    case loaded(DecodedArtwork)
    case retry(Duration)
    case unavailable
}

private actor ArtworkWaiter {
    private var continuation: CheckedContinuation<ArtworkResult, Never>?
    private var result: ArtworkResult?

    func wait() async -> ArtworkResult {
        await withCheckedContinuation { continuation in
            if let result {
                continuation.resume(returning: result)
            } else {
                self.continuation = continuation
            }
        }
    }

    func resolve(_ outcome: ArtworkResult) {
        guard result == nil else { return }
        result = outcome
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}

@MainActor
private final class ArtworkLoadJob {
    let id = UUID()
    let key: ArtworkKey
    let loader: @Sendable () async throws -> Data
    var task: Task<Void, Never>?
    var waiters: [UUID: ArtworkWaiter] = [:]
    var started = false

    init(key: ArtworkKey, loader: @escaping @Sendable () async throws -> Data) {
        self.key = key
        self.loader = loader
    }
}

/// Main-actor bookkeeping makes session invalidation synchronous. Network and
/// decode work is both bounded by a small concurrency window and serialized at
/// the decoder, so a grid of visible cards cannot launch an unbounded burst.
@MainActor
final class ArtworkImageLoader {
    static let shared = ArtworkImageLoader()
    static let defaultMaxConcurrentLoads = 4
    static let defaultMaxDecodedPixels = 64_000_000
    private static let cacheCostLimit = 64 * 1024 * 1024

    private let cache = NSCache<NSString, UIImage>()
    private let decoder: ArtworkDecoder
    private let maxConcurrentLoads: Int
    private let onWaiterCountChange: (@MainActor @Sendable (ArtworkKey, Int) -> Void)?
    private var activeNamespace: UUID?
    private var pending: [ArtworkKey: ArtworkLoadJob] = [:]
    private var running: [UUID: ArtworkLoadJob] = [:]
    private var queue: [ArtworkLoadJob] = []

    init(
        namespace: UUID? = nil,
        maxConcurrentLoads: Int = ArtworkImageLoader.defaultMaxConcurrentLoads,
        maxDecodedPixels: Int = ArtworkImageLoader.defaultMaxDecodedPixels,
        onWaiterCountChange: (@MainActor @Sendable (ArtworkKey, Int) -> Void)? = nil
    ) {
        activeNamespace = namespace
        self.maxConcurrentLoads = max(1, maxConcurrentLoads)
        decoder = ArtworkDecoder(maxSourcePixels: maxDecodedPixels)
        self.onWaiterCountChange = onWaiterCountChange
        cache.countLimit = 300
        cache.totalCostLimit = Self.cacheCostLimit
    }

    var activeLoadCount: Int { running.count }
    var queuedLoadCount: Int { queue.count }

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
        // after cancellation, so old non-cooperative loads cannot widen the
        // window for the next account. Their waiters were already released and
        // their pending entry is gone, which fences all late callbacks.
        for job in running.values { job.task?.cancel() }
    }

    func image(
        for key: ArtworkKey,
        loader: @escaping @Sendable () async throws -> Data
    ) async -> UIImage? {
        for attempt in 0...1 {
            guard activeNamespace == key.namespace, !Task.isCancelled else { return nil }
            if let cached = cache.object(forKey: key.storageKey) { return cached }
            let result = await enqueue(key, loader: loader)
            guard activeNamespace == key.namespace, !Task.isCancelled else { return nil }
            switch result {
            case let .loaded(artwork): return artwork.image
            case let .retry(delay) where attempt == 0 && key.rendition != .sprite:
                // Back off outside the four transfer slots, then rejoin the shared queue.
                do { try await Task.sleep(for: delay) } catch { return nil }
            default: return nil
            }
        }
        return nil
    }

    private func enqueue(
        _ key: ArtworkKey,
        loader: @escaping @Sendable () async throws -> Data
    ) async -> ArtworkResult {
        let job: ArtworkLoadJob
        if let existing = pending[key] {
            job = existing
        } else {
            job = ArtworkLoadJob(key: key, loader: loader)
            pending[key] = job
            if running.count < maxConcurrentLoads {
                start(job)
            } else {
                queue.append(job)
            }
        }
        let waiterID = UUID()
        let jobID = job.id
        let waiter = ArtworkWaiter()
        job.waiters[waiterID] = waiter
        notifyWaiterCount(for: key)
        return await withTaskCancellationHandler {
            await waiter.wait()
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiterCancelled(jobID: jobID, waiterID: waiterID, key: key)
            }
        }
    }

    private func start(_ job: ArtworkLoadJob) {
        job.started = true
        let jobID = job.id
        let key = job.key
        let loader = job.loader
        let decoder = decoder
        running[jobID] = job
        job.task = Task.detached(priority: .utility) { [weak self] in
            let result = await Self.load(
                key: key,
                loader: loader,
                decoder: decoder
            )
            await self?.finish(
                jobID: jobID,
                key: key,
                outcome: Task.isCancelled ? .unavailable : result
            )
        }
    }

    private func finish(jobID: UUID, key: ArtworkKey, outcome: ArtworkResult) {
        guard let job = running.removeValue(forKey: jobID) else { return }
        if pending[key]?.id == jobID {
            pending[key] = nil
            if case let .loaded(decoded) = outcome, decoded.cost <= Self.cacheCostLimit {
                cache.setObject(decoded.image, forKey: key.storageKey, cost: decoded.cost)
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

    private func waiterCancelled(jobID: UUID, waiterID: UUID, key: ArtworkKey) {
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

    private func notifyWaiterCount(for key: ArtworkKey) {
        onWaiterCountChange?(key, pending[key]?.waiters.count ?? 0)
    }

    private func pump() {
        while running.count < maxConcurrentLoads, !queue.isEmpty {
            let job = queue.removeFirst()
            guard pending[job.key]?.id == job.id else { continue }
            start(job)
        }
    }

    private nonisolated static func load(
        key: ArtworkKey,
        loader: @escaping @Sendable () async throws -> Data,
        decoder: ArtworkDecoder
    ) async -> ArtworkResult {
        do {
            try Task.checkCancellation()
            let data = try await loader()
            try Task.checkCancellation()
            guard !data.isEmpty, data.count <= key.rendition.maxBytes,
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

private actor ArtworkDecoder {
    private let maxSourcePixels: Int64

    init(maxSourcePixels: Int) {
        self.maxSourcePixels = Int64(max(maxSourcePixels, 0))
    }

    func decode(_ data: Data, rendition: ArtworkRendition) -> DecodedArtwork? {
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
        return DecodedArtwork(
            image: UIImage(cgImage: cgImage),
            cost: cgImage.bytesPerRow * cgImage.height
        )
    }
}

/// Fetches artwork through the authenticated Mariner client (relative
/// `/api/v1/.../images/...` routes need the bearer token) and falls back to
/// the Port Light placeholder or person initials when art is absent.
struct RemoteImage: View {
    let path: String?
    let client: MarinerClient
    var contentMode: ContentMode = .fill
    var placeholder: RemoteImagePlaceholder = .artwork
    var rendition: ArtworkRendition = .card

    @State private var artwork: LoadedArtwork?
    @State private var unavailable: ArtworkKey?
    @State private var retryRevision: UInt64 = 0
    @Environment(\.artworkRefresh) private var artworkRefresh
    @Environment(\.artworkImageLoader) private var environmentLoader: ArtworkImageLoader?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let artwork, artwork.key == cacheTaskKey {
                    Image(uiImage: artwork.image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .transition(.opacity)
                } else {
                    placeholderView
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .onChange(of: artworkRefresh) {
            if unavailable == cacheTaskKey { retryRevision &+= 1 }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active, unavailable == cacheTaskKey { retryRevision &+= 1 }
        }
        .task(id: LoadID(key: cacheTaskKey, retry: retryRevision)) {
            await load(path: path)
        }
    }

    private struct LoadID: Equatable {
        let key: ArtworkKey
        let retry: UInt64
    }

    private var cacheTaskKey: ArtworkKey {
        ArtworkKey(namespace: client.cacheNamespace, path: path?.trimmedNonEmpty ?? "", rendition: rendition)
    }

    @ViewBuilder
    private var placeholderView: some View {
        switch placeholder {
        case .artwork:
            if rendition == .backdrop {
                ZStack {
                    MarinerPalette.maritimeGradient
                    if path?.trimmedNonEmpty == nil || unavailable == cacheTaskKey {
                        PortLightHorizon(markSize: 84)
                    }
                }
                .clipped()
            } else {
                MissingArtworkView()
            }
        case let .initials(initials):
            InitialsAvatarView(initials: initials)
        }
    }

    private func load(path rawPath: String?) async {
        guard !Task.isCancelled, artwork?.key != cacheTaskKey else { return }
        artwork = nil
        unavailable = nil
        guard let path = rawPath?.trimmedNonEmpty else { return }
        let key = cacheTaskKey
        let loader = environmentLoader ?? ArtworkImageLoader.shared
        let loaded = await loader.image(for: key) {
            try await client.fetchImageData(path: path)
        }
        guard !Task.isCancelled else { return }
        withAnimation(layout.motion.animation(.easeOut(duration: 0.22), reduceMotion: reduceMotion)) {
            artwork = loaded.map { LoadedArtwork(key: key, image: $0) }
            if loaded == nil { unavailable = key }
        }
    }
}
