import CryptoKit
import ImageIO
import MarinerKit
import SwiftUI
import UIKit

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

/// Main-actor bookkeeping makes session invalidation synchronous. Network
/// requests overlap; only the decoder serializes the memory-intensive work.
@MainActor
final class ArtworkImageLoader {
    static let shared = ArtworkImageLoader()
    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [ArtworkKey: Task<DecodedArtwork?, Never>] = [:]
    private let decoder = ArtworkDecoder()
    private var activeNamespace: UUID?

    init(namespace: UUID? = nil) {
        activeNamespace = namespace
        cache.countLimit = 300
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func setSession(_ namespace: UUID?) {
        guard activeNamespace != namespace else { return }
        activeNamespace = namespace
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        cache.removeAllObjects()
    }

    func image(
        for key: ArtworkKey,
        loader: @escaping @Sendable () async throws -> Data
    ) async -> UIImage? {
        guard activeNamespace == key.namespace, !Task.isCancelled else { return nil }
        if let cached = cache.object(forKey: key.storageKey) { return cached }
        let task: Task<DecodedArtwork?, Never>
        if let existing = inFlight[key] {
            task = existing
        } else {
            task = Task(priority: .utility) { [decoder] in
                do {
                    try Task.checkCancellation()
                    let data = try await loader()
                    return await decoder.decode(data, maxPixel: key.rendition.maxPixel)
                } catch {
                    return nil
                }
            }
            inFlight[key] = task
        }
        let result = await task.value
        guard activeNamespace == key.namespace, !task.isCancelled else { return nil }
        if inFlight[key] == task {
            inFlight[key] = nil
            if let result {
                cache.setObject(result.image, forKey: key.storageKey, cost: result.cost)
            }
        }
        return Task.isCancelled ? nil : result?.image
    }
}

private actor ArtworkDecoder {
    func decode(_ data: Data, maxPixel: Int?) -> DecodedArtwork? {
        guard !Task.isCancelled else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }
        let cgImage: CGImage
        if let maxPixel {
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
        .task(id: cacheTaskKey) {
            await load(path: path)
        }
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
        artwork = nil
        unavailable = nil
        guard let path = rawPath?.trimmedNonEmpty else { return }
        let key = cacheTaskKey
        let loaded = await ArtworkImageLoader.shared.image(for: key) {
            try await client.fetchImageData(path: path)
        }
        guard !Task.isCancelled else { return }
        withAnimation(layout.motion.animation(.easeOut(duration: 0.22), reduceMotion: reduceMotion)) {
            artwork = loaded.map { LoadedArtwork(key: key, image: $0) }
            if loaded == nil { unavailable = key }
        }
    }
}
