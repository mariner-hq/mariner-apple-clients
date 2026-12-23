import Foundation
import Testing
@testable import MarinerKit

private enum HomeValidationTestError: Error {
    case transient
}

private struct HomeValidationTestRecord: Codable {
    let item: DownloadItem
    let bytes: Int
}

private struct HomeValidationSeed {
    let itemID: String
    let downloadID: String
    var title: String? = nil
    var position: Double? = 40
    var duration: Double? = 100
    var completed: Bool = false
    var updatedAt: Int = 100
    var createdAt: Int = 1_700_000_000
}

private func homeValidationRoot(_ label: String) -> URL {
    let root = URL.temporaryDirectory
        .appendingPathComponent("mariner-home-validation-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func homeValidationDiskKey(_ downloadID: String) -> String {
    "copy_\(OfflineDownloads.digest(downloadID))"
}

@discardableResult
private func seedHomeValidationCopy(root: URL, _ seed: HomeValidationSeed) throws -> URL {
    let folder = root.appendingPathComponent(OfflineDownloads.storageName(seed.itemID), isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let item = try decoder.decode(DownloadItem.self, from: Data("""
    {"id":"\(seed.downloadID)","user_id":"u1","media_item_id":"\(seed.itemID)",\
    "title":"\(seed.title ?? seed.itemID)","status":"ready","tier_name":"720p","container":"mp4",\
    "video_codec":"h264","audio_codec":"aac","estimated_bytes":12,\
    "file_size":12,"created_at":\(seed.createdAt)}
    """.utf8))
    let diskName = homeValidationDiskKey(seed.downloadID)
    let mediaURL = folder.appendingPathComponent("\(diskName).mp4")
    try Data("media-bytes!".utf8).write(to: mediaURL)
    try JSONEncoder().encode(HomeValidationTestRecord(item: item, bytes: 12))
        .write(to: folder.appendingPathComponent("\(diskName).json"))
    if let position = seed.position, let duration = seed.duration {
        let record = OfflineResumeRecord(
            downloadId: seed.downloadID,
            mediaItemId: seed.itemID,
            positionSeconds: position,
            durationSeconds: duration,
            completed: seed.completed,
            updatedAt: seed.updatedAt
        )
        let resumeURL = folder.appendingPathComponent(
            OfflineRepository.resumeFileName(for: seed.downloadID)
        )
        try JSONEncoder().encode(record).write(to: resumeURL)
    }
    return mediaURL
}

private func homeValidationMedia(
    _ id: String,
    title: String? = nil,
    position: Double? = 30,
    duration: Double? = 100,
    missingSince: Int? = nil
) -> MediaItem {
    MediaItem(
        id: id,
        libraryId: "movies",
        title: title ?? id,
        positionSeconds: position,
        durationSeconds: duration,
        missingSince: missingSince
    )
}

private func homeValidationResume(
    _ itemID: String,
    downloadID: String,
    position: Double = 40,
    duration: Double = 100,
    completed: Bool = false,
    updatedAt: Int = 100
) -> HomeLocalContinueWatchingEvent {
    HomeLocalContinueWatchingEvent(
        itemID: itemID,
        downloadID: downloadID,
        title: itemID,
        resume: PlaybackState(
            mediaItemId: itemID,
            positionSeconds: position,
            durationSeconds: duration,
            completed: completed,
            updatedAt: updatedAt
        ),
        isPlayable: true
    )
}

private actor HomeValidationProbeLatch {
    private var started: [String] = []
    private var active = 0
    private var maxActive = 0
    private var continuations: [String: CheckedContinuation<Void, Never>] = [:]
    private var released: Set<String> = []
    private var open = false

    func wait(for id: String) async {
        started.append(id)
        active += 1
        maxActive = max(maxActive, active)
        if !open && !released.contains(id) {
            await withCheckedContinuation { continuation in
                if open || released.contains(id) {
                    continuation.resume()
                } else {
                    continuations[id] = continuation
                }
            }
        }
        active -= 1
    }

    func release(_ id: String) {
        released.insert(id)
        continuations.removeValue(forKey: id)?.resume()
    }

    func releaseAll() {
        open = true
        let pending = Array(continuations.values)
        continuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }

    var startedIDs: [String] { started }
    var maxActiveCount: Int { maxActive }
}

private actor HomeValidationProbeScript {
    enum Outcome: Sendable {
        case failOnceThenPlayable
        case alwaysUnsupported
    }

    private let outcome: Outcome
    private var calls = 0

    init(_ outcome: Outcome) {
        self.outcome = outcome
    }

    func probe() throws -> Bool {
        calls += 1
        switch outcome {
        case .failOnceThenPlayable:
            if calls == 1 { throw HomeValidationTestError.transient }
            return true
        case .alwaysUnsupported:
            return false
        }
    }

    var count: Int { calls }
}

private func homeValidationWaitUntil(
    timeout: Duration = .seconds(5),
    _ condition: @MainActor () async -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while await !condition() {
        if ContinuousClock.now >= deadline {
            Issue.record("Timed out waiting for Home validation state")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Suite("Home Continue Watching source selection")
struct HomeContinueWatchingSourceSelectionTests {
    @Test("server-selected cards and spotlight resume entries always name explicit server playback")
    func serverSelectionExplicitBeforeAndAfterResolution() {
        let server = homeValidationMedia("m1", title: "Arrival", position: 30, duration: 100)
        let unresolved = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: server)],
            local: .empty
        )
        let unresolvedEntry = unresolved.first
        #expect(unresolvedEntry?.requiresServerPlayback == true)
        #expect(unresolvedEntry?.usesLocalPlayback == false)
        #expect(unresolvedEntry?.playDownloadID == nil)
        #expect(unresolvedEntry?.playbackTarget == .server(itemID: "m1"))
        #expect(unresolvedEntry?.positionSeconds == 30)

        let savedNoResume = HomeLocalContinueWatchingResolution(
            inProgress: [],
            completed: [:],
            localCopyItemIDs: ["m1"]
        )
        let savedEntry = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: server)],
            local: savedNoResume
        ).first
        #expect(savedEntry?.hasLocalCopy == true)
        #expect(savedEntry?.requiresServerPlayback == true)
        #expect(savedEntry?.playbackTarget == .server(itemID: "m1"))

        let localSelected = HomeContinueWatching.resolveLocal([
            homeValidationResume("m1", downloadID: "d-old", position: 20, updatedAt: 100),
            homeValidationResume("m1", downloadID: "d-new", position: 60, updatedAt: 200),
        ])
        let localEntry = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: server)],
            local: localSelected
        ).first
        #expect(localEntry?.requiresServerPlayback == false)
        #expect(localEntry?.usesLocalPlayback == true)
        #expect(localEntry?.playDownloadID == "d-new")
        #expect(localEntry?.playbackTarget == .local(itemID: "m1", downloadID: "d-new"))
        #expect(localEntry?.positionSeconds == 60)
        #expect(localEntry?.displayTitle == "Arrival")

        let serverNewer = HomeContinueWatching.resolve(
            server: [
                HomeServerContinueWatchingEvent(
                    item: homeValidationMedia("m1", title: "Arrival", position: 10, duration: 100),
                    updatedAt: 300
                ),
            ],
            local: localSelected
        ).first
        #expect(serverNewer?.hasLocalCopy == true)
        #expect(serverNewer?.usesLocalPlayback == false)
        #expect(serverNewer?.playDownloadID == nil)
        #expect(serverNewer?.requiresServerPlayback == true)
        #expect(serverNewer?.playbackTarget == .server(itemID: "m1"))
        #expect(serverNewer?.positionSeconds == 10)

        let localOnly = HomeContinueWatching.resolve(
            server: [],
            local: localSelected
        ).first
        #expect(localOnly?.isLocalOnly == true)
        #expect(localOnly?.requiresServerPlayback == false)
        #expect(localOnly?.playbackTarget == .local(itemID: "m1", downloadID: "d-new"))

        let missing = homeValidationMedia("gone", position: 10, duration: 100, missingSince: 1)
        let missingEntry = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: missing)],
            local: .empty
        ).first
        #expect(missingEntry?.requiresServerPlayback == true)
        #expect(missingEntry?.playbackTarget == nil)
    }
}

