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

    @Test("a visible poster recovers from a transient failure without a new view or session")
    func retryArtwork() async {
        let key = ArtworkKey(namespace: UUID(), path: "/poster")
        let loader = ArtworkImageLoader(namespace: key.namespace)
        let counter = LoadCounter()
        let image = await loader.image(for: key) {
            await counter.increment()
            if await counter.value == 1 { throw MarinerError.transport("offline") }
            return Self.tinyPNG
        }
        #expect(image != nil)
        #expect(await counter.value == 2)
    }

    @Test("missing posters are not retried automatically or cached as failures")
    func missingPoster() async {
        let key = ArtworkKey(namespace: UUID(), path: "/poster")
        let loader = ArtworkImageLoader(namespace: key.namespace)
        let counter = LoadCounter()
        let first = await loader.image(for: key) {
            await counter.increment()
            throw MarinerError.server(status: 404, code: nil, message: "missing")
        }
        #expect(first == nil)
        #expect(await counter.value == 1)
        let next = await loader.image(for: key) { Self.tinyPNG }
        #expect(next != nil)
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
        let registrations = ArtworkRegistrationProbe()
        let loader = ArtworkImageLoader(
            namespace: namespace,
            maxConcurrentLoads: 2,
            onWaiterCountChange: { key, count in registrations.record(key, count) }
        )
        let gate = ArtworkGate()
        let probe = ArtworkProbe()
        let (starts, continuation) = AsyncStream<String>.makeStream()
        let names = (0..<4).map { "img-\($0)" }
        let keys = names.map { ArtworkKey(namespace: namespace, path: "/\($0)") }
        let tasks = zip(names, keys).map { name, key in
            Task {
                await loader.image(for: key) {
                    await probe.enter()
                    _ = continuation.yield(name)
                    await gate.wait(name)
                    await probe.leave(cancelled: false)
                    return Self.tinyPNG
                }
            }
        }
        defer {
            for task in tasks { task.cancel() }
            Task { await gate.openAll(names) }
        }
        var registeredKeys: [ArtworkKey] = []
        for _ in keys {
            let event = try #require(
                await registrations.next { _, count in count == 1 }
            )
            registeredKeys.append(event.0)
        }
        #expect(Set(registeredKeys) == Set(keys))
        #expect(loader.activeLoadCount == 2)
        #expect(loader.queuedLoadCount == 2)
        var iterator = starts.makeAsyncIterator()
        let first = try #require(await iterator.next())
        let second = try #require(await iterator.next())
        #expect(Set([first, second]).isSubset(of: Set(names)))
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
        registrations.finish()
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
        let registrations = ArtworkRegistrationProbe()
        let loader = ArtworkImageLoader(
            namespace: namespace,
            maxConcurrentLoads: 2,
            onWaiterCountChange: { key, count in registrations.record(key, count) }
        )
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
        defer {
            first.cancel()
            second.cancel()
            Task { await gate.open("shared") }
        }
        _ = try #require(
            await registrations.next { eventKey, count in eventKey == key && count == 2 }
        )
        await probe.waitForStarts(1)
        #expect(await probe.starts == 1)
        first.cancel()
        #expect(await first.value == nil)
        #expect(await probe.starts == 1)
        await gate.open("shared")
        #expect(await second.value != nil)
        #expect(await probe.starts == 1)
        let loaderCancelled = await probe.lastLoaderCancelled
        #expect(loaderCancelled == false)
        registrations.finish()
    }

    @Test("cancelling a queued load and the active load recovers cleanly")
    func cancellationRecovery() async throws {
        let namespace = UUID()
        let registrations = ArtworkRegistrationProbe()
        let loader = ArtworkImageLoader(
            namespace: namespace,
            maxConcurrentLoads: 1,
            onWaiterCountChange: { key, count in registrations.record(key, count) }
        )
        let gate = ArtworkGate()
        let probe = ArtworkProbe()
        let (starts, startContinuation) = AsyncStream<String>.makeStream()
        let activeKey = ArtworkKey(namespace: namespace, path: "/active")
        let queuedKey = ArtworkKey(namespace: namespace, path: "/queued")

        let active = Task {
            await loader.image(for: activeKey) {
                await probe.enter()
                _ = startContinuation.yield("active")
                await gate.wait("active")
                await probe.leave(cancelled: false)
                return Self.tinyPNG
            }
        }
        var startIterator = starts.makeAsyncIterator()
        defer {
            active.cancel()
            Task { await gate.openAll(["active", "queued"]) }
        }
        _ = try #require(
            await registrations.next { eventKey, count in eventKey == activeKey && count == 1 }
        )
        #expect(try #require(await startIterator.next()) == "active")
        let queued = Task {
            await loader.image(for: queuedKey) {
                await probe.enter()
                await probe.leave(cancelled: false)
                return Self.tinyPNG
            }
        }
        defer { queued.cancel() }
        _ = try #require(
            await registrations.next { eventKey, count in eventKey == queuedKey && count == 1 }
        )
        #expect(await probe.starts == 1)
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
        startContinuation.finish()
        registrations.finish()
    }

    @Test("cancelling the last consumer cancels in-flight work and allows a fresh load")
    func lastConsumerCancellation() async throws {
        let namespace = UUID()
        let registrations = ArtworkRegistrationProbe()
        let loader = ArtworkImageLoader(
            namespace: namespace,
            maxConcurrentLoads: 1,
            onWaiterCountChange: { key, count in registrations.record(key, count) }
        )
        let gate = ArtworkGate()
        let probe = ArtworkProbe()
        let (starts, startContinuation) = AsyncStream<String>.makeStream()
        let key = ArtworkKey(namespace: namespace, path: "/slow")
        let task = Task {
            await loader.image(for: key) {
                await probe.enter()
                _ = startContinuation.yield("slow")
                await gate.wait("slow")
                await probe.leave(cancelled: Task.isCancelled)
                return Self.tinyPNG
            }
        }
        var startIterator = starts.makeAsyncIterator()
        defer {
            task.cancel()
            Task { await gate.open("slow") }
        }
        _ = try #require(
            await registrations.next { eventKey, count in eventKey == key && count == 1 }
        )
        #expect(try #require(await startIterator.next()) == "slow")
        task.cancel()
        #expect(await task.value == nil)
        await gate.open("slow")
        await probe.waitForLeaves(1)
        let loaderCancelled = await probe.lastLoaderCancelled
        #expect(loaderCancelled == true)
        #expect(await probe.active == 0)
        let recovered = await loader.image(for: key) {
            await probe.enter()
            await probe.leave(cancelled: false)
            return Self.tinyPNG
        }
        #expect(recovered != nil)
        #expect(await probe.starts == 2)
        startContinuation.finish()
        registrations.finish()
    }

    @Test("account switch under saturation keeps old slots until non-cooperative loads exit")
    func accountSwitchSaturation() async throws {
        let oldNamespace = UUID()
        let newNamespace = UUID()
        let registrations = ArtworkRegistrationProbe()
        let loader = ArtworkImageLoader(
            namespace: oldNamespace,
            maxConcurrentLoads: 2,
            onWaiterCountChange: { key, count in registrations.record(key, count) }
        )
        let gate = ArtworkGate()
        let probe = ArtworkProbe()
        let (starts, startContinuation) = AsyncStream<String>.makeStream()
        let oldNames = ["old-1", "old-2"]
        let newNames = ["new-1", "new-2"]
        let oldKeys = oldNames.map { ArtworkKey(namespace: oldNamespace, path: "/\($0)") }
        let newKeys = newNames.map { ArtworkKey(namespace: newNamespace, path: "/\($0)") }
        let oldTasks = zip(oldNames, oldKeys).map { name, key in
            Task {
                await loader.image(for: key) {
                    await probe.enter()
                    _ = startContinuation.yield(name)
                    await gate.wait(name)
                    await probe.leave(cancelled: Task.isCancelled)
                    return Self.tinyPNG
                }
            }
        }
        var startIterator = starts.makeAsyncIterator()
        defer {
            for task in oldTasks { task.cancel() }
            Task { await gate.openAll(oldNames + newNames) }
        }
        for _ in oldKeys {
            _ = try #require(await registrations.next { _, count in count == 1 })
        }
        let firstOld = try #require(await startIterator.next())
        let secondOld = try #require(await startIterator.next())
        #expect(Set([firstOld, secondOld]) == Set(oldNames))
        #expect(await probe.active == 2)

        loader.setSession(newNamespace)
        #expect(await oldTasks[0].value == nil)
        #expect(await oldTasks[1].value == nil)
        #expect(await probe.active == 2)

        let newTasks = newKeys.map { key in
            Task {
                await loader.image(for: key) {
                    await probe.enter()
                    _ = startContinuation.yield("new")
                    await probe.leave(cancelled: false)
                    return Self.tinyPNG
                }
            }
        }
        defer { for task in newTasks { task.cancel() } }
        for _ in newKeys {
            _ = try #require(await registrations.next { eventKey, count in
                newKeys.contains(eventKey) && count == 1
            })
        }
        #expect(loader.activeLoadCount == 2)
        #expect(loader.queuedLoadCount == 2)
        #expect(await probe.starts == 2)
        #expect(await probe.active == 2)

        await gate.open(firstOld)
        #expect(try #require(await startIterator.next()) == "new")
        let afterFirstRelease = await probe.maxActive
        #expect(afterFirstRelease <= 2)
        await gate.open(secondOld)
        #expect(try #require(await startIterator.next()) == "new")
        for task in newTasks {
            #expect(await task.value != nil)
        }
        let finalMaxActive = await probe.maxActive
        #expect(finalMaxActive == 2)
        #expect(await probe.starts == 4)
        startContinuation.finish()
        registrations.finish()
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

    func openAll(_ ids: [String]) {
        for id in ids { open(id) }
    }
}

