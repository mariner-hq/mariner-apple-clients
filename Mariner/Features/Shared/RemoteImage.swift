import ImageIO
import MarinerKit
import SwiftUI
import UIKit

/// What to render while artwork loads, is absent, or fails.
enum RemoteImagePlaceholder {
    case artwork
    case initials(String)
}

private struct DecodedArtwork: @unchecked Sendable {
    let image: UIImage
    let cost: Int
}

private final class ArtworkCacheEntry: @unchecked Sendable {
    let image: UIImage
    init(image: UIImage) { self.image = image }
}

/// Off-main-actor artwork loader with downsampling, cost-bounded memory cache
/// and in-flight request deduplication. Keys include the server base URL so
/// switching servers never reuses another server's artwork.
actor ArtworkImageLoader {
    static let shared = ArtworkImageLoader()
    private let cache = NSCache<NSString, ArtworkCacheEntry>()
    private var inFlight: [String: Task<DecodedArtwork?, Never>] = [:]

    private init() {
        cache.countLimit = 300
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func image(
        cacheKey: String,
        loader: @escaping @Sendable () async throws -> Data
    ) async -> UIImage? {
        await load(cacheKey: cacheKey, maxPixel: 800, loader: loader)
    }

    func fullResolutionImage(
        cacheKey: String,
        loader: @escaping @Sendable () async throws -> Data
    ) async -> UIImage? {
        await load(cacheKey: cacheKey, maxPixel: nil, loader: loader)
    }

    private func load(
        cacheKey: String,
        maxPixel: Int?,
        loader: @escaping @Sendable () async throws -> Data
    ) async -> UIImage? {
        if let cached = cache.object(forKey: cacheKey as NSString) {
            return cached.image
        }
        if let existing = inFlight[cacheKey] {
            return await existing.value?.image
        }
        let task = Task.detached(priority: .utility) { () -> DecodedArtwork? in
            do {
                let data = try await loader()
                guard !Task.isCancelled else { return nil }
                return Self.decode(data, maxPixel: maxPixel)
            } catch {
                MarinerLog.ui.debug("Artwork request failed")
                return nil
            }
        }
        inFlight[cacheKey] = task
        let result = await task.value
        inFlight[cacheKey] = nil
        if let result {
            cache.setObject(
                ArtworkCacheEntry(image: result.image),
                forKey: cacheKey as NSString,
                cost: result.cost
            )
        }
        return result?.image
    }

    private nonisolated static func decode(_ data: Data, maxPixel: Int?) -> DecodedArtwork? {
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
            guard let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            cgImage = full
        }
        return DecodedArtwork(
            image: UIImage(cgImage: cgImage),
            cost: cgImage.width * cgImage.height * 4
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

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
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

    private var cacheTaskKey: String {
        "\(client.baseURL.absoluteString)|\(path ?? "")"
    }

    @ViewBuilder
    private var placeholderView: some View {
        switch placeholder {
        case .artwork:
            MissingArtworkView()
        case let .initials(initials):
            InitialsAvatarView(initials: initials)
        }
    }

    private func load(path rawPath: String?) async {
        guard let path = rawPath?.trimmedNonEmpty else {
            image = nil
            return
        }
        let key = "\(client.baseURL.absoluteString)|\(path)"
        let loaded = await ArtworkImageLoader.shared.image(cacheKey: key) {
            try await client.fetchImageData(path: path)
        }
        guard !Task.isCancelled else { return }
        if let loaded {
            image = loaded
        }
    }
}
