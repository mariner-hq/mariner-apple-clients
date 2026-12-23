import Foundation
import Testing
@testable import MarinerKit

private struct HomeContinueWatchingTestRecord: Codable {
    let item: DownloadItem
    let bytes: Int
}

private func homeContinueWatchingDigest(_ value: String) -> String {
    OfflineDownloads.digest(value)
}

private func homeContinueWatchingRoot(_ label: String) -> URL {
    let root = URL.temporaryDirectory
        .appendingPathComponent("mariner-home-cw-\(label)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private struct HomeContinueWatchingSeed {
    let itemID: String
    let downloadID: String
    let title: String
    let createdAt: Int
    let position: Double?
    let duration: Double?
    let completed: Bool
    let updatedAt: Int

    init(
        itemID: String,
        downloadID: String,
        title: String? = nil,
        createdAt: Int = 1_700_000_000,
        position: Double? = 40,
        duration: Double? = 100,
        completed: Bool = false,
        updatedAt: Int = 100
    ) {
        self.itemID = itemID
        self.downloadID = downloadID
        self.title = title ?? itemID
        self.createdAt = createdAt
        self.position = position
        self.duration = duration
        self.completed = completed
        self.updatedAt = updatedAt
    }
}

@discardableResult
private func seedHomeContinueWatchingCopy(
    root: URL,
    _ seed: HomeContinueWatchingSeed
) throws -> URL {
    let folder = root.appendingPathComponent(OfflineDownloads.storageName(seed.itemID), isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let item = try decoder.decode(DownloadItem.self, from: Data("""
    {"id":"\(seed.downloadID)","user_id":"u1","media_item_id":"\(seed.itemID)",\
    "title":"\(seed.title)","status":"ready","tier_name":"720p","container":"mp4",\
    "video_codec":"h264","audio_codec":"aac","estimated_bytes":12,\
    "file_size":12,"created_at":\(seed.createdAt)}
    """.utf8))
    let diskName = "copy_\(homeContinueWatchingDigest(seed.downloadID))"
    let mediaURL = folder.appendingPathComponent("\(diskName).mp4")
    try Data("media-bytes!".utf8).write(to: mediaURL)
    try JSONEncoder().encode(HomeContinueWatchingTestRecord(item: item, bytes: 12))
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

private func homeContinueWatchingMedia(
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

private func homeContinueWatchingResume(
    _ itemID: String,
    downloadID: String,
    title: String? = nil,
    position: Double = 40,
    duration: Double = 100,
    completed: Bool = false,
    updatedAt: Int = 100
) -> HomeLocalContinueWatchingEvent {
    HomeLocalContinueWatchingEvent(
        itemID: itemID,
        downloadID: downloadID,
        title: title ?? itemID,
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

private actor HomeContinueWatchingProbeGate {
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

private actor HomeContinueWatchingProbeRecorder {
    private var urls: [URL] = []

    func record(_ url: URL) -> Bool {
        urls.append(url)
        return true
    }

    var count: Int { urls.count }
}

private func homeContinueWatchingWaitUntil(
    timeout: Duration = .seconds(5),
    _ condition: @MainActor () async -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while await !condition() {
        if ContinuousClock.now >= deadline {
            Issue.record("Timed out waiting for Home Continue Watching state")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Suite("Home Continue Watching reconciliation")
struct HomeContinueWatchingReconciliationTests {
    @Test("local resumes select the newest viewing per identity and keep distinct titles separate")
    func newestLocalViewingAndIdentity() {
        let resolution = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume("m-old", downloadID: "d-old", position: 20, updatedAt: 100),
            homeContinueWatchingResume("m-old", downloadID: "d-new", position: 60, updatedAt: 200),
            homeContinueWatchingResume("m-second", downloadID: "d-second", position: 10, updatedAt: 150),
        ])
        #expect(resolution.completed.isEmpty)
        #expect(resolution.inProgress.map(\.itemID) == ["m-old", "m-second"])
        let selected = resolution.inProgress(for: "m-old")
        #expect(selected?.downloadID == "d-new")
        #expect(selected?.resume.positionSeconds == 60)
        #expect(selected?.resume.updatedAt == 200)
        #expect(abs((selected?.progressFraction ?? 0) - 0.6) < 0.0001)
    }

    @Test("same display title with different identities stays two local cards")
    func sameTitleDifferentIdentities() {
        let local = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume("film-a", downloadID: "da", title: "Dune", updatedAt: 100),
            homeContinueWatchingResume("film-b", downloadID: "db", title: "Dune", updatedAt: 200),
        ])
        let entries = HomeContinueWatching.resolve(server: [], local: local)
        #expect(entries.map(\.id) == ["film-b", "film-a"])
        #expect(entries.map(\.displayTitle) == ["Dune", "Dune"])
        #expect(entries.map(\.playDownloadID) == ["db", "da"])
    }

    @Test("newest local completion hides older incomplete renditions")
    func newerCompletionHidesOlderRendition() {
        let resolution = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume("m1", downloadID: "d1", position: 40, updatedAt: 100),
            homeContinueWatchingResume(
                "m1",
                downloadID: "d2",
                position: 96,
                completed: true,
                updatedAt: 200
            ),
        ])
        #expect(resolution.inProgress.isEmpty)
        #expect(resolution.completedAt(for: "m1") == 200)
        #expect(HomeContinueWatching.resolve(server: [], local: resolution).isEmpty)
    }

    @Test("older completion does not hide a newer incomplete local viewing")
    func olderCompletionDoesNotHideNewerResume() {
        let resolution = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume(
                "m1",
                downloadID: "d1",
                position: 96,
                completed: true,
                updatedAt: 100
            ),
            homeContinueWatchingResume("m1", downloadID: "d2", position: 12, updatedAt: 200),
        ])
        #expect(resolution.completed.isEmpty)
        #expect(resolution.inProgress.compactMap(\.downloadID) == ["d2"])
    }

    @Test("unplayable newest rendition falls back to the newest playable in-progress rendition")
    func unplayableRenditionFallsBack() {
        let resolution = HomeContinueWatching.resolveLocal([
            HomeLocalContinueWatchingEvent(
                itemID: "m1",
                downloadID: "d-unplayable",
                title: "Film",
                resume: PlaybackState(
                    mediaItemId: "m1",
                    positionSeconds: 70,
                    durationSeconds: 100,
                    completed: false,
                    updatedAt: 300
                ),
                isPlayable: false
            ),
            homeContinueWatchingResume("m1", downloadID: "d-playable", position: 40, updatedAt: 200),
        ])
        #expect(resolution.inProgress.map(\.downloadID) == ["d-playable"])
        #expect(resolution.inProgress.first?.resume.positionSeconds == 40)
    }

    @Test("absence, deletion and cleared or invalid resumes are never treated as completion")
    func absenceIsNotCompletion() {
        let noResume = HomeLocalContinueWatchingEvent(
            itemID: "m1",
            downloadID: "d1",
            title: "Film",
            resume: PlaybackState(
                mediaItemId: "m1",
                positionSeconds: 0,
                durationSeconds: 100,
                completed: false,
                updatedAt: 1
            ),
            isPlayable: true
        )
        let resolution = HomeContinueWatching.resolveLocal([noResume])
        #expect(resolution.isEmpty)
        let entries = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: homeContinueWatchingMedia("m1"))],
            local: resolution
        )
        #expect(entries.map(\.id) == ["m1"])
        #expect(entries.first?.usesLocalPlayback == false)
    }

    @Test("server and local same identity merge into one card using server metadata and local progress")
    func mergedIdentityUsesServerMetadataAndLocalProgress() {
        let server = homeContinueWatchingMedia(
            "m1",
            title: "Arrival",
            position: 10,
            duration: 100
        )
        let local = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume("m1", downloadID: "d-local", title: "Local title", position: 60),
        ])
        let entries = HomeContinueWatching.resolve(
            server: [
                HomeServerContinueWatchingEvent(item: server),
                HomeServerContinueWatchingEvent(item: server),
            ],
            local: local
        )
        #expect(entries.count == 1)
        let entry = entries[0]
        #expect(entry.id == "m1")
        #expect(entry.serverItem?.id == "m1")
        #expect(entry.displayTitle == "Arrival")
        #expect(entry.playDownloadID == "d-local")
        #expect(entry.usesLocalPlayback)
        #expect(abs((entry.progressFraction ?? 0) - 0.6) < 0.0001)
        #expect(entry.positionSeconds == 60)
        #expect(entry.durationSeconds == 100)
    }

    @Test("local-only cards use trusted local metadata without inventing a server item")
    func localOnlyEntry() {
        let local = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume("m-local", downloadID: "d-local", title: "Offline Film", position: 42, duration: 120),
        ])
        let entry = HomeContinueWatching.resolve(server: [], local: local).first
        #expect(entry?.serverItem == nil)
        #expect(entry?.isLocalOnly == true)
        #expect(entry?.displayTitle == "Offline Film")
        #expect(entry?.playDownloadID == "d-local")
        #expect(entry?.usesLocalPlayback == true)
        #expect(entry?.remainingMinutesRoundedUp == 2)
    }

    @Test("server order is kept and local-only entries follow newest viewing first")
    func ordering() {
        let local = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume("m-local-old", downloadID: "d1", updatedAt: 100),
            homeContinueWatchingResume("m-local-new", downloadID: "d2", updatedAt: 300),
            homeContinueWatchingResume("m-server-2", downloadID: "d3", updatedAt: 200),
        ])
        let entries = HomeContinueWatching.resolve(
            server: [
                HomeServerContinueWatchingEvent(item: homeContinueWatchingMedia("m-server-1")),
                HomeServerContinueWatchingEvent(item: homeContinueWatchingMedia("m-server-2")),
            ],
            local: local
        )
        #expect(entries.map(\.id) == ["m-server-1", "m-server-2", "m-local-new", "m-local-old"])
    }

    @Test("known timestamps choose the newer viewing in both directions")
    func knownTimestampOrdering() {
        let serverItem = homeContinueWatchingMedia("m1", position: 10, duration: 100)
        let localInProgress = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume("m1", downloadID: "d1", position: 60, updatedAt: 200),
        ])
        let localNewer = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: serverItem, updatedAt: 100)],
            local: localInProgress
        )
        #expect(localNewer.first?.playDownloadID == "d1")
        #expect(localNewer.first?.positionSeconds == 60)

        let serverNewer = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: serverItem, updatedAt: 300)],
            local: localInProgress
        )
        #expect(serverNewer.first?.usesLocalPlayback == false)
        #expect(serverNewer.first?.playDownloadID == nil)
        #expect(serverNewer.first?.positionSeconds == 10)
        #expect(serverNewer.first?.progressFraction != nil)
    }

    @Test("newer local completion suppresses stale server progress view only")
    func newerLocalCompletionSuppressesServer() {
        let serverItem = homeContinueWatchingMedia("m1", position: 10, duration: 100)
        let completed = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume(
                "m1",
                downloadID: "d1",
                position: 96,
                completed: true,
                updatedAt: 300
            ),
        ])
        let suppressed = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: serverItem, updatedAt: 200)],
            local: completed
        )
        #expect(suppressed.isEmpty)

        let unknownOrdering = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: serverItem)],
            local: completed
        )
        #expect(unknownOrdering.map(\.id) == ["m1"])
        #expect(unknownOrdering.first?.usesLocalPlayback == false)
        #expect(unknownOrdering.first?.requiresServerPlayback == true)
        #expect(unknownOrdering.first?.positionSeconds == 10)

        let serverOnly = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: serverItem)],
            local: .empty
        )
        #expect(serverOnly.first?.requiresServerPlayback == true)
        #expect(serverOnly.first?.hasLocalCopy == false)
        #expect(serverOnly.first?.playbackTarget == .server(itemID: "m1"))
    }

    @Test("newer server viewing or completion wins over older local state")
    func newerServerWins() {
        let completedLocal = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume(
                "m1",
                downloadID: "d1",
                position: 96,
                completed: true,
                updatedAt: 100
            ),
        ])
        let serverNewer = HomeContinueWatching.resolve(
            server: [
                HomeServerContinueWatchingEvent(
                    item: homeContinueWatchingMedia("m1", position: 20, duration: 100),
                    updatedAt: 200
                ),
            ],
            local: completedLocal
        )
        #expect(serverNewer.first?.usesLocalPlayback == false)
        #expect(serverNewer.first?.positionSeconds == 20)

        let inProgressLocal = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume("m1", downloadID: "d1", position: 40, updatedAt: 100),
        ])
        let completedServer = HomeContinueWatching.resolve(
            server: [
                HomeServerContinueWatchingEvent(
                    item: homeContinueWatchingMedia("m1", position: 90, duration: 100),
                    updatedAt: 200,
                    completed: true
                ),
            ],
            local: inProgressLocal
        )
        #expect(completedServer.isEmpty)

        let newerLocalAfterServerCompletion = HomeContinueWatching.resolve(
            server: [
                HomeServerContinueWatchingEvent(
                    item: homeContinueWatchingMedia("m1", position: 90, duration: 100),
                    updatedAt: 100,
                    completed: true
                ),
            ],
            local: inProgressLocal
        )
        #expect(newerLocalAfterServerCompletion.first?.playDownloadID == "d1")
    }

    @Test("tied or ambiguous timestamps prefer a validated local resume and otherwise fall back to server")
    func ambiguousOrdering() {
        let serverItem = homeContinueWatchingMedia("m1", position: 30, duration: 100)
        let local = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume("m1", downloadID: "d1", position: 60, updatedAt: 200),
        ])
        let tied = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: serverItem, updatedAt: 200)],
            local: local
        )
        #expect(tied.first?.playDownloadID == "d1")
        #expect(tied.first?.positionSeconds == 60)

        let completedLocal = HomeContinueWatching.resolveLocal([
            homeContinueWatchingResume(
                "m1",
                downloadID: "d1",
                position: 96,
                completed: true,
                updatedAt: 200
            ),
        ])
        let tiedCompletion = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: serverItem, updatedAt: 200)],
            local: completedLocal
        )
        #expect(tiedCompletion.first?.usesLocalPlayback == false)
        #expect(tiedCompletion.first?.positionSeconds == 30)
    }
}

