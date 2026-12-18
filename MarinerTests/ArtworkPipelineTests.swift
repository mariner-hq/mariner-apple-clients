import Foundation
import Testing
import UIKit
@testable import Mariner

@Suite("Artwork pipeline")
@MainActor
struct ArtworkPipelineTests {
    nonisolated private static let tinyPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!

    @Test("loads, downsamples and caches artwork off the main path")
    func decodesArtwork() async throws {
        let key = ArtworkKey(namespace: UUID(), path: "/image")
        let loader = ArtworkImageLoader(namespace: key.namespace)
        let counter = LoadCounter()
        let first = await loader.image(for: key) {
            await counter.increment()
            return Self.tinyPNG
        }
        let second = await loader.image(for: key) {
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
        let key = ArtworkKey(namespace: UUID(), path: "/image")
        let loader = ArtworkImageLoader(namespace: key.namespace)
        let counter = LoadCounter()
        async let a = loader.image(for: key) {
            await counter.increment()
            return Self.tinyPNG
        }
        async let b = loader.image(for: key) {
            await counter.increment()
            return Self.tinyPNG
        }
        let results = await (a, b)
        #expect(results.0 != nil)
        #expect(results.1 != nil)
        #expect(await counter.value == 1)
    }

    @Test("returns nil for undecodable artwork bytes")
    func rejectsInvalidBytes() async {
        let key = ArtworkKey(namespace: UUID(), path: "/invalid")
        let loader = ArtworkImageLoader(namespace: key.namespace)
        let result = await loader.image(for: key) {
            Data("not an image".utf8)
        }
        #expect(result == nil)
    }

    @Test("Switching sessions cancels old artwork and sprites, even when the fetch ignores cancellation",
          arguments: ArtworkRendition.allCases)
    func switchesSession(rendition: ArtworkRendition) async throws {
        let path = "/art?private=value"
        let old = ArtworkKey(namespace: UUID(), path: path, rendition: rendition)
        let new = ArtworkKey(namespace: UUID(), path: path, rendition: rendition)
        let loader = ArtworkImageLoader(namespace: old.namespace)
        let started = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let previous = Task {
            await loader.image(for: old) {
                await withCheckedContinuation { resume in
                    started.continuation.yield(resume)
                    started.continuation.finish()
                }
                #expect(Task.isCancelled)
                return Self.tinyPNG
            }
        }
        var iterator = started.stream.makeAsyncIterator()
        let continuation = await iterator.next()
        let resume = try #require(continuation)
        loader.setSession(new.namespace)
        let replacement = await loader.image(for: new) { Data() }
        resume.resume()
        #expect(await previous.value == nil)
        #expect(replacement == nil)
        let late = await loader.image(for: old) {
            Issue.record("Old namespace was allowed to start work")
            return Self.tinyPNG
        }
        #expect(late == nil)
        let fresh = await loader.image(for: new) { Self.tinyPNG }
        #expect(fresh != nil)
        for size in ArtworkRendition.allCases where size != rendition {
            let otherSize = ArtworkKey(namespace: new.namespace, path: path, rendition: size)
            let other = await loader.image(for: otherSize) { Data() }
            #expect(other == nil)
        }
        loader.setSession(nil)
        loader.setSession(new.namespace)
        let evicted = await loader.image(for: new) { Data() }
        #expect(evicted == nil)
    }
}

private actor LoadCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}
