import AVFoundation
import Foundation
import Testing
@testable import MarinerKit

private enum OfflineTestTransientError: Error {
    case unavailable
}

private final class OfflineTestProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var startedCount = 0
    private let handler: @Sendable (Int, URL) async throws -> Bool

    init(handler: @escaping @Sendable (Int, URL) async throws -> Bool) {
        self.handler = handler
    }

    func call(_ url: URL) async throws -> Bool {
        let current = lock.withLock {
            count += 1
            startedCount += 1
            return count
        }
        return try await handler(current, url)
    }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var started: Int {
        lock.lock()
        defer { lock.unlock() }
        return startedCount
    }
}

@MainActor
private final class OfflineTestRestoreGate {
    private(set) var started = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            started = true
        }
    }

    func release() {
        let pending = continuation
        continuation = nil
        pending?.resume()
    }
}

private actor OfflineTestProbeGate {
    private(set) var started = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            started = true
        }
    }

    func release() {
        let pending = continuation
        continuation = nil
        pending?.resume()
    }
}

private struct OfflineTestDiskRecord: Codable {
    let item: DownloadItem
    let bytes: Int
}

@discardableResult
private func seedOfflineTestCopy(
    root: URL,
    itemID: String = "movie",
    downloadID: String = "d1",
    title: String = "Offline Film",
    container: String = "wav",
    data: Data
) throws -> URL {
    let folder = root.appendingPathComponent(itemID, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let item = try decoder.decode(DownloadItem.self, from: Data("""
    {"id":"\(downloadID)","user_id":"u1","media_item_id":"\(itemID)",\
    "title":"\(title)","status":"ready","tier_name":"720p","container":"\(container)",\
    "video_codec":"h264","audio_codec":"aac","estimated_bytes":\(data.count),\
    "file_size":\(data.count),"created_at":1700000000}
    """.utf8))
    let diskName = "copy_\(OfflineDownloads.digest(item.id))"
    let mediaURL = folder.appendingPathComponent("\(diskName).\(item.fileExtension)")
    try data.write(to: mediaURL)
    try JSONEncoder().encode(OfflineTestDiskRecord(item: item, bytes: data.count))
        .write(to: folder.appendingPathComponent("\(diskName).json"))
    return mediaURL
}

private func offlineTestAudioData() throws -> Data {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let frameCount: AVAudioFrameCount = 3_200
    do {
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channel = try #require(buffer.floatChannelData)
        channel[0].update(repeating: 0, count: Int(buffer.frameLength))
        try file.write(from: buffer)
    }
    return try Data(contentsOf: url)
}

private func offlineTestRoot(_ label: String) -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mariner-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func seedOfflineTestResume(
    root: URL,
    itemID: String = "movie",
    downloadID: String = "d1",
    position: Double = 40,
    duration: Double = 100,
    updatedAt: Int = 100
) throws {
    let folder = root.appendingPathComponent(itemID, isDirectory: true)
    let record = OfflineResumeRecord(
        downloadId: downloadID,
        mediaItemId: itemID,
        positionSeconds: position,
        durationSeconds: duration,
        completed: false,
        updatedAt: updatedAt
    )
    let url = folder.appendingPathComponent(OfflineRepository.resumeFileName(for: downloadID))
    try JSONEncoder().encode(record).write(to: url)
}

@Suite("Offline downloads navigation policy")
struct OfflineDownloadsNavigationPolicyTests {
    @Test("full navigation always lists Downloads while simpler sets require local copies")
    func policy() {
        #expect(OfflineDownloadsNavigationPolicy.allowsDownloads(for: .full, hasLocalCopies: false))
        #expect(OfflineDownloadsNavigationPolicy.allowsDownloads(for: .full, hasLocalCopies: true))
        for navigation in [MarinerNavSet.simple, .kid] {
            #expect(
                !OfflineDownloadsNavigationPolicy.allowsDownloads(
                    for: navigation,
                    hasLocalCopies: false
                )
            )
            #expect(
                OfflineDownloadsNavigationPolicy.allowsDownloads(
                    for: navigation,
                    hasLocalCopies: true
                )
            )
        }
    }
}