@Suite("Home local Continue Watching validation", .timeLimit(.minutes(1)))
@MainActor
struct HomeLocalContinueWatchingValidationTests {
    @Test("scale validation is newest-first, bounded and incremental before every probe completes")
    func scaleNewestFirstBoundedIncremental() async throws {
        let root = homeValidationRoot("scale")
        defer { try? FileManager.default.removeItem(at: root) }
        let count = 30
        let seeds: [HomeValidationSeed] = (0..<count).map { index in
            HomeValidationSeed(
                itemID: String(format: "m-%02d", index),
                downloadID: String(format: "d-%02d", index),
                updatedAt: 100 + index
            )
        }
        for seed in seeds {
            try seedHomeValidationCopy(root: root, seed)
        }
        let diskIDs = Dictionary(uniqueKeysWithValues: seeds.map {
            (homeValidationDiskKey($0.downloadID), $0.downloadID)
        })
        let latch = HomeValidationProbeLatch()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                let id = diskIDs[url.deletingPathExtension().lastPathComponent] ?? ""
                await latch.wait(for: id)
                return true
            }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        let refresh = Task { await model.refresh(downloads: store) { true } }

        try await homeValidationWaitUntil {
            await latch.startedIDs.count == 3
        }
        let firstStarted = await latch.startedIDs
        #expect(Set(firstStarted) == Set(["d-27", "d-28", "d-29"]))
        #expect(await latch.maxActiveCount == HomeLocalContinueWatchingStore.maxConcurrentValidations)
        #expect(model.resolution.inProgress.isEmpty)

