import Foundation
import Testing
@testable import MarinerKit

@MainActor
@Suite("Session offline checkpoint")
struct SessionOfflineCheckpointTests {
    private let serverURL = URL(string: "https://media.example.test/mount")!

    private func temporaryRoot() -> URL {
        URL.temporaryDirectory.appendingPathComponent("mariner-checkpoint-\(UUID().uuidString)", isDirectory: true)
    }

    private func temporaryDefaults() throws -> (suite: String, defaults: UserDefaults) {
        let suite = "com.marinerhq.tests.checkpoint.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (suite, defaults)
    }

    private nonisolated static func authJSON(
        userID: String = "u1",
        username: String = "viewer",
        token: String = "token-1"
    ) -> String {
        """
        {"token":"\(token)","user":{"id":"\(userID)","username":"\(username)","display_name":"Viewer","is_admin":false,"profile":{"id":"p-\(userID)","display_name":"Viewer","kind":"standard"}}}
        """
    }

    private func preparedItem(
        id: String = "d1",
        mediaItemId: String = "m1",
        title: String = "Arrival",
        userID: String = "u1",
        bytes: Int,
        createdAt: Int = 1_700_000_000
    ) throws -> DownloadItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
        {"id":"\(id)","user_id":"\(userID)","media_item_id":"\(mediaItemId)","title":"\(title)",
         "status":"ready","tier_name":"720p","container":"mp4","video_codec":"h264",
         "audio_codec":"aac","estimated_bytes":\(bytes),"file_size":\(bytes),"created_at":\(createdAt)}
        """
        return try decoder.decode(DownloadItem.self, from: Data(json.utf8))
    }

    private func commit(
        bytes: Data,
        item: DownloadItem,
        into directory: URL,
        userID: String = "u1"
    ) async throws -> OfflineCopy {
        let repository = OfflineRepository(directory: directory, userID: userID)
        let staged = URL.temporaryDirectory.appendingPathComponent("checkpoint-stage-\(UUID().uuidString)")
        try bytes.write(to: staged)
        return try await repository.commit(staged, item: item)
    }

    private func makeEngine(duration: Double) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        player.assetDuration = duration
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: true,
            clientSessionId: "checkpoint-test"
        )
        return (engine, player, service)
    }

    private func startOffline(
        engine: PlaybackEngine,
        downloads: DownloadsStore,
        copy: OfflinePlaybackCopy,
        duration: Double
    ) async {
        await engine.prepareForLoad(itemId: copy.itemID)
        await engine.startOffline(
            url: copy.url,
            volume: nil,
            resume: 0,
            knownDuration: duration,
            saveProgress: { position, duration in
                _ = await downloads.saveLocalResume(for: copy, position: position, duration: duration)
            }
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
    }

    private func finalWrite(
        _ store: DownloadsStore,
        copy: OfflinePlaybackCopy,
        position: Double,
        duration: Double = 100
    ) async -> Bool {
        await PlaybackProgressScope.$isFinalWrite.withValue(true) {
            await store.saveLocalResume(for: copy, position: position, duration: duration)
        }
    }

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

    @MainActor
    private final class CheckpointGate {
        private let stream = AsyncStream<Void>.makeStream()
        private var opened = false

        func wait() async {
            if opened { return }
            for await _ in stream.stream { break }
        }

        func open() {
            opened = true
            stream.continuation.finish()
        }
    }

    @MainActor
    private final class CheckpointDeadline {
        private var continuation: CheckedContinuation<Void, Error>?
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private(set) var timeouts: [Duration] = []

        func sleep(for timeout: Duration) async throws {
            timeouts.append(timeout)
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    self.continuation = continuation
                    let waiters = startWaiters
                    startWaiters.removeAll()
                    for waiter in waiters { waiter.resume() }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancel()
                }
            }
        }

        func waitUntilStarted() async {
            if continuation != nil { return }
            await withCheckedContinuation { startWaiters.append($0) }
        }

        func fireDeadline() {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume()
        }

        private func cancel() {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(throwing: CancellationError())
        }
    }

    @Test("actual sign-out persists the final offline teardown position")
    func signOutPersistsFinalOfflinePosition() async throws {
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
            if path.hasSuffix("/auth/login") { return .init(json: Self.authJSON()) }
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
            username: "viewer",
            password: "pass"
        )
        let downloads = try #require(session.downloads)
        let data = Data("offline-video".utf8)
        let item = try preparedItem(bytes: data.count)
        let copyDisk = try await commit(bytes: data, item: item, into: downloads.directory)
        await downloads.restoreLocalCopies()
        let copy = try #require(downloads.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))

        let (engine, _, service) = makeEngine(duration: 100)
        await startOffline(engine: engine, downloads: downloads, copy: copy, duration: 100)
        await engine.handle(.timeMoved(40))
        await engine.handle(.timeMoved(42))
        #expect(downloads.localResume(for: copy)?.positionSeconds == 40)
        let revision = downloads.localResumeRevision

        var teardown: Task<Void, Never>?
        var teardownSawInvalidated = false
        session.onSessionTeardown = { _ in
            teardownSawInvalidated = downloads.isInvalidated
            let task = engine.tearDown()
            teardown = task
            return task
        }
        session.signOut()
        #expect(session.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(downloads.isInvalidated)
        #expect(teardownSawInvalidated)
        await teardown?.value
        // The retiring checkpoint stays local and never republishes the
        // signed-out shell or reaches the server.
        #expect(downloads.localFiles.isEmpty)
        #expect(downloads.localResume(for: copy) == nil)
        #expect(downloads.localResumeRevision == revision)
        #expect(service.savedStates.isEmpty)
        #expect(service.startCalls.isEmpty)
        #expect(service.endCalls.isEmpty)

        let reopened = DownloadsStore(
            directory: downloads.directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await reopened.restoreLocalCopies()
        #expect(reopened.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 42)
        #expect(FileManager.default.fileExists(atPath: copyDisk.url.path))
        #expect(log.requests.allSatisfy { request in
            let path = request.url?.path ?? ""
            return path.hasSuffix("/auth/login") || path.hasSuffix("/auth/logout")
        })
    }

    @Test("outgoing checkpoint preserves completion at the 95 percent threshold")
    func signOutPreservesCompletion() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/auth/login") { return .init(json: Self.authJSON()) }
            if path.hasSuffix("/auth/logout") { return .init(status: 204, body: Data()) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let session = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "viewer",
            password: "pass"
        )
        let downloads = try #require(session.downloads)
        let data = Data("completion-video".utf8)
        let item = try preparedItem(bytes: data.count)
        _ = try await commit(bytes: data, item: item, into: downloads.directory)
        await downloads.restoreLocalCopies()
        let copy = try #require(downloads.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))

        let (engine, _, _) = makeEngine(duration: 100)
        await startOffline(engine: engine, downloads: downloads, copy: copy, duration: 100)
        await engine.handle(.timeMoved(94))
        await engine.handle(.timeMoved(96))
        #expect(downloads.localResume(for: copy)?.completed == false)

        var teardown: Task<Void, Never>?
        session.onSessionTeardown = { _ in
            let task = engine.tearDown()
            teardown = task
            return task
        }
        session.signOut()
        await teardown?.value

        let reopened = DownloadsStore(
            directory: downloads.directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await reopened.restoreLocalCopies()
        let saved = try #require(reopened.localResume(for: item.id, itemID: item.mediaItemId))
        #expect(saved.positionSeconds == 96)
        #expect(saved.completed)
    }

    @Test("non-sign-out invalidation never authorizes a final writer")
    func nonSignOutInvalidationRejectsFinalWriter() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("invalidate-video".utf8)
        let item = try preparedItem(bytes: data.count)
        let client = MarinerClient(baseURL: serverURL)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transfer: { _, _, destination, _ in
                try data.write(to: destination)
            },
            playbackProbe: { _ in true }
        )
        await store.restoreLocalCopies()
        await store.save(item, client: client)
        let copy = try #require(store.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        #expect(await store.saveLocalResume(for: copy, position: 40, duration: 100))
        let revision = store.localResumeRevision

        store.invalidate()

        #expect(!(await store.saveLocalResume(for: copy, position: 50, duration: 100)))
        #expect(!(await finalWrite(store, copy: copy, position: 42)))
        #expect(store.localFiles.isEmpty)
        #expect(store.localResumeRevision == revision)
        let reopened = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await reopened.restoreLocalCopies()
        #expect(reopened.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 40)
        reopened.invalidate()
    }

    @Test("session replacement invalidation rejects a final outgoing writer")
    func replacementInvalidationRejectsFinalWriter() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/auth/login") { return .init(json: Self.authJSON()) }
            if path.hasSuffix("/auth/logout") { return .init(status: 204, body: Data()) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let session = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "viewer",
            password: "pass"
        )
        let downloads = try #require(session.downloads)
        let data = Data("replacement-invalidation".utf8)
        let item = try preparedItem(bytes: data.count)
        _ = try await commit(bytes: data, item: item, into: downloads.directory)
        await downloads.restoreLocalCopies()
        let copy = try #require(downloads.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        #expect(await downloads.saveLocalResume(for: copy, position: 40, duration: 100))
        let active = try #require(session.currentSession)

        session.handleUnauthorized(for: active.client)

        #expect(downloads.isInvalidated)
        #expect(!(await finalWrite(downloads, copy: copy, position: 42)))
        let reopened = DownloadsStore(
            directory: downloads.directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await reopened.restoreLocalCopies()
        #expect(reopened.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 40)
    }

    @Test("explicit sign-out authorizes only the active playback copy's final checkpoint")
    func signOutFencesUnrelatedFinalWriter() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/auth/login") { return .init(json: Self.authJSON()) }
            if path.hasSuffix("/auth/logout") { return .init(status: 204, body: Data()) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let session = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "viewer",
            password: "pass"
        )
        let downloads = try #require(session.downloads)
        let dataA = Data("active-video".utf8)
        let dataB = Data("unrelated-video".utf8)
        let itemA = try preparedItem(id: "d1", mediaItemId: "m1", title: "Active", bytes: dataA.count)
        let itemB = try preparedItem(id: "d2", mediaItemId: "m2", title: "Unrelated", bytes: dataB.count)
        _ = try await commit(bytes: dataA, item: itemA, into: downloads.directory)
        _ = try await commit(bytes: dataB, item: itemB, into: downloads.directory)
        await downloads.restoreLocalCopies()
        let copyA = try #require(downloads.localPlaybackCopy(for: itemA.mediaItemId, downloadID: itemA.id))
        let copyB = try #require(downloads.localPlaybackCopy(for: itemB.mediaItemId, downloadID: itemB.id))
        #expect(await downloads.saveLocalResume(for: copyB, position: 30, duration: 100))
        #expect(await downloads.saveLocalResume(for: copyA, position: 40, duration: 100))

        let gate = CheckpointGate()
        var teardown: Task<Void, Never>?
        session.onSessionTeardown = { _ in
            let task = Task { @MainActor in await gate.wait() }
            teardown = task
            return task
        }
        session.signOut()
        #expect(downloads.isInvalidated)

        #expect(!(await finalWrite(downloads, copy: copyB, position: 60)))
        #expect(await finalWrite(downloads, copy: copyA, position: 42))
        #expect(!(await finalWrite(downloads, copy: copyA, position: 65)))
        gate.open()
        await teardown?.value

        let reopened = DownloadsStore(
            directory: downloads.directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await reopened.restoreLocalCopies()
        #expect(reopened.localResume(for: itemA.id, itemID: itemA.mediaItemId)?.positionSeconds == 42)
        #expect(reopened.localResume(for: itemB.id, itemID: itemB.mediaItemId)?.positionSeconds == 30)
    }

    @Test("hung teardown closes the retiring checkpoint window at the sign-out deadline")
    func hungTeardownClosesRetiringWindow() async throws {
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
            if path.hasSuffix("/auth/login") { return .init(json: Self.authJSON()) }
            if path.hasSuffix("/auth/logout") { return .init(status: 204, body: Data()) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let session = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "viewer",
            password: "pass"
        )
        let downloads = try #require(session.downloads)
        let data = Data("hung-teardown-video".utf8)
        let item = try preparedItem(bytes: data.count)
        _ = try await commit(bytes: data, item: item, into: downloads.directory)
        await downloads.restoreLocalCopies()
        let copy = try #require(downloads.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        #expect(await downloads.saveLocalResume(for: copy, position: 40, duration: 100))

        let gate = CheckpointGate()
        let deadline = CheckpointDeadline()
        var teardown: Task<Void, Never>?
        session.onSessionTeardown = { _ in
            let task = Task { @MainActor in await gate.wait() }
            teardown = task
            return task
        }
        session.signOutCleanupTimeout = .milliseconds(80)
        session.signOutCleanupSleep = { try await deadline.sleep(for: $0) }
        session.signOut()
        await deadline.waitUntilStarted()
        #expect(deadline.timeouts == [.milliseconds(80)])

        deadline.fireDeadline()
        try await waitUntil { log.requests.contains { $0.url?.path.hasSuffix("/auth/logout") == true } }
        #expect(!(await finalWrite(downloads, copy: copy, position: 42)))

        let reopened = DownloadsStore(
            directory: downloads.directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await reopened.restoreLocalCopies()
        #expect(reopened.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 40)
        gate.open()
        await teardown?.value
    }

    @Test("rapid reopen plus newer save rejects the delayed outgoing checkpoint")
    func rapidReopenNewerSaveWins() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/auth/login") {
                let body = requestBodyData(request)
                let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                let username = object?["username"] as? String ?? ""
                let userID = username == "alpha" ? "u1" : "u2"
                let token = username == "alpha" ? "token-alpha" : "token-beta"
                return .init(json: Self.authJSON(userID: userID, username: username, token: token))
            }
            if path.hasSuffix("/auth/logout") { return .init(status: 204, body: Data()) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let session = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "alpha",
            password: "pass"
        )
        let firstDownloads = try #require(session.downloads)
        let data = Data("rapid-newer-video".utf8)
        let item = try preparedItem(bytes: data.count)
        _ = try await commit(bytes: data, item: item, into: firstDownloads.directory)
        await firstDownloads.restoreLocalCopies()
        let copy = try #require(firstDownloads.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        let (engine, _, _) = makeEngine(duration: 100)
        await startOffline(engine: engine, downloads: firstDownloads, copy: copy, duration: 100)
        await engine.handle(.timeMoved(40))
        await engine.handle(.timeMoved(42))
        #expect(firstDownloads.localResume(for: copy)?.positionSeconds == 40)

        let gate = CheckpointGate()
        var teardown: Task<Void, Never>?
        session.onSessionTeardown = { _ in
            let task = Task { @MainActor in
                await gate.wait()
                _ = await engine.tearDown()?.value
            }
            teardown = task
            return task
        }
        session.signOutCleanupTimeout = .seconds(10)
        session.signOut()

        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "alpha",
            password: "pass"
        )
        let relogin = try #require(session.downloads)
        await relogin.restoreLocalCopies()
        #expect(relogin.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 40)
        #expect(await relogin.saveLocalResume(
            downloadID: item.id,
            itemID: item.mediaItemId,
            position: 60,
            duration: 100
        ))

        gate.open()
        await teardown?.value
        #expect(relogin.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 60)

        let reopened = DownloadsStore(
            directory: firstDownloads.directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await reopened.restoreLocalCopies()
        #expect(reopened.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 60)
    }

    @Test("rapid reopen replacement rejects the delayed outgoing checkpoint")
    func rapidReopenReplacementWins() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/auth/login") { return .init(json: Self.authJSON()) }
            if path.hasSuffix("/auth/logout") { return .init(status: 204, body: Data()) }
            if path.hasSuffix("/api/v1/downloads") { return .init(json: "[]") }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let session = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "viewer",
            password: "pass"
        )
        let firstDownloads = try #require(session.downloads)
        let data = Data("original-replaced-video".utf8)
        let item = try preparedItem(title: "Original", bytes: data.count)
        _ = try await commit(bytes: data, item: item, into: firstDownloads.directory)
        await firstDownloads.restoreLocalCopies()
        let copy = try #require(firstDownloads.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        let (engine, _, _) = makeEngine(duration: 100)
        await startOffline(engine: engine, downloads: firstDownloads, copy: copy, duration: 100)
        await engine.handle(.timeMoved(40))
        await engine.handle(.timeMoved(42))

        let gate = CheckpointGate()
        var teardown: Task<Void, Never>?
        session.onSessionTeardown = { _ in
            let task = Task { @MainActor in
                await gate.wait()
                _ = await engine.tearDown()?.value
            }
            teardown = task
            return task
        }
        session.signOutCleanupTimeout = .seconds(10)
        session.signOut()

        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "viewer",
            password: "pass"
        )
        let relogin = try #require(session.downloads)
        let sessionClient = try #require(session.currentSession?.client)
        await relogin.load(client: sessionClient)
        let savedRow = try #require(relogin.items.first { $0.id == item.id })
        await relogin.delete(savedRow, client: sessionClient)
        let replacementData = Data("replacement-video".utf8)
        let replacement = try preparedItem(title: "Replacement", bytes: replacementData.count)
        _ = try await commit(bytes: replacementData, item: replacement, into: firstDownloads.directory)

        gate.open()
        await teardown?.value

        let reopened = DownloadsStore(
            directory: firstDownloads.directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await reopened.restoreLocalCopies()
        let restored = try #require(reopened.items.first { $0.id == item.id })
        #expect(restored.title == "Replacement")
        #expect(reopened.localResume(for: item.id, itemID: item.mediaItemId) == nil)
    }

    @Test("finish and explicit purging close the retiring checkpoint window")
    func retiringWindowCloses() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("window-video".utf8)
        let item = try preparedItem(bytes: data.count)
        let client = MarinerClient(baseURL: serverURL)
        let store = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            transfer: { _, _, destination, _ in
                try data.write(to: destination)
            },
            playbackProbe: { _ in true }
        )
        await store.restoreLocalCopies()
        await store.save(item, client: client)
        let copy = try #require(store.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        #expect(await store.saveLocalResume(for: copy, position: 40, duration: 100))

        store.invalidate()
        store.finishOutgoingCheckpoint()
        #expect(!(await finalWrite(store, copy: copy, position: 42)))

        let reopened = DownloadsStore(
            directory: root,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await reopened.restoreLocalCopies()
        let copyAgain = try #require(reopened.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        #expect(await reopened.saveLocalResume(for: copyAgain, position: 45, duration: 100))
        #expect(await reopened.clearLocalCopies().value)
        #expect(!(await finalWrite(reopened, copy: copyAgain, position: 55)))
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test("same-account rapid relogin sees the outgoing final checkpoint")
    func rapidReloginSeesCheckpoint() async throws {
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
            if path.hasSuffix("/auth/logout") { return .init(status: 204, body: Data()) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let session = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "alpha",
            password: "pass"
        )
        let firstDownloads = try #require(session.downloads)
        let data = Data("rapid-video".utf8)
        let item = try preparedItem(bytes: data.count)
        _ = try await commit(bytes: data, item: item, into: firstDownloads.directory)
        await firstDownloads.restoreLocalCopies()
        let copy = try #require(firstDownloads.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        let (engine, _, _) = makeEngine(duration: 100)
        await startOffline(engine: engine, downloads: firstDownloads, copy: copy, duration: 100)
        await engine.handle(.timeMoved(40))
        await engine.handle(.timeMoved(42))

        var teardown: Task<Void, Never>?
        session.onSessionTeardown = { _ in
            let task = engine.tearDown()
            teardown = task
            return task
        }
        session.signOut()
        #expect(session.currentSession == nil)
        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "alpha",
            password: "pass"
        )
        let relogin = try #require(session.downloads)
        await teardown?.value
        await relogin.restoreLocalCopies()
        #expect(relogin.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 42)
        #expect(firstDownloads.isInvalidated)
        #expect(firstDownloads.localFiles.isEmpty)
        #expect(log.requests.allSatisfy { request in
            let path = request.url?.path ?? ""
            return path.hasSuffix("/auth/login") || path.hasSuffix("/auth/logout")
        })
    }

    @Test("outgoing final checkpoint stays isolated when switching accounts")
    func signOutCheckpointIsolatedAcrossAccounts() async throws {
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
            if path.hasSuffix("/auth/logout") { return .init(status: 204, body: Data()) }
            if path.hasSuffix("/api/v1/downloads") { return .init(json: "[]") }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let session = SessionStore(
            persistence: InMemorySessionPersistence(),
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
        try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "alpha",
            password: "pass"
        )
        let alphaDownloads = try #require(session.downloads)
        let data = Data("alpha-video".utf8)
        let item = try preparedItem(bytes: data.count)
        _ = try await commit(bytes: data, item: item, into: alphaDownloads.directory)
        await alphaDownloads.restoreLocalCopies()
        let copy = try #require(alphaDownloads.localPlaybackCopy(for: item.mediaItemId, downloadID: item.id))
        let (engine, _, _) = makeEngine(duration: 100)
        await startOffline(engine: engine, downloads: alphaDownloads, copy: copy, duration: 100)
        await engine.handle(.timeMoved(40))
        await engine.handle(.timeMoved(42))

        var teardown: Task<Void, Never>?
        session.onSessionTeardown = { _ in
            let task = engine.tearDown()
            teardown = task
            return task
        }
        session.signOut()
        await teardown?.value

        let betaUser = try await session.signIn(
            serverAddress: serverURL.absoluteString,
            username: "beta",
            password: "pass"
        )
        #expect(betaUser.id == "u2")
        let betaDownloads = try #require(session.downloads)
        await betaDownloads.load(
            client: try #require(session.currentSession?.client)
        )
        #expect(betaDownloads.localFiles.isEmpty)
        #expect(betaDownloads.localResume(for: item.id, itemID: item.mediaItemId) == nil)
        #expect(betaDownloads.directory.path != alphaDownloads.directory.path)

        let alphaReopened = DownloadsStore(
            directory: alphaDownloads.directory,
            userID: "u1",
            automaticallySavesReadyCopies: false,
            playbackProbe: { _ in true }
        )
        await alphaReopened.restoreLocalCopies()
        #expect(alphaReopened.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 42)
        #expect(log.requests.allSatisfy { request in
            let path = request.url?.path ?? ""
            return path.hasSuffix("/auth/login")
                || path.hasSuffix("/auth/logout")
                || path.hasSuffix("/api/v1/downloads")
        })
    }
}