@Suite("Offline playback availability")
@MainActor
struct OfflinePlaybackAvailabilityTests {
    @Test("DownloadsStore publishes scoped copy generations and clears on invalidation")
    func snapshotHook() async throws {
        let root = offlineTestRoot("snapshot")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineTestCopy(
            root: root,
            itemID: "second",
            downloadID: "d2",
            data: Data("second".utf8)
        )
        try seedOfflineTestCopy(
            root: root,
            itemID: "first",
            downloadID: "d1",
            data: Data("first".utf8)
        )
        let store = DownloadsStore(directory: root)
        #expect(store.localCopiesSnapshot == .empty)

        await store.restoreLocalCopies()
        let restored = store.localCopiesSnapshot
        #expect(restored.generation == 1)
        #expect(restored.copies.map(\.downloadID) == ["d1", "d2"])
        #expect(restored.copies.map(\.mediaItemID) == ["first", "second"])
        #expect(Set(restored.copies.map(\.generation)).count == 2)
        #expect(!restored.isInvalidated)

        store.invalidate()
        let invalidated = store.localCopiesSnapshot
        #expect(invalidated.generation == restored.generation &+ 1)
        #expect(invalidated.isInvalidated)
        #expect(invalidated.copies.isEmpty)
    }

    @Test("real local files validate and reject corrupt, zero and missing copies")
    func realFiles() async throws {
        let audio = try offlineTestAudioData()

        let validRoot = offlineTestRoot("valid")
        defer { try? FileManager.default.removeItem(at: validRoot) }
        try seedOfflineTestCopy(root: validRoot, data: audio)
        let validStore = DownloadsStore(directory: validRoot)
        let valid = OfflinePlaybackAvailability()
        await valid.refresh(downloads: validStore) { true }
        #expect(valid.hasValidatedPlayableCopies)

        let corruptRoot = offlineTestRoot("corrupt")
        defer { try? FileManager.default.removeItem(at: corruptRoot) }
        try seedOfflineTestCopy(
            root: corruptRoot,
            data: Data(repeating: 0x42, count: 1024)
        )
        let corruptStore = DownloadsStore(directory: corruptRoot)
        let corrupt = OfflinePlaybackAvailability()
        await corrupt.refresh(downloads: corruptStore) { true }
        #expect(corruptStore.localPlaybackCopy(for: "movie", downloadID: "d1") != nil)
        #expect(!corrupt.hasValidatedPlayableCopies)

        let zeroRoot = offlineTestRoot("zero")
        defer { try? FileManager.default.removeItem(at: zeroRoot) }
        let zeroURL = try seedOfflineTestCopy(root: zeroRoot, data: audio)
        let zeroStore = DownloadsStore(directory: zeroRoot)
        await zeroStore.restoreLocalCopies()
        try Data().write(to: zeroURL)
        let zero = OfflinePlaybackAvailability()
        await zero.refresh(downloads: zeroStore) { true }
        #expect(!zero.hasValidatedPlayableCopies)

        let missingRoot = offlineTestRoot("missing")
        defer { try? FileManager.default.removeItem(at: missingRoot) }
        let missingURL = try seedOfflineTestCopy(root: missingRoot, data: audio)
        let missingStore = DownloadsStore(directory: missingRoot)
        await missingStore.restoreLocalCopies()
        try FileManager.default.removeItem(at: missingURL)
        let missing = OfflinePlaybackAvailability()
        await missing.refresh(downloads: missingStore) { true }
        #expect(!missing.hasValidatedPlayableCopies)
    }

