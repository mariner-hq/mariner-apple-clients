import Foundation
import Testing
@testable import MarinerKit

/// Regression coverage for the verified local fallback used by MAR-468 while
/// server v0.4.0 through v0.4.3 expose no conflict-safe progress sync. Per-copy
/// local resume stays durable across relaunch, reconnect, cache eviction,
/// offline and local-first playback, completion, account switches and sign-out.
@MainActor
@Suite("Offline progress reconciliation fallback")
struct OfflineProgressReconciliationTests {
    private let serverURL = URL(string: "https://media.example.test/mount")!

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("mariner-offline-progress-\(UUID().uuidString)", isDirectory: true)
    }

    private func temporaryDefaults() throws -> (suite: String, defaults: UserDefaults) {
        let suite = "com.marinerhq.tests.progress.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (suite, defaults)
    }

    private nonisolated static func authJSON(userID: String, username: String, token: String) -> String {
        """
        {"token":"\(token)","user":{"id":"\(userID)","username":"\(username)","display_name":"Viewer","is_admin":false,"profile":{"id":"p-\(userID)","display_name":"Viewer","kind":"standard"}}}
        """
    }

    private func preparedItem(
        id: String = "d-prepared",
        mediaItemID: String = "m1",
        title: String = "Prepared Cut",
        userID: String = "u1",
        bytes: Int,
        createdAt: Int = 1_700_000_000,
        expiresAt: Int? = nil
    ) throws -> DownloadItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let expiry = expiresAt.map(String.init) ?? "null"
        return try decoder.decode(DownloadItem.self, from: Data("""
        {"id":"\(id)","user_id":"\(userID)","media_item_id":"\(mediaItemID)",\
        "title":"\(title)","status":"ready","tier_name":"720p","container":"mp4",\
        "video_codec":"h264","audio_codec":"aac","estimated_bytes":\(bytes),\
        "file_size":\(bytes),"created_at":\(createdAt),"expires_at":\(expiry)}
        """.utf8))
    }

    private func originalItem(
        itemID: String = "m1",
        title: String = "Original Cut",
        userID: String = "u1",
        bytes: Int,
        createdAt: Date = Date(timeIntervalSince1970: 1_700_000_500)
    ) throws -> DownloadItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let original = try decoder.decode(DownloadOriginal.self, from: Data("""
        {"filename":"film.mp4","size_bytes":\(bytes),"content_type":"video/mp4",\
        "container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":120}
        """.utf8))
        return try #require(DownloadItem.localOriginal(
            itemId: itemID,
            title: title,
            original: original,
            userID: userID,
            createdAt: createdAt
        ))
    }

    @discardableResult
    private func commit(
        _ bytes: Data,
        item: DownloadItem,
        into directory: URL,
        userID: String = "u1"
    ) async throws -> OfflineCopy {
        let repository = OfflineRepository(directory: directory, userID: userID)
        let staged = URL.temporaryDirectory.appendingPathComponent("progress-stage-\(UUID().uuidString)")
        try bytes.write(to: staged)
        defer { try? FileManager.default.removeItem(at: staged) }
        return try await repository.commit(staged, item: item)
    }

    private func makeOfflineEngine(assetDuration: Double) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        player.assetDuration = assetDuration
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: true,
            clientSessionId: "offline-progress-test"
        )
        return (engine, player, service)
    }

    private func progressHandler(
        store: DownloadsStore,
        copy: OfflinePlaybackCopy
    ) -> @MainActor (Double, Double) async throws -> Void {
        { position, duration in
            _ = await store.saveLocalResume(for: copy, position: position, duration: duration)
        }
    }

    private func assertNoServerPlayback(_ service: FakePlaybackService, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(service.savedStates.isEmpty, sourceLocation: sourceLocation)
        #expect(service.streamRequests.isEmpty, sourceLocation: sourceLocation)
        #expect(service.mediaRequestURLs.isEmpty, sourceLocation: sourceLocation)
        #expect(service.startCalls.isEmpty, sourceLocation: sourceLocation)
        #expect(service.waitPaths.isEmpty, sourceLocation: sourceLocation)
        #expect(service.endCalls.isEmpty, sourceLocation: sourceLocation)
    }

    @Test("Prepared and original copies keep independent local resume across relaunch and local playback")
    func perCopyResumeSurvivesRelaunch() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let preparedData = Data("prepared-copy-bytes".utf8)
        let originalData = Data("original-copy-bytes".utf8)
        let prepared = try preparedItem(mediaItemID: "m1", bytes: preparedData.count)
        let original = try originalItem(itemID: "m1", bytes: originalData.count)
        #expect(!prepared.isOriginalLocalCopy)
        #expect(original.isOriginalLocalCopy)
        _ = try await commit(preparedData, item: prepared, into: root)
        _ = try await commit(originalData, item: original, into: root)

        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await store.restoreLocalCopies()
        await store.validatePlaybackIfNeeded(for: "m1", downloadID: prepared.id)
        await store.validatePlaybackIfNeeded(for: "m1", downloadID: original.id)
        let preparedCopy = try #require(store.playableLocalCopy(for: "m1", downloadID: prepared.id))
        let originalCopy = try #require(store.playableLocalCopy(for: "m1", downloadID: original.id))
        #expect(preparedCopy.downloadID == prepared.id)
        #expect(originalCopy.downloadID == original.id)

        let (preparedEngine, preparedPlayer, preparedService) = makeOfflineEngine(assetDuration: 100)
        await preparedEngine.prepareForLoad(itemId: "m1")
        await preparedEngine.startOffline(
            url: preparedCopy.url,
            volume: nil,
            resume: 0,
            knownDuration: 100,
            saveProgress: progressHandler(store: store, copy: preparedCopy)
        )
        await preparedEngine.handle(.itemStatus(.readyToPlay, message: nil))
        await preparedEngine.handle(.timeControl(.playing))
        await preparedEngine.handle(.timeMoved(45))
        await preparedEngine.seek(toContentSeconds: 46)
        await preparedEngine.tearDown()?.value
        #expect(preparedService.savedStates.isEmpty)
        assertNoServerPlayback(preparedService)
        #expect(preparedPlayer.installed.allSatisfy { $0.url == preparedCopy.url })
        #expect(store.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 46)
        #expect(store.localResume(for: original.id, itemID: "m1") == nil)

        let (originalEngine, _, originalService) = makeOfflineEngine(assetDuration: 120)
        await originalEngine.prepareForLoad(itemId: "m1")
        await originalEngine.startOffline(
            url: originalCopy.url,
            volume: nil,
            resume: 0,
            knownDuration: 120,
            saveProgress: progressHandler(store: store, copy: originalCopy)
        )
        await originalEngine.handle(.itemStatus(.readyToPlay, message: nil))
        await originalEngine.handle(.timeControl(.playing))
        await originalEngine.handle(.timeMoved(66))
        await originalEngine.tearDown()?.value
        assertNoServerPlayback(originalService)
        #expect(store.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 46)
        #expect(store.localResume(for: original.id, itemID: "m1")?.positionSeconds == 66)
        #expect(store.localResume(for: original.id, itemID: "m1")?.completed == false)
        store.invalidate()

        // Fresh store and engines simulate a process relaunch from disk only.
        let relaunched = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await relaunched.restoreLocalCopies()
        await relaunched.validatePlaybackIfNeeded(for: "m1", downloadID: prepared.id)
        await relaunched.validatePlaybackIfNeeded(for: "m1", downloadID: original.id)
        let relaunchedPrepared = try #require(
            relaunched.playableLocalCopy(for: "m1", downloadID: prepared.id)
        )
        let relaunchedOriginal = try #require(
            relaunched.playableLocalCopy(for: "m1", downloadID: original.id)
        )
        #expect(try Data(contentsOf: relaunchedPrepared.url) == preparedData)
        #expect(try Data(contentsOf: relaunchedOriginal.url) == originalData)
        #expect(relaunched.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 46)
        #expect(relaunched.localResume(for: original.id, itemID: "m1")?.positionSeconds == 66)
        #expect(relaunched.localResume(for: relaunchedPrepared)?.positionSeconds == 46)
        #expect(relaunched.localResume(for: relaunchedOriginal)?.positionSeconds == 66)

        let savedPrepared = try #require(
            relaunched.localResume(for: prepared.id, itemID: "m1")
        )
        let decision = PlaybackResumePlanner.decide(
            savedState: savedPrepared,
            mediaItemId: "m1",
            knownDuration: savedPrepared.durationSeconds,
            preferences: PlaybackPreferences(resumeBehaviour: "always")
        )
        #expect(decision.startPosition == 46)
        #expect(decision.promptPosition == nil)

        let (resumedEngine, resumedPlayer, resumedService) = makeOfflineEngine(assetDuration: 100)
        await resumedEngine.prepareForLoad(itemId: "m1")
        await resumedEngine.startOffline(
            url: relaunchedPrepared.url,
            volume: nil,
            resume: decision.startPosition,
            knownDuration: savedPrepared.durationSeconds,
            saveProgress: progressHandler(store: relaunched, copy: relaunchedPrepared)
        )
        await resumedEngine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(resumedPlayer.seekCalls == [46])
        await resumedEngine.handle(.timeControl(.playing))
        await resumedEngine.handle(.timeMoved(52))
        await resumedEngine.tearDown()?.value
        assertNoServerPlayback(resumedService)
        #expect(relaunched.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 52)
        #expect(relaunched.localResume(for: original.id, itemID: "m1")?.positionSeconds == 66)
    }

    @Test("Reconnect with an evicted server cache preserves prepared and original local copies and resume")
    func reconnectAfterServerEviction() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = OfflineDownloads.accountPath(serverURL: serverURL, userID: "u1", in: root)
        let preparedData = Data("prepared-at-risk".utf8)
        let originalData = Data("original-at-risk".utf8)
        // Server expiry metadata is historical: the server has evicted the
        // prepared row and artifact, but local copies must stay untouched.
        let prepared = try preparedItem(
            id: "d-evicted",
            mediaItemID: "m1",
            bytes: preparedData.count,
            expiresAt: 1_700_086_400
        )
        let original = try originalItem(
            itemID: "m1",
            bytes: originalData.count,
            createdAt: Date(timeIntervalSince1970: 1_700_000_500)
        )
        let preparedDisk = try await commit(
            preparedData, item: prepared, into: directory, userID: "u1"
        )
        _ = try await commit(originalData, item: original, into: directory, userID: "u1")

        let first = DownloadsStore(
            directory: directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await first.restoreLocalCopies()
        #expect(await first.saveLocalResume(
            downloadID: prepared.id, itemID: "m1", position: 40, duration: 100
        ))
        #expect(await first.saveLocalResume(
            downloadID: original.id, itemID: "m1", position: 70, duration: 120
        ))
        first.invalidate()

        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/downloads") {
                return .init(json: "[]")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: serverURL, token: "viewer", session: stub.session)
        // Keep the default automatic ready-copy behavior (Mac uses it): a
        // listed row for an already saved copy must not trigger a re-download.
        let reconnected = DownloadsStore(
            directory: directory,
            userID: "u1",
            playbackProbe: { _ in true }
        )

        // Server cache eviction returns an empty listing after reconnect.
        await reconnected.load(client: client)
        #expect(reconnected.errorMessage == nil)
        #expect(reconnected.items.map(\.id).sorted() == [prepared.id, original.id].sorted())
        #expect(reconnected.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 40)
        #expect(reconnected.localResume(for: original.id, itemID: "m1")?.positionSeconds == 70)
        #expect(
            reconnected.localURL(for: "m1", downloadID: prepared.id)?.resolvingSymlinksInPath()
                == preparedDisk.url.resolvingSymlinksInPath()
        )
        await reconnected.validatePlaybackIfNeeded(for: "m1", downloadID: prepared.id)
        #expect(reconnected.playableLocalCopy(for: "m1", downloadID: prepared.id) != nil)

        // A later reconnect where the server still lists the prepared row must
        // not re-download over the local copy or disturb its resume.
        let preparedJSON = """
        {"id":"\(prepared.id)","user_id":"u1","media_item_id":"m1","title":"Prepared Cut",
         "status":"ready","tier_name":"720p","container":"mp4","video_codec":"h264",
         "audio_codec":"aac","estimated_bytes":\(preparedData.count),
         "file_size":\(preparedData.count),"created_at":1700000000}
        """
        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/downloads") {
                return .init(json: "[\(preparedJSON)]")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        await reconnected.refresh(client: client)
        #expect(reconnected.errorMessage == nil)
        #expect(reconnected.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 40)
        #expect(reconnected.localResume(for: original.id, itemID: "m1")?.positionSeconds == 70)
        #expect(try Data(contentsOf: preparedDisk.url) == preparedData)
        #expect(reconnected.items.map(\.id).sorted() == [prepared.id, original.id].sorted())

        // A failed reconnect keeps the local catalogue and resume unchanged.
        stub.setHandler { request in
            log.append(request)
            return .init(status: 503, json: #"{"code":"unavailable","message":"retry"}"#)
        }
        await reconnected.refresh(client: client)
        #expect(reconnected.errorMessage != nil)
        #expect(reconnected.items.map(\.id).sorted() == [prepared.id, original.id].sorted())
        #expect(reconnected.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 40)
        #expect(reconnected.localResume(for: original.id, itemID: "m1")?.positionSeconds == 70)

        let paths = log.requests.compactMap { $0.url?.path }
        #expect(paths.allSatisfy { $0.hasSuffix("/api/v1/downloads") })
        #expect(!paths.contains { $0.contains("/file") || $0.contains("/download/") || $0.contains("/stream") })
    }

    @Test("Local-first and explicit offline playback use their own copy resume with zero network")
    func localFirstAndExplicitOfflineResume() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = OfflineDownloads.accountPath(serverURL: serverURL, userID: "u1", in: root)
        let preparedData = Data("older-prepared".utf8)
        let originalData = Data("newer-original".utf8)
        let prepared = try preparedItem(
            id: "d-older",
            mediaItemID: "m1",
            title: "Older Prepared",
            bytes: preparedData.count,
            createdAt: 1_700_000_000
        )
        let original = try originalItem(
            itemID: "m1",
            title: "Newer Original",
            bytes: originalData.count,
            createdAt: Date(timeIntervalSince1970: 1_700_000_500)
        )
        _ = try await commit(preparedData, item: prepared, into: directory, userID: "u1")
        _ = try await commit(originalData, item: original, into: directory, userID: "u1")

        let store = DownloadsStore(
            directory: directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await store.restoreLocalCopies()
        #expect(await store.saveLocalResume(
            downloadID: prepared.id, itemID: "m1", position: 40, duration: 100
        ))
        #expect(await store.saveLocalResume(
            downloadID: original.id, itemID: "m1", position: 70, duration: 120
        ))

        // Ordinary local-first resolution picks the newest validated copy.
        await store.validatePlaybackIfNeeded(for: "m1")
        let localFirst = try #require(store.playableLocalCopy(for: "m1"))
        #expect(localFirst.downloadID == original.id)
        let localFirstState = try #require(store.localResume(for: localFirst))
        #expect(localFirstState.positionSeconds == 70)
        let localFirstDecision = PlaybackResumePlanner.decide(
            savedState: localFirstState,
            mediaItemId: localFirst.itemID,
            knownDuration: localFirstState.durationSeconds,
            preferences: PlaybackPreferences(resumeBehaviour: "always")
        )
        #expect(localFirstDecision.startPosition == 70)
        #expect(localFirstDecision.promptPosition == nil)

        let (localFirstEngine, localFirstPlayer, localFirstService) = makeOfflineEngine(assetDuration: 120)
        await localFirstEngine.prepareForLoad(itemId: "m1")
        await localFirstEngine.startOffline(
            url: localFirst.url,
            volume: nil,
            resume: localFirstDecision.startPosition,
            knownDuration: localFirstState.durationSeconds,
            saveProgress: progressHandler(store: store, copy: localFirst)
        )
        await localFirstEngine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(localFirstPlayer.seekCalls == [70])
        await localFirstEngine.handle(.timeControl(.playing))
        await localFirstEngine.handle(.timeMoved(78))
        await localFirstEngine.tearDown()?.value
        assertNoServerPlayback(localFirstService)
        #expect(store.localResume(for: original.id, itemID: "m1")?.positionSeconds == 78)
        #expect(store.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 40)

        // Explicit offline playback targets exactly the older prepared copy.
        await store.validatePlaybackIfNeeded(for: "m1", downloadID: prepared.id)
        let explicit = try #require(
            store.playableLocalCopy(for: "m1", downloadID: prepared.id)
        )
        #expect(explicit.downloadID == prepared.id)
        let explicitState = try #require(store.localResume(for: explicit))
        #expect(explicitState.positionSeconds == 40)
        let explicitDecision = PlaybackResumePlanner.decide(
            savedState: explicitState,
            mediaItemId: explicit.itemID,
            knownDuration: explicitState.durationSeconds,
            preferences: PlaybackPreferences(resumeBehaviour: "ask")
        )
        #expect(explicitDecision.startPosition == 40)
        #expect(explicitDecision.promptPosition == 40)

        let (explicitEngine, explicitPlayer, explicitService) = makeOfflineEngine(assetDuration: 100)
        await explicitEngine.prepareForLoad(itemId: "m1")
        await explicitEngine.startOffline(
            url: explicit.url,
            volume: nil,
            resume: explicitDecision.startPosition,
            knownDuration: explicitState.durationSeconds,
            saveProgress: progressHandler(store: store, copy: explicit)
        )
        await explicitEngine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(explicitPlayer.seekCalls == [40])
        await explicitEngine.handle(.timeControl(.playing))
        await explicitEngine.handle(.timeMoved(55))
        await explicitEngine.tearDown()?.value
        assertNoServerPlayback(explicitService)
        #expect(store.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 55)
        #expect(store.localResume(for: original.id, itemID: "m1")?.positionSeconds == 78)
        store.invalidate()

        let relaunched = DownloadsStore(
            directory: directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await relaunched.restoreLocalCopies()
        #expect(relaunched.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 55)
        #expect(relaunched.localResume(for: original.id, itemID: "m1")?.positionSeconds == 78)
        #expect(relaunched.localResume(for: prepared.id, itemID: "m1")?.mediaItemId == "m1")
        #expect(relaunched.localResume(for: original.id, itemID: "m1")?.mediaItemId == "m1")
    }

    @Test("Server playback-state eviction leaves local resume truthful and uploads no blind write")
    func serverStateEvictionNeverBlindUploads() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("local-progress-source".utf8)
        let prepared = try preparedItem(mediaItemID: "m1", bytes: data.count)
        _ = try await commit(data, item: prepared, into: root)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await store.restoreLocalCopies()
        #expect(await store.saveLocalResume(
            downloadID: prepared.id, itemID: "m1", position: 40, duration: 100
        ))

        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path.hasSuffix("/api/v1/items/m1/playback-state") && method == "GET" {
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
            if path.hasSuffix("/api/v1/downloads") && method == "GET" {
                return .init(json: "[]")
            }
            return .init(status: 500, json: #"{"code":"unexpected","message":"no write"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: serverURL, token: "viewer", session: stub.session)

        // The server's playback-state row is gone (404 maps to nil state).
        let serverState = try await client.playbackState(itemId: "m1")
        #expect(serverState == nil)
        await store.refresh(client: client)
        #expect(store.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 40)

        await store.validatePlaybackIfNeeded(for: "m1")
        let copy = try #require(store.playableLocalCopy(for: "m1"))
        let saved = try #require(store.localResume(for: copy))
        let decision = PlaybackResumePlanner.decide(
            savedState: saved,
            mediaItemId: copy.itemID,
            knownDuration: saved.durationSeconds,
            preferences: PlaybackPreferences(resumeBehaviour: "always")
        )
        #expect(decision.startPosition == 40)

        let (engine, player, service) = makeOfflineEngine(assetDuration: 100)
        await engine.prepareForLoad(itemId: "m1")
        await engine.startOffline(
            url: copy.url,
            volume: nil,
            resume: decision.startPosition,
            knownDuration: saved.durationSeconds,
            saveProgress: progressHandler(store: store, copy: copy)
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(player.seekCalls == [40])
        await engine.handle(.timeControl(.playing))
        await engine.handle(.timeMoved(55))
        await engine.tearDown()?.value
        assertNoServerPlayback(service)
        #expect(store.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 55)

        let requests = log.requests
        #expect(requests.contains { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            return path.hasSuffix("/api/v1/items/m1/playback-state") && method == "GET"
        })
        #expect(requests.contains { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            return path.hasSuffix("/api/v1/downloads") && method == "GET"
        })
        #expect(!requests.contains { ($0.httpMethod ?? "") != "GET" })
        #expect(!requests.contains { request in
            let path = request.url?.path ?? ""
            return path.contains("/stream")
                || path.contains("/hls")
                || path.contains("/playback-state") && (request.httpMethod ?? "") == "PUT"
        })
    }

    @Test("Offline completion is local-only, replays from zero and later viewing clears it truthfully")
    func completionAndLaterViewingStayLocal() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("completion-source".utf8)
        let prepared = try preparedItem(mediaItemID: "m1", bytes: data.count)
        _ = try await commit(data, item: prepared, into: root)

        let first = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await first.restoreLocalCopies()
        await first.validatePlaybackIfNeeded(for: "m1")
        let copy = try #require(first.playableLocalCopy(for: "m1"))

        let (engine, _, service) = makeOfflineEngine(assetDuration: 100)
        await engine.prepareForLoad(itemId: "m1")
        await engine.startOffline(
            url: copy.url,
            volume: nil,
            resume: 0,
            knownDuration: 100,
            saveProgress: progressHandler(store: first, copy: copy)
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        await engine.handle(.timeMoved(60))
        await engine.handle(.reachedEnd)
        assertNoServerPlayback(service)
        #expect(first.localResume(for: prepared.id, itemID: "m1")?.completed == true)
        #expect(first.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 100)
        first.invalidate()

        let relaunched = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await relaunched.restoreLocalCopies()
        await relaunched.validatePlaybackIfNeeded(for: "m1")
        let resumedCopy = try #require(relaunched.playableLocalCopy(for: "m1"))
        let completed = try #require(relaunched.localResume(for: resumedCopy))
        #expect(completed.completed)
        let replay = PlaybackResumePlanner.decide(
            savedState: completed,
            mediaItemId: resumedCopy.itemID,
            knownDuration: completed.durationSeconds,
            preferences: PlaybackPreferences(resumeBehaviour: "always")
        )
        #expect(replay.startPosition == 0)
        #expect(replay.promptPosition == nil)

        let (replayEngine, replayPlayer, replayService) = makeOfflineEngine(assetDuration: 100)
        await replayEngine.prepareForLoad(itemId: "m1")
        await replayEngine.startOffline(
            url: resumedCopy.url,
            volume: nil,
            resume: replay.startPosition,
            knownDuration: completed.durationSeconds,
            saveProgress: progressHandler(store: relaunched, copy: resumedCopy)
        )
        await replayEngine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(replayPlayer.seekCalls.isEmpty)
        await replayEngine.handle(.timeControl(.playing))
        await replayEngine.handle(.timeMoved(25))
        await replayEngine.tearDown()?.value
        assertNoServerPlayback(replayService)
        let later = try #require(relaunched.localResume(for: prepared.id, itemID: "m1"))
        #expect(later.positionSeconds == 25)
        #expect(!later.completed)
        #expect(!(await relaunched.saveLocalResume(
            downloadID: prepared.id, itemID: "m1", position: 3, duration: 100
        )))
        #expect(relaunched.localResume(for: prepared.id, itemID: "m1")?.positionSeconds == 25)
    }

    @Test("Sign-out preserves account-local resume and never leaks it to another account")
    func signOutAndAccountIsolation() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/auth/login") {
                let body = requestBodyData(request)
                let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                let username = object?["username"] as? String ?? ""
                let userID = username == "alpha" ? "u1" : "u2"
                let token = username == "alpha" ? "token-alpha" : "token-beta"
                return .init(json: Self.authJSON(userID: userID, username: username, token: token))
            }
            if path.hasSuffix("/api/v1/downloads") { return .init(json: "[]") }
            if path.hasSuffix("/auth/logout") { return .init(status: 204, body: Data()) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence()
        let session = SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )

        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "alpha",
            password: "secret-password"
        )
        let firstAlpha = try #require(session.downloads)
        let alphaPreparedData = Data("alpha-prepared".utf8)
        let alphaOriginalData = Data("alpha-original".utf8)
        let alphaPrepared = try preparedItem(
            id: "shared-id",
            mediaItemID: "shared-media",
            title: "Alpha Prepared",
            userID: "u1",
            bytes: alphaPreparedData.count
        )
        let alphaOriginal = try originalItem(
            itemID: "shared-media",
            title: "Alpha Original",
            userID: "u1",
            bytes: alphaOriginalData.count
        )
        let alphaPreparedDisk = try await commit(
            alphaPreparedData, item: alphaPrepared, into: firstAlpha.directory, userID: "u1"
        )
        let alphaOriginalDisk = try await commit(
            alphaOriginalData, item: alphaOriginal, into: firstAlpha.directory, userID: "u1"
        )
        await firstAlpha.restoreLocalCopies()
        #expect(await firstAlpha.saveLocalResume(
            downloadID: alphaPrepared.id, itemID: "shared-media", position: 40, duration: 100
        ))
        #expect(await firstAlpha.saveLocalResume(
            downloadID: alphaOriginal.id, itemID: "shared-media", position: 70, duration: 120
        ))

        session.signOut()
        #expect(session.currentSession == nil)
        #expect(session.downloads == nil)
        #expect(firstAlpha.isInvalidated)
        #expect(FileManager.default.fileExists(atPath: alphaPreparedDisk.url.path))
        #expect(FileManager.default.fileExists(atPath: alphaOriginalDisk.url.path))
        #expect(!(await firstAlpha.saveLocalResume(
            downloadID: alphaPrepared.id,
            itemID: "shared-media",
            position: 90,
            duration: 100
        )))

        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "beta",
            password: "secret-password"
        )
        let betaSession = try #require(session.currentSession)
        let beta = try #require(session.downloads)
        #expect(beta.directory.path != firstAlpha.directory.path)
        await beta.load(client: betaSession.client)
        #expect(beta.items.isEmpty)
        #expect(beta.localFiles.isEmpty)
        #expect(beta.localResume(for: "shared-id", itemID: "shared-media") == nil)
        #expect(beta.localResume(for: alphaOriginal.id, itemID: "shared-media") == nil)

        let betaPreparedData = Data("beta-prepared".utf8)
        let betaOriginalData = Data("beta-original".utf8)
        let betaPrepared = try preparedItem(
            id: "shared-id",
            mediaItemID: "shared-media",
            title: "Beta Prepared",
            userID: "u2",
            bytes: betaPreparedData.count
        )
        let betaOriginal = try originalItem(
            itemID: "shared-media",
            title: "Beta Original",
            userID: "u2",
            bytes: betaOriginalData.count
        )
        let betaDirectory = beta.directory
        _ = try await commit(betaPreparedData, item: betaPrepared, into: betaDirectory, userID: "u2")
        _ = try await commit(betaOriginalData, item: betaOriginal, into: betaDirectory, userID: "u2")
        let betaWriter = DownloadsStore(
            directory: betaDirectory,
            userID: "u2",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await betaWriter.restoreLocalCopies()
        #expect(await betaWriter.saveLocalResume(
            downloadID: betaPrepared.id, itemID: "shared-media", position: 80, duration: 100
        ))
        #expect(await betaWriter.saveLocalResume(
            downloadID: betaOriginal.id, itemID: "shared-media", position: 90, duration: 120
        ))
        betaWriter.invalidate()
        session.signOut()

        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "alpha",
            password: "secret-password"
        )
        let alphaSession = try #require(session.currentSession)
        let alpha = try #require(session.downloads)
        await alpha.load(client: alphaSession.client)
        #expect(alpha.localResume(for: alphaPrepared.id, itemID: "shared-media")?.positionSeconds == 40)
        #expect(alpha.localResume(for: alphaOriginal.id, itemID: "shared-media")?.positionSeconds == 70)
        #expect(try Data(contentsOf: alphaPreparedDisk.url) == alphaPreparedData)
        #expect(try Data(contentsOf: alphaOriginalDisk.url) == alphaOriginalData)

        let alphaCopy = try #require(
            alpha.localPlaybackCopy(for: "shared-media", downloadID: alphaOriginal.id)
        )
        let alphaState = try #require(alpha.localResume(for: alphaCopy))
        #expect(alphaState.positionSeconds == 70)
        let alphaDecision = PlaybackResumePlanner.decide(
            savedState: alphaState,
            mediaItemId: alphaCopy.itemID,
            knownDuration: alphaState.durationSeconds,
            preferences: PlaybackPreferences(resumeBehaviour: "always")
        )
        #expect(alphaDecision.startPosition == 70)
        let (engine, _, service) = makeOfflineEngine(assetDuration: 120)
        await engine.prepareForLoad(itemId: "shared-media")
        await engine.startOffline(
            url: alphaCopy.url,
            volume: nil,
            resume: alphaDecision.startPosition,
            knownDuration: alphaState.durationSeconds,
            saveProgress: progressHandler(store: alpha, copy: alphaCopy)
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        await engine.handle(.timeMoved(75))
        await engine.tearDown()?.value
        assertNoServerPlayback(service)
        #expect(alpha.localResume(for: alphaOriginal.id, itemID: "shared-media")?.positionSeconds == 75)
        #expect(alpha.localResume(for: alphaPrepared.id, itemID: "shared-media")?.positionSeconds == 40)

        let betaReopened = DownloadsStore(
            directory: betaDirectory,
            userID: "u2",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await betaReopened.restoreLocalCopies()
        #expect(betaReopened.localResume(for: betaPrepared.id, itemID: "shared-media")?.positionSeconds == 80)
        #expect(betaReopened.localResume(for: betaOriginal.id, itemID: "shared-media")?.positionSeconds == 90)
        #expect(log.requests.allSatisfy { request in
            let path = request.url?.path ?? ""
            return path.hasSuffix("/auth/login")
                || path.hasSuffix("/auth/logout")
                || path.hasSuffix("/api/v1/downloads")
        })
        #expect(!log.requests.contains { request in
            let path = request.url?.path ?? ""
            return path.contains("/file")
                || path.contains("/download/")
                || path.contains("/stream")
                || path.contains("/playback-state")
        })
    }
}
