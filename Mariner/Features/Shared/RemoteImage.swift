import MarinerKit
import SwiftUI
import UIKit

/// What to render while artwork loads, is absent, or fails.
enum RemoteImagePlaceholder {
    case artwork
    case initials(String)
}

/// In-memory cache on top of URLSession's HTTP cache so scrolled rows do not
/// re-decode the same artwork.
@MainActor
final class ImageMemoryCache {
    static let shared = ImageMemoryCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 200
    }

    func image(for path: String) -> UIImage? {
        cache.object(forKey: path as NSString)
    }

    func store(_ image: UIImage, for path: String) {
        cache.setObject(image, forKey: path as NSString)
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
        .task(id: path) {
            await load()
        }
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

    private func load() async {
        guard let path = path?.trimmedNonEmpty else {
            image = nil
            return
        }
        if let cached = ImageMemoryCache.shared.image(for: path) {
            image = cached
            return
        }
        do {
            let data = try await client.fetchImageData(path: path)
            guard !Task.isCancelled, let decoded = UIImage(data: data) else { return }
            ImageMemoryCache.shared.store(decoded, for: path)
            image = decoded
        } catch {
            // Keep the placeholder.
        }
    }
}
