import MarinerKit
import SwiftUI
import UIKit

/// Crops the trickplay sprite sheet for one time position. The sprite bytes
/// are fetched through the authenticated client and cached like artwork.
struct TrickplayPreviewView: View {
    let manifest: TrickplayManifest
    let client: MarinerClient
    let seconds: Double

    @State private var sprite: UIImage?

    var body: some View {
        ZStack {
            MarinerPalette.surfaceContainerHigh
            if let sprite,
               let source = sprite.cgImage,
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
        .task(id: manifest.spriteUrl) {
            await loadSprite()
        }
        .accessibilityHidden(true)
    }

    private func loadSprite() async {
        if let cached = ImageMemoryCache.shared.image(for: manifest.spriteUrl) {
            sprite = cached
            return
        }
        do {
            let data = try await client.trickplaySpriteData(path: manifest.spriteUrl)
            guard !Task.isCancelled, let image = UIImage(data: data) else { return }
            ImageMemoryCache.shared.store(image, for: manifest.spriteUrl)
            sprite = image
        } catch {
            // Keep the neutral placeholder tile.
        }
    }
}