@Suite("Home local Continue Watching store", .timeLimit(.minutes(1)))
@MainActor
struct HomeLocalContinueWatchingStoreTests {
    @Test("Detail follows the validated Play rendition, never another copy or its server fallback")
    func detailProgress() async throws {
        let root = homeContinueWatchingRoot("detail")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeContinueWatchingCopy(root: root, .init(
            itemID: "m1", downloadID: "older", createdAt: 100, position: 80, duration: 100
        ))
        try seedHomeContinueWatchingCopy(root: root, .init(
            itemID: "m1", downloadID: "newer", createdAt: 200, position: 20, duration: 200
        ))
        let store = DownloadsStore(
            directory: root, userID: "u1", automaticallySavesReadyCopies: false, playbackProbe: { _ in true }
        )
        defer { store.invalidate() }
        let item = homeContinueWatchingMedia("m1", position: 60)
        #expect(ItemWatchProgress(item: item, downloads: store)?.fraction == 0.6)
        await store.restoreLocalCopies()
        await store.validatePlaybackIfNeeded(for: "m1", downloadID: "older")
        #expect(ItemWatchProgress(item: item, downloads: store)?.fraction == 0.8)
        await store.validatePlaybackIfNeeded(for: "m1", downloadID: "newer")
        let progress = try #require(ItemWatchProgress(item: item, downloads: store))
        #expect(progress.fraction == 0.1)
        #expect(progress.duration == 200)
    }

