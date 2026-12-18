import MarinerKit
import SwiftUI
import UIKit

/// Crops the trickplay sprite sheet for one time position. The sprite bytes
/// are fetched through the authenticated client and cached like artwork.
struct TrickplayPreviewView: View {
    let manifest: TrickplayManifest
    let client: MarinerClient
    let seconds: Double

    @State private var sprite: LoadedArtwork?

    private var key: ArtworkKey {
        ArtworkKey(namespace: client.cacheNamespace, path: manifest.spriteUrl, rendition: .sprite)
    }

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerHigh
            if let sprite, sprite.key == key,
               let source = sprite.image.cgImage,
               let frame = manifest.frame(at: seconds),
               let cropped = source.cropping(to: CGRect(
                   x: frame.x,
                   y: frame.y,
                   width: manifest.thumbWidth,
                   height: manifest.thumbHeight
               )) {
                Image(uiImage: UIImage(cgImage: cropped))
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
        sprite = nil
        let loaded = await ArtworkImageLoader.shared.image(for: key) {
            try await client.trickplaySpriteData(path: manifest.spriteUrl)
        }
        guard !Task.isCancelled else { return }
        sprite = loaded.map { LoadedArtwork(key: key, image: $0) }
    }
}
