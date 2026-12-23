import Foundation
import Testing
@testable import MarinerKit

@MainActor
@Suite("Offline retention across sign-out")
struct SessionOfflineRetentionTests {
    private nonisolated static func authJSON(
        userID: String = "u1",
        username: String = "viewer",
        token: String = "token-1"
    ) -> String {
        """
        {"token":"\(token)","user":{"id":"\(userID)","username":"\(username)","display_name":"Viewer","is_admin":false,"profile":{"id":"p-\(userID)","display_name":"Viewer","kind":"standard"}}}
        """
    }

    private static func baseURL() throws -> URL {
        try #require(URL(string: "https://media.example.test/mount"))
    }

    private func temporaryRoot() -> URL {
        URL.temporaryDirectory.appendingPathComponent("mariner-retention-\(UUID().uuidString)", isDirectory: true)
    }

    private func temporaryDefaults() throws -> (suite: String, defaults: UserDefaults) {
        let suite = "com.marinerhq.tests.retention.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (suite, defaults)
    }

    private func makeStore(
        persistence: any SessionPersistence = InMemorySessionPersistence(),
        stub: StubSession,
        root: URL,
        defaults: UserDefaults
    ) -> SessionStore {
        SessionStore(
            persistence: persistence,
            session: stub.session,
            offline: SessionDownloads(root: root, defaults: defaults)
        )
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

    private func originalItem(
        itemID: String = "m2",
        title: String = "Original Film",
        userID: String = "u1",
        bytes: Int
    ) throws -> DownloadItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let original = try decoder.decode(
            DownloadOriginal.self,
            from: Data("""
            {"filename":"film.mkv","size_bytes":\(bytes),"content_type":"video/x-matroska","container":"mkv"}
            """.utf8)
        )
        return try #require(
            DownloadItem.localOriginal(
                itemId: itemID,
                title: title,
                original: original,
                userID: userID
            )
        )
    }

    @discardableResult
    private func commit(
        bytes: Data,
        item: DownloadItem,
        into directory: URL,
        userID: String = "u1"
    ) async throws -> OfflineCopy {
        let repository = OfflineRepository(directory: directory, userID: userID)
        let staged = URL.temporaryDirectory.appendingPathComponent("retention-stage-\(UUID().uuidString)")
        try bytes.write(to: staged)
        return try await repository.commit(staged, item: item)
    }

    private func seedResume(
        downloadID: String,
        itemID: String,
        position: Double,
        duration: Double,
        in directory: URL,
        userID: String = "u1"
    ) async {
        let store = DownloadsStore(directory: directory, userID: userID)
        await store.restoreLocalCopies()
        #expect(
            await store.saveLocalResume(
                downloadID: downloadID,
                itemID: itemID,
                position: position,
                duration: duration
            )
        )
        store.invalidate()
    }

    private func pendingKey(serverURL: URL, userID: String, root: URL) -> String {
        "mariner.pendingOfflineRemoval."
            + OfflineDownloads.accountPath(serverURL: serverURL, userID: userID, in: root).lastPathComponent
    }

    private func recordURL(for copy: OfflineCopy) -> URL {
        copy.url.deletingPathExtension().appendingPathExtension("json")
    }

    private func resumeURL(for copy: OfflineCopy) -> URL {
        copy.url.deletingLastPathComponent()
            .appendingPathComponent(OfflineRepository.resumeFileName(for: copy.item.id))
    }

    private func setPermissions(_ permissions: Int, on url: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: url.path
        )
    }

    @Test("Explicit sign-out keeps prepared and original copies, metadata and resume, and relogin rediscovers them without downloading")
    func signOutPreservesAndReloginRediscovers() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let server = try Self.baseURL()
        let log = RequestLog()
        let auth = Self.authJSON()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/auth/login") { return .init(json: auth) }
            if path.hasSuffix("/api/v1/downloads") { return .init(json: "[]") }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }

        let persistence = InMemorySessionPersistence()
        let store = makeStore(persistence: persistence, stub: stub, root: root, defaults: defaults)
        try await store.signIn(
            serverAddress: server.absoluteString,
            username: "viewer",
            password: "secret-password"
        )
        let active = try #require(store.currentSession)
        let first = try #require(store.downloads)
        #expect(
            first.directory.path
                == OfflineDownloads.accountPath(
                    serverURL: active.serverURL,
                    userID: active.user.id,
                    in: root
                ).path
        )

        let preparedData = Data("prepared-video".utf8)
        let originalData = Data("original-video".utf8)
        let prepared = try preparedItem(bytes: preparedData.count)
        let original = try originalItem(bytes: originalData.count)
        let preparedCopy = try await commit(bytes: preparedData, item: prepared, into: first.directory)
        let originalCopy = try await commit(bytes: originalData, item: original, into: first.directory)
        #expect(original.isOriginalLocalCopy)
        await first.restoreLocalCopies()
        #expect(
            await first.saveLocalResume(
                downloadID: prepared.id,
                itemID: prepared.mediaItemId,
                position: 40,
                duration: 100
            )
        )
        #expect(
            await first.saveLocalResume(
                downloadID: original.id,
                itemID: original.mediaItemId,
                position: 60,
                duration: 120
            )
        )
        let preparedFolder = preparedCopy.url.deletingLastPathComponent()
        let originalFolder = originalCopy.url.deletingLastPathComponent()
        let preservedFiles = [
            preparedCopy.url,
            recordURL(for: preparedCopy),
            preparedFolder.appendingPathComponent("title.txt"),
            resumeURL(for: preparedCopy),
            originalCopy.url,
            recordURL(for: originalCopy),
            originalFolder.appendingPathComponent("title.txt"),
            resumeURL(for: originalCopy)
        ]
        for url in preservedFiles {
            #expect(FileManager.default.fileExists(atPath: url.path), "\(url.path)")
        }

        store.signOut()

        #expect(store.currentSession == nil)
        #expect(store.downloads == nil)
        #expect(store.notice == nil)
        #expect(persistence.load() == nil)
        #expect(first.isInvalidated)
        #expect(first.localFiles.isEmpty)
        #expect(defaults.string(forKey: pendingKey(serverURL: server, userID: "u1", root: root)) == nil)
        let domain = defaults.persistentDomain(forName: suite) ?? [:]
        let persistedDescription = String(describing: domain)
        #expect(!persistedDescription.contains("secret-password"))
        #expect(!persistedDescription.contains("token-1"))
        #expect(!persistedDescription.contains("viewer"))
        for url in preservedFiles {
            #expect(FileManager.default.fileExists(atPath: url.path), "\(url.path)")
        }
        #expect(try Data(contentsOf: preparedCopy.url) == preparedData)
        #expect(try Data(contentsOf: originalCopy.url) == originalData)

        // A retired store cannot write resume data or change the signed-out shell.
        #expect(
            !(await first.saveLocalResume(
                downloadID: prepared.id,
                itemID: prepared.mediaItemId,
                position: 80,
                duration: 100
            ))
        )
        let diskAfterSignOut = try await OfflineRepository(directory: first.directory, userID: "u1").restore()
        #expect(diskAfterSignOut.first { $0.item.id == prepared.id }?.resume?.positionSeconds == 40)

        let reloginStore = makeStore(stub: stub, root: root, defaults: defaults)
        #expect(reloginStore.currentSession == nil)
        try await reloginStore.signIn(
            serverAddress: server.absoluteString,
            username: "viewer",
            password: "secret-password"
        )
        let reloginSession = try #require(reloginStore.currentSession)
        let relogin = try #require(reloginStore.downloads)
        #expect(relogin.directory.path == first.directory.path)
        await relogin.load(client: reloginSession.client)
        #expect(relogin.errorMessage == nil)
        #expect(relogin.localFiles.count == 2)
        #expect(relogin.items.map(\.id).sorted() == [prepared.id, original.id].sorted())
        let restoredPrepared = try #require(relogin.items.first { $0.id == prepared.id })
        #expect(restoredPrepared == prepared)
        let restoredOriginal = try #require(relogin.items.first { $0.id == original.id })
        #expect(restoredOriginal.isOriginalLocalCopy)
        #expect(restoredOriginal.title == original.title)
        #expect(restoredOriginal.mediaItemId == original.mediaItemId)
        #expect(relogin.localTitle(for: prepared.mediaItemId, downloadID: prepared.id) == "Arrival")
        #expect(relogin.localTitle(for: original.mediaItemId, downloadID: original.id) == "Original Film")
        let restoredPreparedURL = try #require(relogin.localURL(for: prepared.mediaItemId, downloadID: prepared.id))
        let restoredOriginalURL = try #require(relogin.localURL(for: original.mediaItemId, downloadID: original.id))
        #expect(try Data(contentsOf: restoredPreparedURL) == preparedData)
        #expect(try Data(contentsOf: restoredOriginalURL) == originalData)
        #expect(relogin.localResume(for: prepared.id, itemID: prepared.mediaItemId)?.positionSeconds == 40)
        #expect(relogin.localResume(for: original.id, itemID: original.mediaItemId)?.positionSeconds == 60)
        #expect(relogin.localPlaybackCopy(for: prepared.mediaItemId, downloadID: prepared.id) != nil)
        let restoredValues = try restoredOriginalURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(restoredValues.isExcludedFromBackup == true)
        #expect(
            log.requests.allSatisfy { request in
                let path = request.url?.path ?? ""
                return path.hasSuffix("/auth/login")
                    || path.hasSuffix("/auth/logout")
                    || path.hasSuffix("/api/v1/downloads")
            }
        )
        #expect(log.requests.filter { $0.url?.path.hasSuffix("/api/v1/downloads") == true }.count == 1)
        #expect(
            log.requests.allSatisfy { request in
                let path = request.url?.path ?? ""
                return !path.contains("/file")
                    && !path.contains("/download/")
                    && !path.contains("/stream")
            }
        )

        // Export stages a temporary copy without deleting or downloading again.
        let mediaRequestCount = log.requests.filter { request in
            let path = request.url?.path ?? ""
            return path.contains("/file") || path.contains("/download/") || path.contains("/stream")
        }.count
        let staged = try MarinerClient.stageOriginalExport(
            from: restoredOriginalURL,
            filename: "film.mkv",
            expectedBytes: originalData.count
        )
        defer { MarinerClient.removeStagedOriginalFile(at: staged) }
        #expect(staged != restoredOriginalURL)
        #expect(staged.lastPathComponent == "film.mkv")
        #expect(try Data(contentsOf: staged) == originalData)
        #expect(try Data(contentsOf: restoredOriginalURL) == originalData)
        #expect(log.requests.filter { request in
            let path = request.url?.path ?? ""
            return path.contains("/file") || path.contains("/download/") || path.contains("/stream")
        }.count == mediaRequestCount)

        // Explicit local deletion removes only the targeted copy and its resume metadata.
        await relogin.delete(restoredOriginal, client: reloginSession.client)
        #expect(relogin.localURL(for: original.mediaItemId, downloadID: original.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: originalCopy.url.path))
        #expect(!FileManager.default.fileExists(atPath: originalFolder.path))
        #expect(relogin.localURL(for: prepared.mediaItemId, downloadID: prepared.id) != nil)
        #expect(FileManager.default.fileExists(atPath: preparedCopy.url.path))
        #expect(FileManager.default.fileExists(atPath: resumeURL(for: preparedCopy).path))
        #expect(relogin.localResume(for: prepared.id, itemID: prepared.mediaItemId)?.positionSeconds == 40)

        let preparedState = try #require(relogin.items.first { $0.id == prepared.id })
        await relogin.delete(preparedState, client: reloginSession.client)
        #expect(relogin.localFiles.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: preparedCopy.url.path))
        #expect(!FileManager.default.fileExists(atPath: preparedFolder.path))
        #expect(!FileManager.default.fileExists(atPath: resumeURL(for: preparedCopy).path))
        #expect(log.requests.filter { $0.httpMethod == "DELETE" }.isEmpty)
    }

    @Test("A legacy pending removal applies only to the exact account directory and clears before later saves")
    func legacyPendingIntentIsolatedAndCleared() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let server = try Self.baseURL()
        // Collision-prone lossy IDs that must remain distinct under the account key.
        let firstUser = "u/a"
        let secondUser = "u_a"
        let firstDirectory = OfflineDownloads.accountPath(
            serverURL: server,
            userID: firstUser,
            in: root
        )
        let secondDirectory = OfflineDownloads.accountPath(
            serverURL: server,
            userID: secondUser,
            in: root
        )
        #expect(firstDirectory.path.lowercased() != secondDirectory.path.lowercased())

        let firstData = Data("first-account-video".utf8)
        let secondData = Data("second-account-video".utf8)
        let firstItem = try preparedItem(title: "First", userID: firstUser, bytes: firstData.count)
        let secondItem = try preparedItem(title: "Second", userID: secondUser, bytes: secondData.count)
        let firstCopy = try await commit(
            bytes: firstData,
            item: firstItem,
            into: firstDirectory,
            userID: firstUser
        )
        let secondCopy = try await commit(
            bytes: secondData,
            item: secondItem,
            into: secondDirectory,
            userID: secondUser
        )
        await seedResume(
            downloadID: firstItem.id,
            itemID: firstItem.mediaItemId,
            position: 40,
            duration: 100,
            in: firstDirectory,
            userID: firstUser
        )
        await seedResume(
            downloadID: secondItem.id,
            itemID: secondItem.mediaItemId,
            position: 80,
            duration: 100,
            in: secondDirectory,
            userID: secondUser
        )
        let firstKey = "mariner.pendingOfflineRemoval." + firstDirectory.lastPathComponent
        let secondKey = "mariner.pendingOfflineRemoval." + secondDirectory.lastPathComponent
        defaults.set(UUID().uuidString, forKey: firstKey)

        let firstStub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/login") == true {
                return .init(json: Self.authJSON(userID: firstUser, username: "slash", token: "token-slash"))
            }
            if request.url?.path.hasSuffix("/api/v1/downloads") == true { return .init(json: "[]") }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { firstStub.invalidate() }
        let firstStore = makeStore(stub: firstStub, root: root, defaults: defaults)
        try await firstStore.signIn(serverAddress: server.absoluteString, username: "slash", password: "pass")
        let firstDownloads = try #require(firstStore.downloads)
        #expect(firstDownloads.directory.path == firstDirectory.path)
        await firstDownloads.restoreLocalCopies()
        #expect(firstDownloads.errorMessage == nil)
        #expect(firstDownloads.localFiles.isEmpty)
        #expect(defaults.string(forKey: firstKey) == nil)
        #expect(defaults.string(forKey: secondKey) == nil)
        #expect(!FileManager.default.fileExists(atPath: firstCopy.url.path))
        let remainingFirst = (try? FileManager.default.contentsOfDirectory(atPath: firstDirectory.path)) ?? []
        #expect(remainingFirst.isEmpty)
        #expect(FileManager.default.fileExists(atPath: secondCopy.url.path))
        #expect(try Data(contentsOf: secondCopy.url) == secondData)
        let secondRestored = try await OfflineRepository(directory: secondDirectory, userID: secondUser).restore()
        #expect(secondRestored.first?.resume?.positionSeconds == 80)

        // New sign-outs do not record another intent for either account.
        firstStore.signOut()
        #expect(defaults.string(forKey: firstKey) == nil)
        #expect(defaults.string(forKey: secondKey) == nil)

        // A copy saved after the verified removal is not touched by the old intent.
        let freshData = Data("fresh-after-purge".utf8)
        let freshItem = try preparedItem(
            id: "d-fresh",
            mediaItemId: "m-fresh",
            title: "Fresh",
            userID: firstUser,
            bytes: freshData.count
        )
        let freshCopy = try await commit(
            bytes: freshData,
            item: freshItem,
            into: firstDirectory,
            userID: firstUser
        )
        let firstRelogin = makeStore(stub: firstStub, root: root, defaults: defaults)
        try await firstRelogin.signIn(serverAddress: server.absoluteString, username: "slash", password: "pass")
        let firstReloginDownloads = try #require(firstRelogin.downloads)
        await firstReloginDownloads.restoreLocalCopies()
        #expect(firstReloginDownloads.errorMessage == nil)
        #expect(firstReloginDownloads.localURL(for: freshItem.mediaItemId, downloadID: freshItem.id) != nil)
        #expect(try Data(contentsOf: freshCopy.url) == freshData)
        #expect(defaults.string(forKey: firstKey) == nil)
        firstRelogin.signOut()

        // The unrelated account keeps its copy across sign-out and relogin.
        let secondStub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/login") == true {
                return .init(json: Self.authJSON(userID: secondUser, username: "underscore", token: "token-underscore"))
            }
            if request.url?.path.hasSuffix("/api/v1/downloads") == true { return .init(json: "[]") }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { secondStub.invalidate() }
        let secondStore = makeStore(stub: secondStub, root: root, defaults: defaults)
        try await secondStore.signIn(serverAddress: server.absoluteString, username: "underscore", password: "pass")
        let secondDownloads = try #require(secondStore.downloads)
        await secondDownloads.restoreLocalCopies()
        #expect(secondDownloads.localTitle(for: secondItem.mediaItemId, downloadID: secondItem.id) == "Second")
        #expect(secondDownloads.localResume(for: secondItem.id, itemID: secondItem.mediaItemId)?.positionSeconds == 80)
        #expect(try Data(contentsOf: secondCopy.url) == secondData)
        secondStore.signOut()
        #expect(FileManager.default.fileExists(atPath: secondCopy.url.path))
        #expect(defaults.string(forKey: secondKey) == nil)
    }

    @Test("A failed legacy removal fails closed, keeps its marker, and retries before restoring on reopen")
    func legacyPendingIntentFailureAndRetry() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            try? setPermissions(0o755, on: root)
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let server = try Self.baseURL()
        let directory = OfflineDownloads.accountPath(serverURL: server, userID: "u1", in: root)
        let oldData = Data("old-copy".utf8)
        let oldItem = try preparedItem(bytes: oldData.count)
        let oldCopy = try await commit(bytes: oldData, item: oldItem, into: directory)
        await seedResume(
            downloadID: oldItem.id,
            itemID: oldItem.mediaItemId,
            position: 40,
            duration: 100,
            in: directory
        )
        let key = "mariner.pendingOfflineRemoval." + directory.lastPathComponent
        defaults.set(UUID().uuidString, forKey: key)
        try setPermissions(0o555, on: root)

        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path.hasSuffix("/auth/login") == true {
                return .init(json: Self.authJSON())
            }
            if request.url?.path.hasSuffix("/api/v1/downloads") == true { return .init(json: "[]") }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let blockedStore = makeStore(stub: stub, root: root, defaults: defaults)
        try await blockedStore.signIn(serverAddress: server.absoluteString, username: "viewer", password: "pass")
        let blockedSession = try #require(blockedStore.currentSession)
        let blockedDownloads = try #require(blockedStore.downloads)
        await blockedDownloads.restoreLocalCopies()
        #expect(blockedDownloads.errorMessage != nil)
        #expect(blockedDownloads.localFiles.isEmpty)
        #expect(blockedDownloads.localURL(for: oldItem.mediaItemId, downloadID: oldItem.id) == nil)
        #expect(defaults.string(forKey: key) != nil)
        #expect(FileManager.default.fileExists(atPath: oldCopy.url.path))

        // Even though the account directory itself is writable, a failed pending
        // removal blocks publication and new writes.
        let newData = Data("blocked-new".utf8)
        let newItem = try preparedItem(
            id: "d-new",
            mediaItemId: "m-new",
            title: "Blocked",
            bytes: newData.count
        )
        await blockedDownloads.save(newItem, client: blockedSession.client)
        #expect(blockedDownloads.localURL(for: newItem.mediaItemId, downloadID: newItem.id) == nil)
        #expect(!log.requests.contains { ($0.url?.path ?? "").contains("/file") || ($0.url?.path ?? "").contains("/download/") })
        #expect(FileManager.default.fileExists(atPath: oldCopy.url.path))

        try setPermissions(0o755, on: root)
        let retryStore = makeStore(stub: stub, root: root, defaults: defaults)
        try await retryStore.signIn(serverAddress: server.absoluteString, username: "viewer", password: "pass")
        let retryDownloads = try #require(retryStore.downloads)
        await retryDownloads.restoreLocalCopies()
        #expect(retryDownloads.errorMessage == nil)
        #expect(retryDownloads.localFiles.isEmpty)
        #expect(retryDownloads.items.isEmpty)
        #expect(defaults.string(forKey: key) == nil)
        #expect(!FileManager.default.fileExists(atPath: oldCopy.url.path))

        // After the verified purge clears the marker, newly saved copies survive.
        let freshData = Data("fresh-after-retry".utf8)
        let freshItem = try preparedItem(
            id: "d-fresh",
            mediaItemId: "m-fresh",
            title: "Fresh",
            bytes: freshData.count
        )
        let freshCopy = try await commit(bytes: freshData, item: freshItem, into: retryDownloads.directory)
        let restoredStore = makeStore(stub: stub, root: root, defaults: defaults)
        try await restoredStore.signIn(serverAddress: server.absoluteString, username: "viewer", password: "pass")
        let restoredDownloads = try #require(restoredStore.downloads)
        await restoredDownloads.restoreLocalCopies()
        #expect(restoredDownloads.localURL(for: freshItem.mediaItemId, downloadID: freshItem.id) != nil)
        #expect(try Data(contentsOf: freshCopy.url) == freshData)
        #expect(defaults.string(forKey: key) == nil)
        restoredStore.signOut()
        #expect(FileManager.default.fileExists(atPath: freshCopy.url.path))
        #expect(defaults.string(forKey: key) == nil)
    }

    @Test("Rapid pending-intent reopens finish cleanup before later copies can be removed")
    func rapidPendingReopenPreservesLaterCopy() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let server = try Self.baseURL()
        let stub = StubSession { request in
            if request.url?.path.hasSuffix("/auth/login") == true {
                return .init(json: Self.authJSON())
            }
            if request.url?.path.hasSuffix("/api/v1/downloads") == true { return .init(json: "[]") }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let owner = makeStore(stub: stub, root: root, defaults: defaults)
        try await owner.signIn(serverAddress: server.absoluteString, username: "viewer", password: "pass")
        let active = try #require(owner.currentSession)
        let directory = OfflineDownloads.accountPath(serverURL: server, userID: "u1", in: root)
        let oldData = Data("old-rapid".utf8)
        let oldItem = try preparedItem(bytes: oldData.count)
        let oldCopy = try await commit(bytes: oldData, item: oldItem, into: directory)
        let key = "mariner.pendingOfflineRemoval." + directory.lastPathComponent
        defaults.set(UUID().uuidString, forKey: key)
        owner.signOut()

        let downloads = SessionDownloads(root: root, defaults: defaults)
        let first = downloads.open(active)
        let second = downloads.open(active)
        // The pending marker is only cleared inside the verified purge barrier.
        #expect(defaults.string(forKey: key) != nil)
        await second.restoreLocalCopies()
        #expect(second.errorMessage == nil)
        #expect(second.localFiles.isEmpty)
        #expect(defaults.string(forKey: key) == nil)
        #expect(!FileManager.default.fileExists(atPath: oldCopy.url.path))
        #expect(!first.isInvalidated)

        let freshData = Data("fresh-rapid".utf8)
        let freshItem = try preparedItem(
            id: "d-fresh",
            mediaItemId: "m-fresh",
            title: "Fresh",
            bytes: freshData.count
        )
        let freshCopy = try await commit(bytes: freshData, item: freshItem, into: second.directory)
        let opened = downloads.open(active)
        await opened.restoreLocalCopies()
        #expect(opened.localURL(for: freshItem.mediaItemId, downloadID: freshItem.id) != nil)
        #expect(try Data(contentsOf: freshCopy.url) == freshData)
        #expect(defaults.string(forKey: key) == nil)
        second.invalidate()
        opened.invalidate()
    }

    @Test("Rapid account switches keep same-id copies and resume isolated with no cross-account purge")
    func rapidAccountSwitchesStayIsolated() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let server = try Self.baseURL()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/auth/login") {
                let data = requestBodyData(request)
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let username = object?["username"] as? String ?? ""
                let userID = username == "alpha" ? "u1" : "u2"
                let token = username == "alpha" ? "token-alpha" : "token-beta"
                return .init(json: Self.authJSON(userID: userID, username: username, token: token))
            }
            if path.hasSuffix("/api/v1/downloads") { return .init(json: "[]") }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = makeStore(stub: stub, root: root, defaults: defaults)
        let alphaData = Data("alpha-video".utf8)
        let betaData = Data("beta-video".utf8)

        try await store.signIn(serverAddress: server.absoluteString, username: "alpha", password: "pass")
        let firstAlpha = try #require(store.downloads)
        let alphaItem = try preparedItem(title: "Alpha", userID: "u1", bytes: alphaData.count)
        let alphaCopy = try await commit(bytes: alphaData, item: alphaItem, into: firstAlpha.directory, userID: "u1")
        await seedResume(
            downloadID: alphaItem.id,
            itemID: alphaItem.mediaItemId,
            position: 40,
            duration: 100,
            in: firstAlpha.directory,
            userID: "u1"
        )
        store.signOut()
        #expect(FileManager.default.fileExists(atPath: alphaCopy.url.path))

        try await store.signIn(serverAddress: server.absoluteString, username: "beta", password: "pass")
        let betaSession = try #require(store.currentSession)
        let beta = try #require(store.downloads)
        #expect(beta.directory.path != firstAlpha.directory.path)
        await beta.load(client: betaSession.client)
        #expect(beta.localFiles.isEmpty)
        #expect(beta.items.isEmpty)
        let betaItem = try preparedItem(title: "Beta", userID: "u2", bytes: betaData.count)
        let betaCopy = try await commit(bytes: betaData, item: betaItem, into: beta.directory, userID: "u2")
        await seedResume(
            downloadID: betaItem.id,
            itemID: betaItem.mediaItemId,
            position: 80,
            duration: 100,
            in: beta.directory,
            userID: "u2"
        )
        store.signOut()

        try await store.signIn(serverAddress: server.absoluteString, username: "alpha", password: "pass")
        let alphaSession = try #require(store.currentSession)
        let alpha = try #require(store.downloads)
        await alpha.load(client: alphaSession.client)
        #expect(alpha.localTitle(for: alphaItem.mediaItemId, downloadID: alphaItem.id) == "Alpha")
        #expect(try Data(contentsOf: try #require(alpha.localURL(for: alphaItem.mediaItemId, downloadID: alphaItem.id))) == alphaData)
        #expect(alpha.localResume(for: alphaItem.id, itemID: alphaItem.mediaItemId)?.positionSeconds == 40)
        let alphaURL = try #require(alpha.localURL(for: alphaItem.mediaItemId, downloadID: alphaItem.id))
        #expect(alphaURL.resolvingSymlinksInPath().path.hasPrefix(alpha.directory.resolvingSymlinksInPath().path))
        #expect(try Data(contentsOf: alphaURL) == alphaData)
        #expect(beta.localURL(for: betaItem.mediaItemId, downloadID: betaItem.id) == nil)
        #expect(beta.localFiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: betaCopy.url.path))
        #expect(try Data(contentsOf: betaCopy.url) == betaData)
        #expect(defaults.string(forKey: pendingKey(serverURL: server, userID: "u1", root: root)) == nil)
        #expect(defaults.string(forKey: pendingKey(serverURL: server, userID: "u2", root: root)) == nil)
        #expect(log.requests.allSatisfy { request in
            let path = request.url?.path ?? ""
            return path.hasSuffix("/auth/login")
                || path.hasSuffix("/auth/logout")
                || path.hasSuffix("/api/v1/downloads")
        })
    }

    @Test("Sign-out revokes downloads before teardown, clears credentials and keeps files")
    func signOutInvalidatesBeforeTeardown() async throws {
        let root = temporaryRoot()
        let defaultsFixture = try temporaryDefaults()
        let defaults = defaultsFixture.defaults
        let suite = defaultsFixture.suite
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let server = try Self.baseURL()
        let auth = Self.authJSON()
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/auth/login") { return .init(json: auth) }
            if path.hasSuffix("/api/v1/downloads") { return .init(json: "[]") }
            return .init(status: 204, body: Data())
        }
        defer { stub.invalidate() }
        let persistence = InMemorySessionPersistence()
        let store = makeStore(persistence: persistence, stub: stub, root: root, defaults: defaults)
        try await store.signIn(serverAddress: server.absoluteString, username: "viewer", password: "pass")
        let active = try #require(store.currentSession)
        let first = try #require(store.downloads)
        let data = Data("teardown-video".utf8)
        let item = try preparedItem(bytes: data.count)
        let copy = try await commit(bytes: data, item: item, into: first.directory)
        await seedResume(
            downloadID: item.id,
            itemID: item.mediaItemId,
            position: 40,
            duration: 100,
            in: first.directory
        )
        var teardownSawInvalidated = false
        var teardownSessionID: UUID?
        store.onSessionTeardown = { outgoing in
            teardownSawInvalidated = first.isInvalidated
            teardownSessionID = outgoing.id
            return Task {}
        }

        store.signOut()

        #expect(store.currentSession == nil)
        #expect(store.downloads == nil)
        #expect(store.notice == nil)
        #expect(persistence.load() == nil)
        #expect(first.isInvalidated)
        #expect(teardownSawInvalidated)
        #expect(teardownSessionID == active.id)
        #expect(FileManager.default.fileExists(atPath: copy.url.path))
        #expect(FileManager.default.fileExists(atPath: resumeURL(for: copy).path))
        #expect(defaults.string(forKey: pendingKey(serverURL: server, userID: "u1", root: root)) == nil)
    }

    @Test("Sign-out revokes the store and fences a non-cooperative late completion while keeping completed copies")
    func signOutFencesLateCompletion() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let existingData = Data("existing-video".utf8)
        let existingItem = try preparedItem(bytes: existingData.count)
        let repository = OfflineRepository(directory: root, userID: "u1")
        let staged = URL.temporaryDirectory.appendingPathComponent("retention-existing-\(UUID().uuidString)")
        try existingData.write(to: staged)
        let existingCopy = try await repository.commit(staged, item: existingItem)
        await seedResume(
            downloadID: existingItem.id,
            itemID: existingItem.mediaItemId,
            position: 40,
            duration: 100,
            in: root
        )
        let lateItem = try preparedItem(
            id: "d-late",
            mediaItemId: "m-late",
            title: "Late",
            bytes: 9,
            createdAt: 1_700_000_100
        )
        let started = AsyncStream.makeStream(of: String.self)
        let resume = AsyncStream.makeStream(of: Void.self)
        let release = Task {
            for await _ in resume.stream { break }
        }
        let store = DownloadsStore(directory: root, userID: "u1", transfer: { _, item, destination, _ in
            try Data("late-data".utf8).write(to: destination)
            started.continuation.yield(item.id)
            await release.value
            #expect(Task.isCancelled)
        })
        await store.restoreLocalCopies()
        #expect(store.localURL(for: existingItem.mediaItemId, downloadID: existingItem.id) != nil)
        #expect(store.localResume(for: existingItem.id, itemID: existingItem.mediaItemId)?.positionSeconds == 40)
        let client = MarinerClient(baseURL: try Self.baseURL())
        let work = Task { await store.save(lateItem, client: client) }
        for await id in started.stream {
            #expect(id == lateItem.id)
            break
        }
        #expect(store.downloadingIds == [lateItem.id])

        store.invalidate()
        #expect(store.isInvalidated)
        #expect(store.downloadingIds.isEmpty)
        resume.continuation.yield()
        await work.value
        #expect(!(await store.saveLocalResume(
            downloadID: lateItem.id,
            itemID: lateItem.mediaItemId,
            position: 40,
            duration: 100
        )))
        #expect(store.localURL(for: lateItem.mediaItemId, downloadID: lateItem.id) == nil)
        #expect(FileManager.default.fileExists(atPath: existingCopy.url.path))
        #expect(FileManager.default.fileExists(atPath: resumeURL(for: existingCopy).path))
        let reopened = DownloadsStore(directory: root, userID: "u1")
        await reopened.restoreLocalCopies()
        #expect(reopened.items.map(\.id) == [existingItem.id])
        #expect(reopened.localResume(for: existingItem.id, itemID: existingItem.mediaItemId)?.positionSeconds == 40)
        let lateRecord = root.appendingPathComponent(OfflineDownloads.storageName(lateItem.mediaItemId))
        #expect(!FileManager.default.fileExists(atPath: lateRecord.path))
    }
}