        await latch.release("d-29")
        try await homeValidationWaitUntil {
            model.resolution.inProgress.map(\.downloadID) == ["d-29"]
        }
        let newest = try #require(model.resolution.inProgress.first)
        #expect(newest.downloadID == "d-29")
        #expect(newest.resume.positionSeconds == 40)
        let newestEntry = try #require(
            HomeContinueWatching.resolve(
                server: [HomeServerContinueWatchingEvent(item: homeValidationMedia("m-29"))],
                local: model.resolution
            ).first
        )
        #expect(newestEntry.playbackTarget == .local(itemID: "m-29", downloadID: "d-29"))
        try await homeValidationWaitUntil {
            await latch.startedIDs.count == 4
        }
        let afterFirstCompletion = await latch.startedIDs
        #expect(Set(afterFirstCompletion.prefix(4)) == Set(["d-26", "d-27", "d-28", "d-29"]))
        #expect(await latch.maxActiveCount <= HomeLocalContinueWatchingStore.maxConcurrentValidations)
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d-29"])

        await latch.releaseAll()
        await refresh.value
        let expectedIDs = (0..<count).reversed().map { String(format: "d-%02d", $0) }
        #expect(model.resolution.inProgress.map(\.downloadID) == expectedIDs)
        #expect(model.resolution.inProgress.count == count)
        #expect(await latch.maxActiveCount == HomeLocalContinueWatchingStore.maxConcurrentValidations)
        let allStarted = await latch.startedIDs
        #expect(allStarted.count == count)
        #expect(Set(allStarted).count == count)
    }

    @Test("cancellation returns promptly, stops further probes and discards late publication")
    func cancellationStopsFurtherProbesAndDiscardsLateResults() async throws {
        let root = homeValidationRoot("cancel")
        defer { try? FileManager.default.removeItem(at: root) }
        let seeds: [HomeValidationSeed] = (0..<6).map { index in
            HomeValidationSeed(
                itemID: String(format: "m-%02d", index),
                downloadID: String(format: "d-%02d", index),
                updatedAt: 100 + index
            )
        }
        for seed in seeds {
            try seedHomeValidationCopy(root: root, seed)
        }
        let diskIDs = Dictionary(uniqueKeysWithValues: seeds.map {
            (homeValidationDiskKey($0.downloadID), $0.downloadID)
        })
        let latch = HomeValidationProbeLatch()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                let id = diskIDs[url.deletingPathExtension().lastPathComponent] ?? ""
                await latch.wait(for: id)
                return true
            }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        let refresh = Task { await model.refresh(downloads: store) { true } }
        try await homeValidationWaitUntil {
            await latch.startedIDs.count == 3
        }
        let clock = ContinuousClock()
        let start = clock.now
        refresh.cancel()
        await refresh.value
        #expect(clock.now - start < .seconds(2))
        #expect(model.resolution.isEmpty)
        #expect(await latch.startedIDs.count == 3)

        await latch.releaseAll()
        try await homeValidationWaitUntil {
            store.playableLocalCopy(for: "m-05", downloadID: "d-05") != nil
        }
        #expect(model.resolution.isEmpty)
    }

    @Test("transient probe failure recovers on a later refresh without a retry loop")
    func transientFailureRecoversOnLaterRefresh() async throws {
        let root = homeValidationRoot("transient")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeValidationCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: 40, duration: 100)
        )
        let script = HomeValidationProbeScript(.failOnceThenPlayable)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in try await script.probe() }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()

        await model.refresh(downloads: store) { true }
        #expect(model.resolution.isEmpty)
        #expect(store.playableLocalCopy(for: "m1", downloadID: "d1") == nil)
        #expect(await script.count == 1)
        let item = try #require(store.items.first { $0.id == "d1" })
        #expect(store.playbackValidationState(for: item) == .failed)

        await model.refresh(downloads: store) { true }
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d1"])
        #expect(await script.count == 2)
        #expect(store.playbackValidationState(for: item) == .playable)

        await model.refresh(downloads: store) { true }
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d1"])
        #expect(await script.count == 2)
    }

    @Test("permanent unsupported copies are never retried by later refreshes")
    func permanentUnsupportedIsNotRetried() async throws {
        let root = homeValidationRoot("unsupported")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeValidationCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: 40, duration: 100)
        )
        let script = HomeValidationProbeScript(.alwaysUnsupported)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in try await script.probe() }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()

        await model.refresh(downloads: store) { true }
        #expect(model.resolution.isEmpty)
        let item = try #require(store.items.first { $0.id == "d1" })
        #expect(store.playbackValidationState(for: item) == .unsupported)
        #expect(await script.count == 1)

        await model.refresh(downloads: store) { true }
        await model.refresh(downloads: store) { true }
        #expect(model.resolution.isEmpty)
        #expect(store.playbackValidationState(for: item) == .unsupported)
        #expect(await script.count == 1)
    }

    @Test("progress ticks keep the rail visible and update the exact local resume while validation continues")
    func progressTickKeepsRailWithoutBlanking() async throws {
        let root = homeValidationRoot("progress")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeValidationCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: 40, duration: 100, updatedAt: 200)
        )
        try seedHomeValidationCopy(
            root: root,
            .init(itemID: "m2", downloadID: "d2", position: 20, duration: 100, updatedAt: 100)
        )
        let latch = HomeValidationProbeLatch()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                let id = url.deletingPathExtension().lastPathComponent
                if id == homeValidationDiskKey("d2") {
                    await latch.wait(for: "d2")
                }
                return true
            }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        let first = Task { await model.refresh(downloads: store) { true } }
        try await homeValidationWaitUntil {
            model.resolution.inProgress.map(\.downloadID) == ["d1"]
        }
        first.cancel()
        await first.value

        let copy = try #require(store.playableLocalCopy(for: "m1", downloadID: "d1"))
        #expect(await store.saveLocalResume(for: copy, position: 60, duration: 100))
        let second = Task { await model.refresh(downloads: store) { true } }
        try await homeValidationWaitUntil {
            model.resolution.inProgress.first?.resume.positionSeconds == 60
        }
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d1"])
        let progressEntry = try #require(
            HomeContinueWatching.resolve(
                server: [HomeServerContinueWatchingEvent(item: homeValidationMedia("m1"))],
                local: model.resolution
            ).first
        )
        #expect(progressEntry.playbackTarget == .local(itemID: "m1", downloadID: "d1"))
        #expect(await latch.startedIDs == ["d2"])
        #expect(await latch.maxActiveCount == 1)

        await latch.releaseAll()
        await second.value
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d1", "d2"])
        #expect(model.resolution.inProgress.first?.resume.positionSeconds == 60)
        let finalEntry = try #require(
            HomeContinueWatching.resolve(
                server: [HomeServerContinueWatchingEvent(item: homeValidationMedia("m1"))],
                local: model.resolution
            ).first
        )
        #expect(finalEntry.playbackTarget == .local(itemID: "m1", downloadID: "d1"))
        #expect(await latch.startedIDs == ["d2"])
    }

    @Test("removing a copy during validation drops the stale selection and keeps other cards")
    func removalDuringValidationDropsStaleSelection() async throws {
        let root = homeValidationRoot("removal")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeValidationCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: 40, duration: 100, updatedAt: 200)
        )
        try seedHomeValidationCopy(
            root: root,
            .init(itemID: "m2", downloadID: "d2", position: 20, duration: 100, updatedAt: 100)
        )
        let latch = HomeValidationProbeLatch()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                let id = url.deletingPathExtension().lastPathComponent
                if id == homeValidationDiskKey("d1") {
                    await latch.wait(for: "d1")
                }
                return true
            }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        let refresh = Task { await model.refresh(downloads: store) { true } }
        try await homeValidationWaitUntil {
            model.resolution.inProgress.map(\.downloadID) == ["d2"]
        }
        #expect(await latch.startedIDs == ["d1"])
        let item = try #require(store.items.first { $0.id == "d1" })
        let client = MarinerClient(baseURL: try #require(URL(string: "https://mariner.test")))
        await store.delete(item, client: client)
        await refresh.value
        #expect(store.localCopiesSnapshot.copies.map(\.downloadID) == ["d2"])
        await latch.releaseAll()
        await Task.yield()
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d2"])
        #expect(store.playableLocalCopy(for: "m1", downloadID: "d1") == nil)
        let serverEntry = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: homeValidationMedia("m1", position: 30, duration: 100))],
            local: model.resolution
        ).first
        #expect(serverEntry?.requiresServerPlayback == true)
        #expect(serverEntry?.playbackTarget == .server(itemID: "m1"))
    }

    @Test("viewer changes clear published cards while stale refreshes cannot overwrite a newer account")
    func viewerAndAccountFencing() async throws {
        let root = homeValidationRoot("viewer")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeValidationCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: 40, duration: 100, updatedAt: 200)
        )
        try seedHomeValidationCopy(
            root: root,
            .init(itemID: "m2", downloadID: "d2", position: 20, duration: 100, updatedAt: 100)
        )
        let latch = HomeValidationProbeLatch()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                let id = url.deletingPathExtension().lastPathComponent
                if id == homeValidationDiskKey("d2") {
                    await latch.wait(for: "d2")
                }
                return true
            }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        var isCurrent = true
        let refresh = Task { await model.refresh(downloads: store) { isCurrent } }
        try await homeValidationWaitUntil {
            model.resolution.inProgress.map(\.downloadID) == ["d1"]
        }
        isCurrent = false
        await latch.releaseAll()
        await refresh.value
        #expect(model.resolution.isEmpty)

        let slowRoot = homeValidationRoot("slow-account")
        defer { try? FileManager.default.removeItem(at: slowRoot) }
        try seedHomeValidationCopy(
            root: slowRoot,
            .init(itemID: "slow", downloadID: "d-slow", position: 30, duration: 100, updatedAt: 400)
        )
        let slowLatch = HomeValidationProbeLatch()
        let slowStore = DownloadsStore(
            directory: slowRoot,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                await slowLatch.wait(for: "d-slow")
                return true
            }
        )
        defer { slowStore.invalidate() }
        let otherRoot = homeValidationRoot("other-account")
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        try seedHomeValidationCopy(
            root: otherRoot,
            .init(itemID: "other", downloadID: "d-other", position: 50, duration: 100, updatedAt: 300)
        )
        let otherStore = DownloadsStore(
            directory: otherRoot,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        defer { otherStore.invalidate() }
        let slow = Task { await model.refresh(downloads: slowStore) { true } }
        try await homeValidationWaitUntil {
            await slowLatch.startedIDs == ["d-slow"]
        }
        await model.refresh(downloads: otherStore) { true }
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d-other"])
        await slowLatch.releaseAll()
        await slow.value
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d-other"])
    }
}
