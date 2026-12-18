import Foundation
import MarinerKit
import Testing
import UIKit
@testable import Mariner

@Suite("Artwork pipeline", .timeLimit(.minutes(1)))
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

    @Test("bounds concurrent artwork work and starts queued loads as slots free")
    func boundsConcurrency() async throws {
        let namespace = UUID()
        let loader = ArtworkImageLoader(namespace: namespace, maxConcurrentLoads: 2)
        let gate = ArtworkGate()
        let probe = ArtworkProbe()
        let (starts, continuation) = AsyncStream<String>.makeStream()
        let names = (0..<4).map { "img-\($0)" }
        let tasks = names.map { name in
            Task {
                await loader.image(for: ArtworkKey(namespace: namespace, path: "/\(name)")) {
                    await probe.enter()
                    _ = continuation.yield(name)
                    await gate.wait(name)
                    await probe.leave(cancelled: false)
                    return Self.tinyPNG
                }
            }
        }
        var iterator = starts.makeAsyncIterator()
        let first = try #require(await iterator.next())
        let second = try #require(await iterator.next())
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await probe.active == 2)
        #expect(await probe.starts == 2)
        await gate.open(first)
        await gate.open(second)
        let third = try #require(await iterator.next())
        let fourth = try #require(await iterator.next())
        await gate.open(third)
        await gate.open(fourth)
        for task in tasks {
            #expect(await task.value != nil)
        }
        #expect(await probe.maxActive == 2)
        #expect(await probe.starts == 4)
        continuation.finish()
    }

    @Test("cache keys separate renditions for the same artwork path")
    func separatesRenditions() async throws {
        let namespace = UUID()
        let loader = ArtworkImageLoader(namespace: namespace)
        let counter = LoadCounter()
        let card = await loader.image(
            for: ArtworkKey(namespace: namespace, path: "/shared", rendition: .card)
        ) {
            await counter.increment()
            return Self.tinyPNG
        }
        let backdrop = await loader.image(
            for: ArtworkKey(namespace: namespace, path: "/shared", rendition: .backdrop)
        ) {
            await counter.increment()
            return Self.tinyPNG
        }
        #expect(card != nil)
        #expect(backdrop != nil)
        #expect(await counter.value == 2)
    }

    @Test("cancelling one consumer keeps a shared same-key load alive for the other")
    func sharedConsumerCancellation() async throws {
        let namespace = UUID()
        let key = ArtworkKey(namespace: namespace, path: "/shared")
        let loader = ArtworkImageLoader(namespace: namespace, maxConcurrentLoads: 2)
        let gate = ArtworkGate()
        let probe = ArtworkProbe()
        let load: @Sendable () async throws -> Data = {
            await probe.enter()
            await gate.wait("shared")
            await probe.leave(cancelled: Task.isCancelled)
            return Self.tinyPNG
        }
        let first = Task { await loader.image(for: key, loader: load) }
        let second = Task { await loader.image(for: key, loader: load) }
        await probe.waitForStarts(1)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await probe.starts == 1)
        first.cancel()
        #expect(await first.value == nil)
        #expect(await probe.starts == 1)
        await gate.open("shared")
        #expect(await second.value != nil)
        #expect(await probe.starts == 1)
        let loaderCancelled = await probe.lastLoaderCancelled
        #expect(loaderCancelled == false)
    }

    @Test("cancelling a queued load and the active load recovers cleanly")
    func cancellationRecovery() async throws {
        let namespace = UUID()
        let loader = ArtworkImageLoader(namespace: namespace, maxConcurrentLoads: 1)
        let gate = ArtworkGate()
        let probe = ArtworkProbe()
        let activeKey = ArtworkKey(namespace: namespace, path: "/active")
        let queuedKey = ArtworkKey(namespace: namespace, path: "/queued")

        let active = Task {
            await loader.image(for: activeKey) {
                await probe.enter()
                await gate.wait("active")
                await probe.leave(cancelled: false)
                return Self.tinyPNG
            }
        }
        await probe.waitForStarts(1)
        let queued = Task {
            await loader.image(for: queuedKey) {
                await probe.enter()
                await probe.leave(cancelled: false)
                return Self.tinyPNG
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        queued.cancel()
        #expect(await queued.value == nil)
        await gate.open("active")
        #expect(await active.value != nil)
        #expect(await probe.starts == 1)

        let recovered = await loader.image(for: queuedKey) {
            await probe.enter()
            await probe.leave(cancelled: false)
            return Self.tinyPNG
        }
        #expect(recovered != nil)
        #expect(await probe.starts == 2)
    }

    @Test("cancelling the last consumer cancels in-flight work and allows a fresh load")
    func lastConsumerCancellation() async throws {
        let namespace = UUID()
        let loader = ArtworkImageLoader(namespace: namespace, maxConcurrentLoads: 1)
        let probe = ArtworkProbe()
        let key = ArtworkKey(namespace: namespace, path: "/slow")
        let task = Task {
            await loader.image(for: key) {
                await probe.enter()
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    await probe.leave(cancelled: true)
                    throw error
                }
                await probe.leave(cancelled: false)
                return Self.tinyPNG
            }
        }
        await probe.waitForStarts(1)
        task.cancel()
        #expect(await task.value == nil)
        await probe.waitForCancellations(1)
        let recovered = await loader.image(for: key) {
            await probe.enter()
            await probe.leave(cancelled: false)
            return Self.tinyPNG
        }
        #expect(recovered != nil)
        #expect(await probe.active == 0)
        #expect(await probe.starts == 2)
    }

    @Test("rejects artwork over the byte ceiling and recovers on the next load")
    func rejectsOversizedBytes() async throws {
        let namespace = UUID()
        let loader = ArtworkImageLoader(namespace: namespace)
        let key = ArtworkKey(namespace: namespace, path: "/oversized")
        let oversized = Data(repeating: 0, count: MarinerClient.maxArtworkBytes + 1)
        let first = await loader.image(for: key) { oversized }
        #expect(first == nil)
        let recovered = await loader.image(for: key) { Self.tinyPNG }
        #expect(recovered != nil)
    }

    @Test("rejects artwork above the decode pixel budget and recovers with a normal loader")
    func rejectsPixelBudget() async throws {
        let namespace = UUID()
        let key = ArtworkKey(namespace: namespace, path: "/pixels")
        let strict = ArtworkImageLoader(namespace: namespace, maxDecodedPixels: 0)
        #expect(await strict.image(for: key) { Self.tinyPNG } == nil)
        let normal = ArtworkImageLoader(namespace: namespace, maxDecodedPixels: 1)
        #expect(await normal.image(for: key) { Self.tinyPNG } != nil)
    }
}

