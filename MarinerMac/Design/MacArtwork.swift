import CoreGraphics
import MarinerKit
import SwiftUI

private struct MacLoadedArtwork {
    let key: MacArtworkKey
    let image: CGImage
}

/// How loaded artwork fills its proposed frame. Fill crops to cover the frame
/// (the default for cards and posters); fit preserves the source aspect ratio,
/// centers the complete image and leaves the matched surface visible around it.
enum MacArtworkContentMode: Sendable, Hashable {
    case fill
    case fit
}

/// Authenticated app artwork framed by its caller. Fill crop is the default;
/// fit renders the complete source image centered inside the proposed frame.
/// Paths resolve through `MarinerClient.fetchImageData`, so relative server
/// routes carry the session credential and third-party artwork stays
/// credential-free. Missing, loading and failed art shows the Port Light mark
/// on the maritime gradient. Callers frame and corner-clip this view; it never
/// assumes a size.
struct MacArtwork: View {
    let client: MarinerClient
    let path: String?
    let contentMode: MacArtworkContentMode
    private let rendition: MacArtworkRendition
    private let loader: MacArtworkLoader
    @State private var artwork: MacLoadedArtwork?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.macArtworkLoader) private var environmentLoader: MacArtworkLoader?

    @MainActor
    init(
        client: MarinerClient,
        path: String?,
        contentMode: MacArtworkContentMode = .fill,
        loader: MacArtworkLoader = .shared
    ) {
        self.init(
            client: client,
            path: path,
            rendition: .card,
            contentMode: contentMode,
            loader: loader
        )
    }

    @MainActor
    init(
        client: MarinerClient,
        path: String?,
        rendition: MacArtworkRendition,
        contentMode: MacArtworkContentMode = .fill,
        loader: MacArtworkLoader = .shared
    ) {
        self.client = client
        self.path = path
        self.contentMode = contentMode
        self.rendition = rendition
        self.loader = loader
        let key = MacArtworkKey(
            namespace: client.cacheNamespace,
            path: path?.trimmedNonEmpty ?? "",
            rendition: rendition
        )
        _artwork = State(initialValue: loader.cachedImage(for: key).map {
            MacLoadedArtwork(key: key, image: $0)
        })
    }

    private var normalizedPath: String? {
        path?.trimmedNonEmpty
    }

    private var currentKey: MacArtworkKey {
        MacArtworkKey(
            namespace: client.cacheNamespace,
            path: normalizedPath ?? "",
            rendition: rendition
        )
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let artwork, artwork.key == currentKey {
                    MacArtworkImage(image: artwork.image, contentMode: contentMode)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .transition(.opacity)
                } else {
                    MacArtworkPlaceholder()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .task(id: currentKey) {
            await load()
        }
    }

    @MainActor
    private func load() async {
        guard !Task.isCancelled else { return }
        let key = currentKey
        guard !Task.isCancelled, let path = normalizedPath else { return }
        guard artwork?.key != key else { return }
        let activeLoader = environmentLoader ?? loader
        if let cached = activeLoader.cachedImage(for: key) {
            artwork = MacLoadedArtwork(key: key, image: cached)
            return
        }
        let loaded = await activeLoader.image(
            for: key,
            path: path,
            client: client
        )
        guard !Task.isCancelled, key == currentKey else { return }
        let animate = layout.motion.allowsMotion && !reduceMotion
        withAnimation(animate ? .easeOut(duration: 0.22) : nil) {
            artwork = loaded.map { MacLoadedArtwork(key: key, image: $0) }
        }
    }
}

/// Decorative raster artwork in a fixed frame. Fill covers and clips the
/// frame; fit preserves aspect ratio and centers the entire image.
struct MacArtworkImage: View {
    let image: CGImage
    var contentMode: MacArtworkContentMode = .fill

    var body: some View {
        GeometryReader { proxy in
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: contentMode == .fit ? .fit : .fill)
                .frame(
                    width: proxy.size.width,
                    height: proxy.size.height,
                    alignment: .center
                )
                .clipped()
        }
        .accessibilityHidden(true)
    }
}

/// Missing or unavailable artwork: the shipped Port Light mark over the
/// theme's maritime gradient.
struct MacArtworkPlaceholder: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let mark = min(max(side * 0.34, 20), 72)
            ZStack {
                MarinerPalette.maritimeGradient
                Image("PortLight")
                    .resizable()
                    .scaledToFit()
                    .frame(width: mark, height: mark)
                    .opacity(side < 44 ? 0.8 : 0.55)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }
}
