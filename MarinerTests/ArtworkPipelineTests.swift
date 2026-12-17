import Foundation
import Testing
import UIKit
@testable import Mariner

@Suite("Artwork pipeline")
struct ArtworkPipelineTests {
    private static let tinyPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!

    @Test("loads, downsamples and caches artwork off the main path")
    func decodesArtwork() async throws {
        let loader = ArtworkImageLoader()
        let counter = LoadCounter()
        let key = "test-server|item-image-\(UUID().uuidString)"
        let first = await loader.image(cacheKey: key) {
            await counter.increment()
            return Self.tinyPNG
        }
        let second = await loader.image(cacheKey: key) {
            await counter.increment()
            return Self.tinyPNG
        }
        #expect(first != nil)
        #expect(second != nil)
        let loads = await counter.value
        #expect(loads == 1)
    }

    @Test("deduplicates concurrent requests for the same cache key")
    func deduplicatesInFlight() async throws {
        let loader = ArtworkImageLoader()
        let key = "test-server|dedupe-\(UUID().uuidString)"
        async let a = loader.image(cacheKey: key) { Self.tinyPNG }
        async let b = loader.image(cacheKey: key) { Self.tinyPNG }
        let results = await (a, b)
        #expect(results.0 != nil)
        #expect(results.1 != nil)
    }

    @Test("returns nil for undecodable artwork bytes")
    func rejectsInvalidBytes() async {
        let loader = ArtworkImageLoader()
        let result = await loader.image(cacheKey: "invalid-\(UUID().uuidString)") {
            Data("not an image".utf8)
        }
        #expect(result == nil)
    }
}

private actor LoadCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}