private actor LoadCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private actor ArtworkGate {
    private var opened: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func wait(_ id: String) async {
        if opened.contains(id) { return }
        await withCheckedContinuation { continuation in
            waiters[id, default: []].append(continuation)
        }
    }

    func open(_ id: String) {
        opened.insert(id)
        let pending = waiters.removeValue(forKey: id) ?? []
        for continuation in pending { continuation.resume() }
    }
}

private actor ArtworkProbe {
    private(set) var active = 0
    private(set) var maxActive = 0
    private(set) var starts = 0
    private(set) var cancelledLoads = 0
    private(set) var lastLoaderCancelled: Bool?
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var cancelWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func enter() {
        active += 1
        starts += 1
        maxActive = max(maxActive, active)
        resumeStartWaiters()
    }

    func leave(cancelled: Bool) {
        active -= 1
        lastLoaderCancelled = cancelled
        if cancelled {
            cancelledLoads += 1
            resumeCancelWaiters()
        }
    }

    func waitForStarts(_ count: Int) async {
        if starts >= count { return }
        await withCheckedContinuation { continuation in
            startWaiters.append((count, continuation))
        }
    }

    func waitForCancellations(_ count: Int) async {
        if cancelledLoads >= count { return }
        await withCheckedContinuation { continuation in
            cancelWaiters.append((count, continuation))
        }
    }

    private func resumeStartWaiters() {
        var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
        for (target, continuation) in startWaiters {
            if starts >= target {
                continuation.resume()
            } else {
                remaining.append((target, continuation))
            }
        }
        startWaiters = remaining
    }

    private func resumeCancelWaiters() {
        var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
        for (target, continuation) in cancelWaiters {
            if cancelledLoads >= target {
                continuation.resume()
            } else {
                remaining.append((target, continuation))
            }
        }
        cancelWaiters = remaining
    }
}
