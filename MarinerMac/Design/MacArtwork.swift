import CoreGraphics
import MarinerKit
import SwiftUI

private struct MacLoadedArtwork {
    let key: MacArtworkKey
    let image: CGImage
}

/// Authenticated app artwork that fills and clips its proposed frame. Paths
/// resolve through `MarinerClient.fetchImageData`, so relative server routes
/// carry the session credential and third-party artwork stays credential-free.
/// Missing, loading and failed art shows the Port Light mark on the maritime
/// gradient. Callers frame and corner-clip this view; it never assumes a size.
struct MacArtwork: View {
    let client: MarinerClient
    let path: String?
    private let rendition: MacArtworkRendition
    @State private var artwork: MacLoadedArtwork?
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(client: MarinerClient, path: String?) {
        self.client = client
        self.path = path
        rendition = .card
    }

    init(client: MarinerClient, path: String?, rendition: MacArtworkRendition) {
        self.client = client
        self.path = path
        self.rendition = rendition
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

    private struct LoadID: Equatable {
        let key: MacArtworkKey
        let path: String?
        let namespace: UUID
    }

    private var loadID: LoadID {
        LoadID(key: currentKey, path: normalizedPath, namespace: client.cacheNamespace)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let artwork, artwork.key == currentKey {
                    Image(decorative: artwork.image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .transition(.opacity)
                } else {
                    MacArtworkPlaceholder()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .task(id: loadID) {
            await load()
        }
    }

    @MainActor
    private func load() async {
        guard !Task.isCancelled else { return }
        let key = currentKey
        MacArtworkLoader.shared.setSession(client.cacheNamespace)
        guard !Task.isCancelled, let path = normalizedPath else { return }
        guard artwork?.key != key else { return }
        let loaded = await MacArtworkLoader.shared.image(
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