    @Test("late restoration publishes only after validation completes")
    func lateRestore() async throws {
        let root = offlineTestRoot("late")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineTestCopy(root: root, data: Data("media".utf8))
        let store = DownloadsStore(directory: root)
        let restoreGate = OfflineTestRestoreGate()
        let probe = OfflineTestProbe { _, _ in true }
        let availability = OfflinePlaybackAvailability(
            restore: { store in
                await restoreGate.wait()
                await store.restoreLocalCopies()
            },
            probe: { try await probe.call($0) }
        )

        let task = Task { await availability.refresh(downloads: store) { true } }
        while !restoreGate.started {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(!availability.hasValidatedPlayableCopies)
        #expect(store.localCopiesSnapshot.copies.isEmpty)

        restoreGate.release()
        await task.value
        #expect(availability.hasValidatedPlayableCopies)
        #expect(store.localCopiesSnapshot.copies.count == 1)
        #expect(probe.calls == 1)
    }

    @Test("validation cache reuses copy generation and re-probes a new generation")
    func scopedGenerationCache() async throws {
        let root = offlineTestRoot("cache")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineTestCopy(root: root, data: Data("media".utf8))
        let probe = OfflineTestProbe { _, _ in true }
        let availability = OfflinePlaybackAvailability(
            restore: { await $0.restoreLocalCopies() },
            probe: { try await probe.call($0) }
        )

        let firstStore = DownloadsStore(directory: root)
        await availability.refresh(downloads: firstStore) { true }
        #expect(availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 1)

        await availability.refresh(downloads: firstStore) { true }
        #expect(availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 1)

        let secondStore = DownloadsStore(directory: root)
        await availability.refresh(downloads: secondStore) { true }
        #expect(availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 2)
        #expect(
            firstStore.localCopiesSnapshot.copies.first?.generation
                != secondStore.localCopiesSnapshot.copies.first?.generation
        )
    }

    @Test("default fallback validation shares the DownloadsStore probe cache with Home local validation")
    func sharedValidationReuse() async throws {
        let root = offlineTestRoot("shared-cache")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineTestCopy(root: root, data: Data("media".utf8))
        try seedOfflineTestResume(root: root)
        let probe = OfflineTestProbe { _, _ in true }
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { try await probe.call($0) }
        )
        defer { store.invalidate() }
        let home = HomeLocalContinueWatchingStore()
        await home.refresh(downloads: store) { true }
        #expect(home.resolution.inProgress.map(\.downloadID) == ["d1"])
        #expect(probe.calls == 1)