    @Test("offline cold launch restores and publishes a validated local resume without a network client")
    func coldLaunchValidation() async throws {
        let root = homeContinueWatchingRoot("cold")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m-offline", downloadID: "d1", title: "Offline Film", position: 40, duration: 100)
        )
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        await model.refresh(downloads: store) { true }
        #expect(store.localCopiesSnapshot.copies.count == 1)
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d1"])
        #expect(model.resolution.inProgress.first?.displayTitle == "Offline Film")
        #expect(model.resolution.inProgress.first?.resume.positionSeconds == 40)
        #expect(model.resolution.localCopyItemIDs == ["m-offline"])
    }

    @Test("saved copies without a resume still require the explicit server route when server progress is shown")
    func savedCopyForcesServerPlayback() async throws {
        let root = homeContinueWatchingRoot("server-route")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: nil, duration: nil)
        )
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        await model.refresh(downloads: store) { true }
        #expect(model.resolution.inProgress.isEmpty)
        #expect(model.resolution.localCopyItemIDs == ["m1"])
        await store.validatePlaybackIfNeeded(for: "m1")
        #expect(ItemWatchProgress(item: homeContinueWatchingMedia("m1"), downloads: store) == nil)
        let entries = HomeContinueWatching.resolve(
            server: [HomeServerContinueWatchingEvent(item: homeContinueWatchingMedia("m1"))],
            local: model.resolution
        )
        #expect(entries.count == 1)
        #expect(entries.first?.usesLocalPlayback == false)
        #expect(entries.first?.requiresServerPlayback == true)
    }

    @Test("corrupt copies are excluded while valid copies stay available")
    func unplayableCopyExcluded() async throws {
        let root = homeContinueWatchingRoot("corrupt")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m-bad", downloadID: "d-bad", position: 40, duration: 100)
        )
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m-good", downloadID: "d-good", position: 20, duration: 100)
        )
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                url.deletingLastPathComponent().lastPathComponent == "m-good"
            }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        await model.refresh(downloads: store) { true }
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d-good"])
    }

    @Test("same-title renditions resolve one card and newer viewing updates on player dismissal")
    func renditionAndNewerViewingUpdates() async throws {
        let root = homeContinueWatchingRoot("renditions")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d-old", position: 20, duration: 100, updatedAt: 100)
        )
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d-new", position: 60, duration: 100, updatedAt: 200)
        )
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d-newest", position: 70, duration: 100, updatedAt: 300)
        )
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        await model.refresh(downloads: store) { true }
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d-newest"])
        #expect(model.resolution.inProgress.first?.resume.positionSeconds == 70)

        await store.validatePlaybackIfNeeded(for: "m1", downloadID: "d-old")
        let copy = try #require(store.playableLocalCopy(for: "m1", downloadID: "d-old"))
        #expect(await store.saveLocalResume(for: copy, position: 80, duration: 100))
        #expect(store.localResumeRevision > 0)
        await model.refresh(downloads: store) { true }
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d-old"])
        #expect(model.resolution.inProgress.first?.resume.positionSeconds == 80)
    }

    @Test("completion and removal remove the card without treating removal as completion")
    func completionAndRemoval() async throws {
        let root = homeContinueWatchingRoot("complete")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: 96, duration: 100, completed: true, updatedAt: 200)
        )
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m2", downloadID: "d2", position: 40, duration: 100, updatedAt: 100)
        )
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        await model.refresh(downloads: store) { true }
        #expect(model.resolution.inProgress.map(\.itemID) == ["m2"])
        #expect(model.resolution.completedItemIDs == ["m1"])
        await store.validatePlaybackIfNeeded(for: "m1")
        #expect(ItemWatchProgress(item: homeContinueWatchingMedia("m1"), downloads: store) == nil)

        let item = try #require(store.items.first { $0.id == "d2" })
        let baseURL = try #require(URL(string: "https://mariner.test"))
        await store.delete(item, client: MarinerClient(baseURL: baseURL))
        await model.refresh(downloads: store) { true }
        #expect(model.resolution.inProgress.isEmpty)
        #expect(model.resolution.completedItemIDs == ["m1"])
    }

    @Test("viewer changes and reset discard local cards and stale validation results")
    func accountFencing() async throws {
        let root = homeContinueWatchingRoot("account")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: 40, duration: 100)
        )
        let gate = HomeContinueWatchingProbeGate()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                await gate.wait()
                return true
            }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        var current = true
        let task = Task {
            await model.refresh(downloads: store) { current }
        }
        try await homeContinueWatchingWaitUntil {
            await gate.started
        }
        current = false
        await gate.release()
        await task.value
        #expect(model.resolution.isEmpty)

        let freshGate = HomeContinueWatchingProbeGate()
        let freshStore = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in
                await freshGate.wait()
                return true
            }
        )
        defer { freshStore.invalidate() }
        let pending = Task {
            await model.refresh(downloads: freshStore) { true }
        }
        try await homeContinueWatchingWaitUntil {
            await freshGate.started
        }
        freshStore.invalidate()
        await freshGate.release()
        await pending.value
        #expect(model.resolution.isEmpty)
    }

    @Test("local playback copies expose saved renditions and resume revision advances on save")
    func storeSurface() async throws {
        let root = homeContinueWatchingRoot("surface")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: nil, duration: nil)
        )
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        defer { store.invalidate() }
        await store.restoreLocalCopies()
        #expect(store.localPlaybackCopies.map(\.downloadID) == ["d1"])
        #expect(store.localPlaybackCopies.first?.resume == nil)
        let before = store.localResumeRevision
        #expect(await store.saveLocalResume(
            downloadID: "d1",
            itemID: "m1",
            position: 40,
            duration: 100
        ))
        #expect(store.localResumeRevision == before + 1)
        #expect(store.localPlaybackCopies.first?.resume?.positionSeconds == 40)
    }

    @Test("probe reads are scoped to the current generation and repeated validation reuses them")
    func validationReuse() async throws {
        let root = homeContinueWatchingRoot("reuse")
        defer { try? FileManager.default.removeItem(at: root) }
        try seedHomeContinueWatchingCopy(
            root: root,
            .init(itemID: "m1", downloadID: "d1", position: 40, duration: 100)
        )
        let recorder = HomeContinueWatchingProbeRecorder()
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { url in
                await recorder.record(url)
            }
        )
        defer { store.invalidate() }
        let model = HomeLocalContinueWatchingStore()
        await model.refresh(downloads: store) { true }
        await model.refresh(downloads: store) { true }
        #expect(await recorder.count == 1)
        #expect(model.resolution.inProgress.map(\.downloadID) == ["d1"])
    }
}