@MainActor
private final class ArtworkRegistrationProbe {
    private var events: [(ArtworkKey, Int)] = []
    private var waiter: CheckedContinuation<Void, Never>?
    private var finished = false

    func record(_ key: ArtworkKey, _ count: Int) {
        events.append((key, count))
        waiter?.resume()
        waiter = nil
    }

    func next(where matches: (ArtworkKey, Int) -> Bool) async -> (ArtworkKey, Int)? {
        while true {
            if let index = events.firstIndex(where: { event in
                matches(event.0, event.1)
            }) {
                return events.remove(at: index)
            }
            if finished { return nil }
            await withCheckedContinuation { continuation in
                waiter = continuation
            }
        }
    }

    func finish() {
        finished = true
        waiter?.resume()
        waiter = nil
    }
}

private actor ArtworkProbe {
    private(set) var active = 0
    private(set) var maxActive = 0
    private(set) var starts = 0
    private(set) var leaves = 0
    private(set) var lastLoaderCancelled: Bool?
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var leaveWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func enter() {
        active += 1
        starts += 1
        maxActive = max(maxActive, active)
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

    func leave(cancelled: Bool) {
        active -= 1
        leaves += 1
        lastLoaderCancelled = cancelled
        var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
        for (target, continuation) in leaveWaiters {
            if leaves >= target {
                continuation.resume()
            } else {
                remaining.append((target, continuation))
            }
        }
        leaveWaiters = remaining
    }

    func waitForStarts(_ count: Int) async {
        if starts >= count { return }
        await withCheckedContinuation { continuation in
            startWaiters.append((count, continuation))
        }
    }

    func waitForLeaves(_ count: Int) async {
        if leaves >= count { return }
        await withCheckedContinuation { continuation in
            leaveWaiters.append((count, continuation))
        }
    }
}