        let availability = OfflinePlaybackAvailability()
        await availability.refresh(downloads: store) { true }
        #expect(availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 1)
        await availability.refresh(downloads: store) { true }
        #expect(availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 1)
        await home.refresh(downloads: store) { true }
        #expect(probe.calls == 1)
    }

    @Test("default fallback validation coalesces a slow probe with Home local validation")
    func sharedValidationCoalescesSlowProbe() async throws {
        let root = offlineTestRoot("shared-slow")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineTestCopy(root: root, data: Data("media".utf8))
        try seedOfflineTestResume(root: root)
        let gate = OfflineTestProbeGate()
        let probe = OfflineTestProbe { _, _ in
            await gate.wait()
            return true
        }
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { try await probe.call($0) }
        )
        defer { store.invalidate() }
        let home = HomeLocalContinueWatchingStore()
        let availability = OfflinePlaybackAvailability()
        let homeTask = Task { await home.refresh(downloads: store) { true } }
        let availabilityTask = Task { await availability.refresh(downloads: store) { true } }
        while probe.started == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(probe.started == 1)
        await gate.release()
        await homeTask.value
        await availabilityTask.value
        #expect(home.resolution.inProgress.map(\.downloadID) == ["d1"])
        #expect(availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 1)
    }

    @Test("default fallback validation retries transient failures but not permanent unsupported copies")
    func sharedValidationTransientAndPermanent() async throws {
        let root = offlineTestRoot("shared-transient")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineTestCopy(root: root, data: Data("media".utf8))
        try seedOfflineTestResume(root: root)
        let transientProbe = OfflineTestProbe { call, _ in
            if call == 1 { throw OfflineTestTransientError.unavailable }
            return true
        }
        let transientStore = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { try await transientProbe.call($0) }
        )
        defer { transientStore.invalidate() }
        let availability = OfflinePlaybackAvailability()
        await availability.refresh(downloads: transientStore) { true }
        #expect(!availability.hasValidatedPlayableCopies)
        #expect(transientProbe.calls == 1)
        await availability.refresh(downloads: transientStore) { true }
        #expect(availability.hasValidatedPlayableCopies)
        #expect(transientProbe.calls == 2)
        await availability.refresh(downloads: transientStore) { true }
        #expect(availability.hasValidatedPlayableCopies)
        #expect(transientProbe.calls == 2)

        let unsupportedRoot = offlineTestRoot("shared-unsupported")
        defer { try? FileManager.default.removeItem(at: unsupportedRoot) }
        try seedOfflineTestCopy(root: unsupportedRoot, data: Data("media".utf8))
        let unsupportedProbe = OfflineTestProbe { _, _ in false }
        let unsupportedStore = DownloadsStore(
            directory: unsupportedRoot,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { try await unsupportedProbe.call($0) }
        )
        defer { unsupportedStore.invalidate() }
        let unsupportedAvailability = OfflinePlaybackAvailability()
        await unsupportedAvailability.refresh(downloads: unsupportedStore) { true }
        #expect(!unsupportedAvailability.hasValidatedPlayableCopies)
        #expect(unsupportedProbe.calls == 1)
        await unsupportedAvailability.refresh(downloads: unsupportedStore) { true }
        #expect(!unsupportedAvailability.hasValidatedPlayableCopies)
        #expect(unsupportedProbe.calls == 1)
    }

    @Test("transient failures are not cached and are retried on the next refresh")
    func transientFailureNotCached() async throws {
        let root = offlineTestRoot("transient")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineTestCopy(root: root, data: Data("media".utf8))
        let probe = OfflineTestProbe { _, _ in throw OfflineTestTransientError.unavailable }
        let availability = OfflinePlaybackAvailability(
            restore: { await $0.restoreLocalCopies() },
            probe: { try await probe.call($0) }
        )
        let store = DownloadsStore(directory: root)

        await availability.refresh(downloads: store) { true }
        #expect(!availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 1)

        await availability.refresh(downloads: store) { true }
        #expect(!availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 2)
    }

    @Test("cancellation stops the scan promptly and does not cache the result")
    func cancellationNotCached() async throws {
        let root = offlineTestRoot("cancel")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineTestCopy(root: root, data: Data("media".utf8))
        let probe = OfflineTestProbe { call, _ in
            if call == 1 {
                try await Task.sleep(for: .seconds(30))
            }
            return true
        }
        let availability = OfflinePlaybackAvailability(
            restore: { await $0.restoreLocalCopies() },
            probe: { try await probe.call($0) }
        )
        let store = DownloadsStore(directory: root)
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { await availability.refresh(downloads: store) { true } }
        while probe.started == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        task.cancel()
        await task.value
        #expect(clock.now - start < .seconds(5))
        #expect(!availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 1)

        await availability.refresh(downloads: store) { true }
        #expect(availability.hasValidatedPlayableCopies)
        #expect(probe.calls == 2)
    }

    @Test("account and store changes during validation discard the stale result")
    func rechecksAfterSuspension() async throws {
        let root = offlineTestRoot("suspend")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedOfflineTestCopy(root: root, data: Data("media".utf8))
        let store = DownloadsStore(directory: root)
        await store.restoreLocalCopies()

        let probeGate = OfflineTestProbeGate()
        let probe = OfflineTestProbe { _, _ in
            await probeGate.wait()
            return true
        }
        let availability = OfflinePlaybackAvailability(
            restore: { await $0.restoreLocalCopies() },
            probe: { try await probe.call($0) }
        )
        var isCurrent = true
        let accountTask = Task { await availability.refresh(downloads: store) { isCurrent } }
        while !(await probeGate.started) {
            try await Task.sleep(for: .milliseconds(1))
        }
        isCurrent = false
        await probeGate.release()
        await accountTask.value
        #expect(!availability.hasValidatedPlayableCopies)

        let snapshotGate = OfflineTestProbeGate()
        let snapshotProbe = OfflineTestProbe { _, _ in
            await snapshotGate.wait()
            return true
        }
        let snapshotAvailability = OfflinePlaybackAvailability(
            restore: { await $0.restoreLocalCopies() },
            probe: { try await snapshotProbe.call($0) }
        )
        let snapshotTask = Task {
            await snapshotAvailability.refresh(downloads: store) { true }
        }
        while !(await snapshotGate.started) {
            try await Task.sleep(for: .milliseconds(1))
        }
        store.invalidate()
        await snapshotGate.release()
        await snapshotTask.value
        #expect(!snapshotAvailability.hasValidatedPlayableCopies)
    }
}
