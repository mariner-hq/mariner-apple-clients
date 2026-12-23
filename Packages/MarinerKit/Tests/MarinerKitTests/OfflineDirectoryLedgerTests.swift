import Foundation
import Testing
@testable import MarinerKit

private final class CheckpointSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        let pending: [CheckedContinuation<Void, Never>] = lock.withLock {
            signalled = true
            let current = waiters
            waiters.removeAll()
            return current
        }
        for waiter in pending { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                if signalled { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

private final class CheckpointCounter: @unchecked Sendable {
    private let target: Int
    private let reached = CheckpointSignal()
    private let lock = NSLock()
    private var count = 0

    init(target: Int) {
        self.target = target
    }

    func increment() {
        let isReached = lock.withLock {
            count += 1
            return count >= target
        }
        if isReached { reached.signal() }
    }

    func wait() async {
        await reached.wait()
    }
}

private final class CheckpointEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    private var active = 0
    private var maxActive = 0

    var all: [String] { lock.withLock { events } }
    var admits: Int { lock.withLock { events.filter { $0 == "admit" }.count } }
    var starts: [String] { lock.withLock { events.filter { $0.hasPrefix("start:") } } }
    var activeCount: Int { lock.withLock { active } }
    var maxConcurrent: Int { lock.withLock { maxActive } }

    func append(_ event: String) {
        lock.withLock { events.append(event) }
    }

    func begin(_ name: String) {
        lock.withLock {
            active += 1
            maxActive = max(maxActive, active)
            events.append("start:\(name)")
        }
    }

    func end(_ name: String) {
        lock.withLock {
            active -= 1
            events.append("end:\(name)")
        }
    }
}

@MainActor
@Suite("Offline directory ledger")
struct OfflineDirectoryLedgerTests {
    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), "Timed out waiting for condition")
    }

    private func temporaryRoot() -> URL {
        URL.temporaryDirectory.appendingPathComponent("mariner-ledger-\(UUID().uuidString)", isDirectory: true)
    }

    private func preparedItem(
        id: String = "d1",
        mediaItemId: String = "m1",
        title: String = "Arrival",
        bytes: Int
    ) throws -> DownloadItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
        {"id":"\(id)","user_id":"u1","media_item_id":"\(mediaItemId)","title":"\(title)",
         "status":"ready","tier_name":"720p","container":"mp4","video_codec":"h264",
         "audio_codec":"aac","estimated_bytes":\(bytes),"file_size":\(bytes),"created_at":1700000000}
        """
        return try decoder.decode(DownloadItem.self, from: Data(json.utf8))
    }

    private func staged(_ data: Data) throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent("ledger-stage-\(UUID().uuidString).mp4")
        try data.write(to: url)
        return url
    }

    private func makeRetiringStore(
        root: URL,
        item: DownloadItem,
        data: Data
    ) async throws -> (DownloadsStore, OfflinePlaybackCopy) {
        let repository = OfflineRepository(directory: root, userID: "u1")
        _ = try await repository.commit(try staged(data), item: item)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await store.restoreLocalCopies()
        let copy = try #require(store.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        #expect(await store.saveLocalResume(for: copy, position: 40, duration: 100))
        store.prepareOutgoingCheckpoint()
        store.invalidate()
        return (store, copy)
    }

    @Test("overlapping concurrent submissions admit and run in strict FIFO order")
    func overlappingSubmissionsSerialize() async throws {
        let log = CheckpointEventLog()
        let ledger = OfflineDirectoryLedger(onAdmit: { log.append("admit") })
        let directory = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstStarted = CheckpointSignal()
        let firstRelease = CheckpointSignal()

        let first = Task {
            await ledger.enqueue(in: directory, kind: .serialized) {
                log.begin("first")
                firstStarted.signal()
                await firstRelease.wait()
                log.end("first")
                return 0
            }
        }
        await firstStarted.wait()
        let gates = (0..<4).map { _ in CheckpointSignal() }
        let others = (0..<4).map { index in
            Task {
                await ledger.enqueue(in: directory, kind: .serialized) {
                    log.begin("op\(index)")
                    await gates[index].wait()
                    log.end("op\(index)")
                    return index
                }
            }
        }
        try await waitUntil { log.admits == 5 }
        #expect(log.starts == ["start:first"])
        #expect(log.maxConcurrent == 1)

        firstRelease.signal()
        var released = Set<Int>()
        while released.count < gates.count {
            try await waitUntil {
                log.starts.contains { name in
                    guard name.hasPrefix("start:op") else { return false }
                    return Int(name.dropFirst("start:op".count)).map { !released.contains($0) } ?? false
                }
            }
            let pending = log.starts.compactMap { name -> Int? in
                guard name.hasPrefix("start:op") else { return nil }
                return Int(name.dropFirst("start:op".count))
            }.first { !released.contains($0) }
            let index = try #require(pending)
            #expect(log.maxConcurrent == 1)
            released.insert(index)
            gates[index].signal()
        }
        #expect(try await first.value.get() == 0)
        for task in others {
            _ = try await task.value.get()
        }
        #expect(log.maxConcurrent == 1)
        #expect(log.starts.count == 5)
        #expect(ledger.pendingOperationCount(in: directory) == 0)
        #expect(ledger.retainedDirectoryCount == 0)
    }

    @Test("reversed waiter cleanup still prunes idle directory state")
    func reversedWaiterCleanupPrunesState() async throws {
        let directory = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: directory) }
        let admitted = CheckpointCounter(target: 2)
        let firstStarted = CheckpointSignal()
        let tailCleaned = CheckpointSignal()
        let cleanupLog = CheckpointEventLog()
        let ledger = OfflineDirectoryLedger(
            onAdmit: { admitted.increment() },
            cleanupHook: { isTail, cleanup in
                if isTail {
                    cleanupLog.append("cleanup:tail")
                    cleanup()
                    tailCleaned.signal()
                } else {
                    await tailCleaned.wait()
                    cleanupLog.append("cleanup:earlier")
                    cleanup()
                }
            }
        )
        let first = Task {
            await ledger.enqueue(in: directory, kind: .serialized) {
                firstStarted.signal()
                await admitted.wait()
                return 1
            }
        }
        await firstStarted.wait()
        let second = Task {
            await ledger.enqueue(in: directory, kind: .serialized) { 2 }
        }
        await admitted.wait()
        #expect(try await first.value.get() == 1)
        #expect(try await second.value.get() == 2)
        #expect(cleanupLog.all == ["cleanup:tail", "cleanup:earlier"])
        #expect(ledger.pendingOperationCount(in: directory) == 0)
        #expect(ledger.retainedDirectoryCount == 0)
    }

    @Test("cancelling a queued commit preserves the previous copy and staged cleanup")
    func queuedCommitCancellation() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let oldData = Data("old!!".utf8)
        let old = try preparedItem(title: "Old", bytes: oldData.count)
        _ = try await repository.commit(try staged(oldData), item: old)
        let newData = Data("new-video".utf8)
        let new = try preparedItem(title: "New", bytes: newData.count)
        let stagedNew = try staged(newData)
        let sentinelStarted = CheckpointSignal()
        let sentinelRelease = CheckpointSignal()
        defer { sentinelRelease.signal() }
        let sentinel = Task {
            _ = await OfflineDirectoryLedger.shared.enqueue(in: root, kind: .serialized) {
                sentinelStarted.signal()
                await sentinelRelease.wait()
            }
        }
        await sentinelStarted.wait()
        let commit = Task { try await repository.commit(stagedNew, item: new) }
        try await waitUntil {
            OfflineDirectoryLedger.shared.pendingOperationCount(in: root) == 2
        }
        commit.cancel()
        sentinelRelease.signal()
        _ = await sentinel.value
        await #expect(throws: CancellationError.self) {
            _ = try await commit.value
        }
        #expect(!FileManager.default.fileExists(atPath: stagedNew.path))
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let copies = try await reopened.restore()
        #expect(copies.map(\.item) == [old])
        #expect(try Data(contentsOf: try #require(copies.first).url) == oldData)
        let folder = try #require(copies.first).url.deletingLastPathComponent()
        let entries = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!entries.contains { $0.hasPrefix(".txn-") })
        #expect(OfflineDirectoryLedger.shared.pendingOperationCount(in: root) == 0)
    }

    @Test("cancelling a queued restore still throws cancellation and keeps copies")
    func queuedRestoreCancellation() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("restore-cancel".utf8)
        let item = try preparedItem(bytes: data.count)
        let repository = OfflineRepository(directory: root, userID: "u1")
        _ = try await repository.commit(try staged(data), item: item)
        let sentinelStarted = CheckpointSignal()
        let sentinelRelease = CheckpointSignal()
        defer { sentinelRelease.signal() }
        let sentinel = Task {
            _ = await OfflineDirectoryLedger.shared.enqueue(in: root, kind: .serialized) {
                sentinelStarted.signal()
                await sentinelRelease.wait()
            }
        }
        await sentinelStarted.wait()
        let restore = Task {
            try await OfflineRepository(directory: root, userID: "u1").restore()
        }
        try await waitUntil {
            OfflineDirectoryLedger.shared.pendingOperationCount(in: root) == 2
        }
        restore.cancel()
        sentinelRelease.signal()
        _ = await sentinel.value
        await #expect(throws: CancellationError.self) {
            _ = try await restore.value
        }
        let copies = try await OfflineRepository(directory: root, userID: "u1").restore()
        #expect(copies.map(\.item) == [item])
        #expect(try Data(contentsOf: try #require(copies.first).url) == data)
    }

    @Test("queued retiring write admitted before deadline rejects when it runs later")
    func queuedRetiringWriteRejectsAfterDeadline() async throws {
        let log = CheckpointEventLog()
        let ledger = OfflineDirectoryLedger(onAdmit: { log.append("admit") })
        let directory = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: directory) }
        let checkpoint = ledger.beginOutgoingCheckpoint(in: directory)
        let sentinelStarted = CheckpointSignal()
        let sentinelRelease = CheckpointSignal()
        let sentinel = Task {
            await ledger.enqueue(in: directory, kind: .serialized) {
                sentinelStarted.signal()
                await sentinelRelease.wait()
                return 0
            }
        }
        await sentinelStarted.wait()
        let retiring = Task {
            await ledger.enqueue(in: directory, kind: .serialized) {
                log.append("retiring-start")
                guard ledger.validateOutgoingCheckpoint(
                    in: directory,
                    token: checkpoint.token,
                    epoch: checkpoint.epoch
                ) else { throw StaleOfflineCopy() }
                log.append("retiring-commit")
                return 1
            }
        }
        try await waitUntil { log.admits == 2 }
        #expect(ledger.pendingOperationCount(in: directory) == 2)
        ledger.endOutgoingCheckpoint(in: directory, token: checkpoint.token)
        sentinelRelease.signal()
        _ = await sentinel.value
        let result = await retiring.value
        #expect(throws: StaleOfflineCopy.self) { try result.get() }
        #expect(log.all.contains("retiring-start"))
        #expect(!log.all.contains("retiring-commit"))
        #expect(ledger.retainedDirectoryCount == 0)
    }

    @Test("retiring write queued before deletion cannot commit")
    func retiringWriteVsDeletion() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("retiring-delete".utf8)
        let item = try preparedItem(bytes: data.count)
        let (store, copy) = try await makeRetiringStore(root: root, item: item, data: data)
        defer { store.finishOutgoingCheckpoint() }
        let other = OfflineRepository(directory: root, userID: "u1")
        let diskCopy = try #require(try await other.restore().first)
        let sentinelStarted = CheckpointSignal()
        let sentinelRelease = CheckpointSignal()
        defer { sentinelRelease.signal() }
        let sentinel = Task {
            _ = await OfflineDirectoryLedger.shared.enqueue(in: root, kind: .serialized) {
                sentinelStarted.signal()
                await sentinelRelease.wait()
            }
        }
        await sentinelStarted.wait()
        let retiring = Task {
            await PlaybackProgressScope.$isFinalWrite.withValue(true) {
                await store.saveLocalResume(for: copy, position: 42, duration: 100)
            }
        }
        try await waitUntil {
            OfflineDirectoryLedger.shared.pendingOperationCount(in: root) == 2
        }
        let deletion = Task { try await other.delete(diskCopy) }
        try await waitUntil {
            OfflineDirectoryLedger.shared.pendingOperationCount(in: root) == 3
        }
        sentinelRelease.signal()
        _ = await sentinel.value
        #expect(!(await retiring.value))
        try await deletion.value
        let reopened = try await OfflineRepository(directory: root, userID: "u1").restore()
        #expect(reopened.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: diskCopy.url.path))
    }

    @Test("retiring write queued before replacement cannot overwrite new copy")
    func retiringWriteVsReplacement() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("retiring-replace".utf8)
        let item = try preparedItem(title: "Original", bytes: data.count)
        let (store, copy) = try await makeRetiringStore(root: root, item: item, data: data)
        defer { store.finishOutgoingCheckpoint() }
        let other = OfflineRepository(directory: root, userID: "u1")
        _ = try await other.restore()
        let sentinelStarted = CheckpointSignal()
        let sentinelRelease = CheckpointSignal()
        defer { sentinelRelease.signal() }
        let sentinel = Task {
            _ = await OfflineDirectoryLedger.shared.enqueue(in: root, kind: .serialized) {
                sentinelStarted.signal()
                await sentinelRelease.wait()
            }
        }
        await sentinelStarted.wait()
        let retiring = Task {
            await PlaybackProgressScope.$isFinalWrite.withValue(true) {
                await store.saveLocalResume(for: copy, position: 42, duration: 100)
            }
        }
        try await waitUntil {
            OfflineDirectoryLedger.shared.pendingOperationCount(in: root) == 2
        }
        let replacementData = Data("replacement-video".utf8)
        let replacement = try preparedItem(title: "Replacement", bytes: replacementData.count)
        let replacementStaged = try staged(replacementData)
        let replacementTask = Task {
            try await other.commit(replacementStaged, item: replacement)
        }
        try await waitUntil {
            OfflineDirectoryLedger.shared.pendingOperationCount(in: root) == 3
        }
        sentinelRelease.signal()
        _ = await sentinel.value
        #expect(!(await retiring.value))
        let newCopy = try await replacementTask.value
        #expect(newCopy.item.title == "Replacement")
        #expect(newCopy.resume?.positionSeconds == 40)
        let restored = try #require(try await OfflineRepository(directory: root, userID: "u1").restore().first)
        #expect(restored.item.title == "Replacement")
        #expect(restored.resume?.positionSeconds == 40)
    }

    @Test("replacement admitted before retiring write rejects the later queued writer")
    func replacementAdmittedBeforeRetiringWrite() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("retiring-replace-order".utf8)
        let item = try preparedItem(title: "Original", bytes: data.count)
        let (store, copy) = try await makeRetiringStore(root: root, item: item, data: data)
        defer { store.finishOutgoingCheckpoint() }
        let other = OfflineRepository(directory: root, userID: "u1")
        _ = try await other.restore()
        let sentinelStarted = CheckpointSignal()
        let sentinelRelease = CheckpointSignal()
        defer { sentinelRelease.signal() }
        let sentinel = Task {
            _ = await OfflineDirectoryLedger.shared.enqueue(in: root, kind: .serialized) {
                sentinelStarted.signal()
                await sentinelRelease.wait()
            }
        }
        await sentinelStarted.wait()
        let replacementData = Data("replacement-first-video".utf8)
        let replacement = try preparedItem(title: "Replacement First", bytes: replacementData.count)
        let replacementStaged = try staged(replacementData)
        let replacementTask = Task {
            try await other.commit(replacementStaged, item: replacement)
        }
        try await waitUntil {
            OfflineDirectoryLedger.shared.pendingOperationCount(in: root) == 2
        }
        let retiring = Task {
            await PlaybackProgressScope.$isFinalWrite.withValue(true) {
                await store.saveLocalResume(for: copy, position: 42, duration: 100)
            }
        }
        try await waitUntil {
            OfflineDirectoryLedger.shared.pendingOperationCount(in: root) == 3
        }
        sentinelRelease.signal()
        _ = await sentinel.value
        let newCopy = try await replacementTask.value
        #expect(!(await retiring.value))
        #expect(newCopy.item.title == "Replacement First")
        #expect(newCopy.resume?.positionSeconds == 40)
    }

    @Test("idle ledger state prunes while checkpoint tokens and epochs never repeat")
    func idleStatePrunesAndEpochRetention() async throws {
        let ledger = OfflineDirectoryLedger()
        let base = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        for index in 0..<20 {
            let directory = base.appendingPathComponent("account-\(index)")
            let result = await ledger.enqueue(in: directory, kind: .mutation) { index }
            #expect(try result.get() == index)
            #expect(ledger.pendingOperationCount(in: directory) == 0)
        }
        #expect(ledger.retainedDirectoryCount == 0)

        let directory = base.appendingPathComponent("checkpoint")
        let checkpoint = ledger.beginOutgoingCheckpoint(in: directory)
        #expect(ledger.retainedDirectoryCount == 1)
        let mutation = await ledger.enqueue(in: directory, kind: .resumeWrite) { 1 }
        #expect(try mutation.get() == 1)
        #expect(!ledger.validateOutgoingCheckpoint(
            in: directory,
            token: checkpoint.token,
            epoch: checkpoint.epoch
        ))
        ledger.endOutgoingCheckpoint(in: directory, token: checkpoint.token)
        #expect(ledger.retainedDirectoryCount == 0)

        let fresh = ledger.beginOutgoingCheckpoint(in: directory)
        #expect(fresh.token != checkpoint.token)
        #expect(fresh.epoch > checkpoint.epoch)
        #expect(ledger.validateOutgoingCheckpoint(
            in: directory,
            token: fresh.token,
            epoch: fresh.epoch
        ))
        #expect(!ledger.validateOutgoingCheckpoint(
            in: directory,
            token: checkpoint.token,
            epoch: checkpoint.epoch
        ))
        ledger.endOutgoingCheckpoint(in: directory, token: fresh.token)
        #expect(ledger.retainedDirectoryCount == 0)
    }
}
