import Foundation
import Testing
@testable import MarinerKit

@Suite("Download models")
struct DownloadsTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("decodes download records with progress and status helpers")
    func decodesDownloadItem() throws {
        let json = """
        [{
          "id":"d1","user_id":"u1","media_item_id":"m1","title":"Arrival","status":"preparing",
          "tier_name":"720p","container":"mp4","video_codec":"h264","audio_codec":"aac",
          "estimated_bytes":1048576,"created_at":1700000000,
          "progress":{"done":50,"unit":"percent","percent":50.0,"rate":2.5,"total":100}
        },{
          "id":"d2","user_id":"u1","media_item_id":"m2","title":"Dune","status":"ready",
          "tier_name":"1080p","container":".mkv","video_codec":"hevc","audio_codec":"aac",
          "estimated_bytes":2097152,"file_size":3000000,"created_at":1700000100
        }]
        """
        let items = try decoder.decode([DownloadItem].self, from: Data(json.utf8))
        #expect(items.count == 2)
        #expect(items[0].isActive)
        #expect(items[0].progress?.percent == 50)
        #expect(items[0].fileExtension == "mp4")
        #expect(!items[1].isActive)
        #expect(items[1].isReady)
        #expect(items[1].fileExtension == "mkv")
        #expect(items[1].createdDate == Date(timeIntervalSince1970: 1_700_000_100))
        #expect(items[0].hdr == nil)
        #expect(items[0].deliveredMode == nil)
    }

    @Test("decodes server 0.4.0 HDR download fields and keeps older payloads additive")
    func decodesHDRDownloadFields() throws {
        let json = """
        {
          "id":"d1","user_id":"u1","media_item_id":"m1","title":"Arrival","status":"ready",
          "tier_name":"1080p","container":"mp4","video_codec":"hevc","audio_codec":"aac",
          "hdr":true,"delivered_mode":"hdr10","estimated_bytes":1048576,"created_at":1700000000
        }
        """
        let item = try decoder.decode(DownloadItem.self, from: Data(json.utf8))
        #expect(item.hdr == true)
        #expect(item.deliveredMode == "hdr10")

        let options = try decoder.decode(DownloadOptions.self, from: Data("""
        {"tiers":[],"codecs":[],"original":null,"hdr_available":true}
        """.utf8))
        #expect(options.supportsHDR)
    }

    @Test("decodes download options with tiers, codecs and original")
    func decodesDownloadOptions() throws {
        let json = """
        {
          "tiers":[{"name":"720p","width":1280,"height":720,"video_bitrate_kbps":2500}],
          "codecs":[{"video_codec":"h264","container":"mp4","label":"H.264","hardware":true}],
          "original":{"filename":"arrival.mkv","size_bytes":4000000000,"content_type":"video/x-matroska",
            "audio_codec":"dts","container":"mkv","duration_seconds":6960,"video_codec":"hevc"}
        }
        """
        let options = try decoder.decode(DownloadOptions.self, from: Data(json.utf8))
        #expect(options.tiers.count == 1)
        #expect(options.tiers[0].resolutionLabel == "1280x720")
        #expect(options.tiers[0].videoBitrateKbps == 2500)
        #expect(options.codecs[0].hardware)
        #expect(options.original?.filename == "arrival.mkv")
        #expect(options.original?.videoCodec == "hevc")
        #expect(!options.supportsHDR)
    }

    @Test("offline layout maps items to safe folders and rejects traversal")
    func offlineLayout() {
        #expect(OfflineDownloads.folderName(for: "abc/def:1") == "abc_def_1")
        #expect(OfflineDownloads.folderName(for: "") == "item")
        #expect(OfflineDownloads.folderName(for: "..") == "item")
        #expect(OfflineDownloads.folderName(for: ".") == "item")
        #expect(OfflineDownloads.folderName(for: "../../etc/passwd") == "_.._etc_passwd")
        #expect(!OfflineDownloads.folderName(for: "a\\b").contains("\\"))
    }

    @Test("account directories isolate server and user and exclude backup")
    func accountDirectoryIsolation() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("mariner-offline-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let serverA = URL(string: "https://media.example.com")!
        let serverB = URL(string: "https://other.example.com")!
        let aUser1 = OfflineDownloads.accountDirectory(serverURL: serverA, userID: "u1", in: base)
        let aUser2 = OfflineDownloads.accountDirectory(serverURL: serverA, userID: "u2", in: base)
        let bUser1 = OfflineDownloads.accountDirectory(serverURL: serverB, userID: "u1", in: base)
        #expect(aUser1 != aUser2)
        #expect(aUser1 != bUser1)
        #expect(aUser1.path.hasPrefix(base.path))
        let values = try aUser1.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        let itemDir = OfflineDownloads.itemDirectory(for: "../escape", in: aUser1)
        #expect(itemDir.path.hasPrefix(aUser1.path))
        #expect(!itemDir.path.contains(".."))
    }

    @Test("account and item keys stay exact and collision resistant for lossy identities")
    func accountKeyCollisionResistance() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("mariner-keys-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let servers = [
            try #require(URL(string: "https://media.example.test")),
            try #require(URL(string: "https://media.example.test:443")),
            try #require(URL(string: "https://MEDIA.example.test")),
            try #require(URL(string: "https://media.example.test/mount")),
            try #require(URL(string: "https://media.example.test/mount/")),
            try #require(URL(string: "http://media.example.test"))
        ]
        let users = [
            "u1", "U1", "u_1", "u/1", "a-b", "a_b", "..", "",
            String(repeating: "x", count: 300), "e\u{0301}", "\u{00e9}"
        ]
        var keys = Set<String>()
        for server in servers {
            for user in users {
                let path = OfflineDownloads.accountPath(serverURL: server, userID: user, in: base)
                let name = path.lastPathComponent
                #expect(name == "v2-\(OfflineDownloads.digest(server.absoluteString))-\(OfflineDownloads.digest(user))")
                #expect(name.utf8.count <= 255)
                #expect(!name.contains("/"))
                #expect(path.deletingLastPathComponent().standardizedFileURL.path == base.standardizedFileURL.path)
                #expect(keys.insert(name.lowercased()).inserted)
                #expect(OfflineDownloads.accountPath(serverURL: server, userID: user, in: base).path == path.path)
            }
        }
        let server = servers[0]
        #expect(OfflineDownloads.legacyPath(serverURL: server, userID: "u_1", in: base) == nil)
        #expect(OfflineDownloads.legacyPath(serverURL: server, userID: "..", in: base) == nil)
        #expect(OfflineDownloads.legacyPath(serverURL: server, userID: "item", in: base) == nil)
        let itemIDs = ["a/b", "a_b", "a:b", "a b", "A_B", "a-b", "..", ""]
        let itemNames = itemIDs.map { OfflineDownloads.storageName($0) }
        #expect(Set(itemNames.map { $0.lowercased() }).count == itemIDs.count)
    }
}

@Suite("Offline lifecycle")
@MainActor
struct OfflineLifecycleTests {
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    @Test("retry and cancellation keep other download actions in server order")
    func stableDownloadActions() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        @Sendable func record(_ id: String, _ status: String) -> String {
            """
            {"id":"\(id)","user_id":"u1","media_item_id":"m\(id)","title":"Film \(id)",
             "status":"\(status)","tier_name":"720p","container":"mp4","video_codec":"h264",
             "audio_codec":"aac","estimated_bytes":100,"created_at":100}
            """
        }
        let stub = StubSession { request in
            switch request.url?.lastPathComponent {
            case "retry": return .init(json: record("second", "preparing"))
            case "cancel": return .init(json: record("second", "cancelled"))
            default: return .init(json: "[\(record("first", "failed")),\(record("second", "failed"))]")
            }
        }
        defer { stub.invalidate() }
        let client = try viewerTestClient(stub)
        let store = DownloadsStore(directory: root, userID: "u1")
        await store.load(client: client)
        let failed = try #require(store.items.last)
        await store.retry(failed, client: client)
        #expect(store.items.map(\.id) == ["first", "second"])
        let active = try #require(store.items.last)
        #expect(active.isActive)
        await store.cancel(active, client: client)
        #expect(store.items.map(\.id) == ["first", "second"])
        #expect(store.items.last?.status == "cancelled")
    }

    private func ready(
        container: String = "mp4", media: String = "m1", id: String = "d1",
        title: String = "Arrival", bytes: Int = 5, createdAt: Int = 1_700_000_000
    ) throws -> DownloadItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
        {"id":"\(id)","user_id":"u1","media_item_id":"\(media)","title":"\(title)","status":"ready",
         "tier_name":"720p","container":"\(container)","video_codec":"h264","audio_codec":"aac",
         "estimated_bytes":\(bytes),"file_size":\(bytes),"created_at":\(createdAt)}
        """
        return try decoder.decode(DownloadItem.self, from: Data(json.utf8))
    }

    private struct DiskRecord: Codable {
        let item: DownloadItem
        let bytes: Int
    }

    private struct TransactionPlan: Codable {
        let destination: String
        let record: String
        let title: String
        let replacedMedia: [String]?
    }

    private func recordName(_ item: DownloadItem) -> String {
        URL(fileURLWithPath: OfflineRepository.fileName(item)).deletingPathExtension()
            .appendingPathExtension("json").lastPathComponent
    }

    private func preparedTransaction(
        in folder: URL, item: DownloadItem, content: String,
        replacedMedia: [String]? = nil
    ) throws -> URL {
        let transaction = folder.appendingPathComponent(".txn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: transaction, withIntermediateDirectories: true)
        let destination = OfflineRepository.fileName(item)
        let plan = TransactionPlan(
            destination: destination, record: recordName(item), title: "title.txt",
            replacedMedia: replacedMedia
        )
        try JSONEncoder().encode(plan).write(to: transaction.appendingPathComponent("manifest.json"))
        let media = Data(content.utf8)
        try media.write(to: transaction.appendingPathComponent("new-media"))
        try JSONEncoder().encode(DiskRecord(item: item, bytes: media.count))
            .write(to: transaction.appendingPathComponent("new-record"))
        try Data(item.title.utf8).write(to: transaction.appendingPathComponent("new-title"))
        try Data().write(to: transaction.appendingPathComponent("prepared"))
        return transaction
    }

    private func folderEntries(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func staged(_ text: String = "video") throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test("explicit local clear fences a non-cooperative completion and revokes the old store")
    func delayedTransfer() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try ready()
        let other = try ready(media: "m2", id: "d2")
        let started = AsyncStream.makeStream(of: String.self)
        let resume = AsyncStream.makeStream(of: Void.self)
        let release = Task {
            for await _ in resume.stream { break }
        }
        let store = DownloadsStore(directory: root, userID: "u1", transfer: { _, item, destination, _ in
            try Data("video".utf8).write(to: destination)
            started.continuation.yield(item.id)
            await release.value
            #expect(Task.isCancelled)
        })
        let client = MarinerClient(baseURL: try #require(URL(string: "https://example.test")))
        await store.restoreLocalCopies()
        try #require(store.errorMessage == nil)
        let work = Task { await store.save(item, client: client) }
        let second = Task { await store.save(other, client: client) }
        var running = Set<String>()
        for await id in started.stream {
            running.insert(id)
            if running.count == 2 { break }
        }
        #expect(store.downloadingIds == ["d1", "d2"])
        let purge = store.clearLocalCopies()
        #expect(store.downloadingIds.isEmpty)
        #expect(store.isInvalidated)
        #expect(await purge.value)
        resume.continuation.yield()
        await work.value
        await second.value
        await store.restoreLocalCopies()
        #expect(store.items.isEmpty)
        #expect(store.localFiles.isEmpty)
        #expect(store.errorMessage == nil)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test("local-only launch restores verified metadata and survives an empty server list")
    func coldLaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root)
        let item = try ready()
        let copy = try await repository.commit(staged(), item: item)
        let store = DownloadsStore(directory: root)
        await store.restoreLocalCopies()
        #expect(store.items == [item])
        let restored = try #require(store.localURL(for: item.mediaItemId))
        #expect(restored.resolvingSymlinksInPath().path == copy.url.resolvingSymlinksInPath().path)
        #expect(try Data(contentsOf: restored) == Data("video".utf8))
        #expect(store.localTitle(for: item.mediaItemId) == "Arrival")
        #expect(try copy.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let stub = StubSession { _ in .init(json: "[]") }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: try #require(URL(string: "https://example.test")), session: stub.session)
        await store.load(client: client)
        #expect(store.items == [item])
        await store.delete(item, client: client)
        #expect(store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: copy.url.path))
    }

    @Test("old account, title and media are available without contacting the server")
    func migration() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try #require(URL(string: "https://example.test"))
        let old = root.appendingPathComponent("s-aHR0cHM6Ly9leGFtcGxlLnRlc3Q/u1", isDirectory: true)
        let folder = old.appendingPathComponent("m1", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("Arrival".utf8).write(to: folder.appendingPathComponent("title.txt"))
        try Data("video".utf8).write(to: folder.appendingPathComponent("d1.mp4"))
        let other = DownloadsStore(serverURL: server, userID: "U1", base: root)
        await other.restoreLocalCopies()
        #expect(other.items.isEmpty)
        let store = DownloadsStore(serverURL: server, userID: "u1", base: root)
        await store.restoreLocalCopies()
        #expect(store.items.map(\.title) == ["Arrival"])
        #expect(store.localURL(for: "m1")?.lastPathComponent == "d1.mp4")
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(await store.clearLocalCopies().value)
        let new = DownloadsStore(serverURL: server, userID: "u1", base: root)
        await new.restoreLocalCopies()
        #expect(new.items.isEmpty)
    }

    @Test("lossy IDs cannot alias and a forged container cannot escape the account")
    func safeLayout() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try #require(URL(string: "https://example.test"))
        let users = ["a/b", "a_b", "A_B", "..", "", String(repeating: "a", count: 300)]
        let paths = users.map { OfflineDownloads.accountPath(serverURL: server, userID: $0, in: root) }
        #expect(Set(paths.map { $0.path.lowercased() }).count == users.count)
        let repository = OfflineRepository(directory: root)
        let item = try ready(container: "../outside/evil.json", media: "../m1", id: "../../d1")
        let copy = try await repository.commit(staged(), item: item)
        #expect(copy.url.pathExtension == "mp4")
        #expect(copy.url.deletingLastPathComponent().deletingLastPathComponent().path == root.path)
        #expect(try await repository.restore().map(\.item) == [item])
    }

    @Test("failed validation preserves a valid copy; recovery drops partials and damaged media")
    func recovery() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root)
        let item = try ready()
        let copy = try await repository.commit(staged(), item: item)
        let invalid = try staged("bad")
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await repository.commit(invalid, item: item)
        }
        #expect(!FileManager.default.fileExists(atPath: invalid.path))
        #expect(try Data(contentsOf: copy.url) == Data("video".utf8))
        let partial = copy.url.deletingLastPathComponent()
            .appendingPathComponent(".stage-\(UUID().uuidString)")
        try Data("partial".utf8).write(to: partial)
        try Data("bad".utf8).write(to: copy.url)
        #expect(try await repository.restore().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    @Test("symlinked item folders are never followed when restoring or committing")
    func linkedFolder() async throws {
        let manager = FileManager.default
        let account = root.appendingPathComponent("account", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: account, withIntermediateDirectories: true)
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: outside.appendingPathComponent("d1.mp4"))
        try manager.createSymbolicLink(at: account.appendingPathComponent("m1"), withDestinationURL: outside)
        let repository = OfflineRepository(directory: account)
        #expect(try await repository.restore().isEmpty)
        let file = try staged()
        let item = try ready()
        await #expect(throws: (any Error).self) {
            _ = try await repository.commit(file, item: item)
        }
        #expect(await repository.purge())
        #expect(try manager.contentsOfDirectory(atPath: outside.path) == ["d1.mp4"])
    }

    @Test("next launch discards interrupted purge remnants and never publishes them")
    func interruptedPurge() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let account = root.appendingPathComponent("account", isDirectory: true)
        let trash = root.appendingPathComponent(".purge-account", isDirectory: true)
        let repository = OfflineRepository(directory: account)
        _ = try await repository.commit(staged(), item: ready())
        try FileManager.default.moveItem(at: account, to: trash)
        let store = DownloadsStore(directory: account)
        await store.restoreLocalCopies()
        #expect(store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: trash.path))
    }

    @Test("replacing the same indexed copy keeps only new media and restores it after reopen")
    func sameIDReplacement() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let new = try ready(title: "New", bytes: 9)
        let newCopy = try await repository.commit(staged("new-video"), item: new)
        #expect(newCopy.url == oldCopy.url)
        let folder = newCopy.url.deletingLastPathComponent()
        let names = try folderEntries(folder)
        #expect(names == ["copy_\(OfflineDownloads.digest(new.id)).json",
                          "copy_\(OfflineDownloads.digest(new.id)).mp4", "title.txt"])
        #expect(try Data(contentsOf: newCopy.url) == Data("new-video".utf8))
        #expect(try String(contentsOf: folder.appendingPathComponent("title.txt"), encoding: .utf8) == "New")
        let values = try newCopy.url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let restored = try await reopened.restore()
        #expect(restored.map(\.item) == [new])
        #expect(try Data(contentsOf: try #require(restored.first).url) == Data("new-video".utf8))
    }

    @Test("a new download id for the same media keeps existing renditions and unowned files")
    func multipleRenditions() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let folder = oldCopy.url.deletingLastPathComponent()
        try Data("notes".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("stray.json"))
        try Data("keep".utf8).write(to: folder.appendingPathComponent("copy_unowned.mp4"))
        let new = try ready(media: "m1", id: "d2", title: "New", bytes: 9, createdAt: 1_700_000_100)
        let newCopy = try await repository.commit(staged("new-video"), item: new)
        let names = try folderEntries(folder)
        #expect(names == ([
            oldCopy.url.lastPathComponent, recordName(old),
            newCopy.url.lastPathComponent, recordName(new),
            "copy_unowned.mp4", "notes.txt", "stray.json", "title.txt"
        ]).sorted())
        #expect(try Data(contentsOf: oldCopy.url) == Data("old!!".utf8))
        #expect(try Data(contentsOf: newCopy.url) == Data("new-video".utf8))
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let restored = try await reopened.restore()
        #expect(restored.map(\.item) == [new, old])
    }

    @Test("same-id replacement with a new container removes the old extension")
    func containerChange() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(container: "mp4", title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let new = try ready(container: "mkv", title: "New", bytes: 9)
        let newCopy = try await repository.commit(staged("new-video"), item: new)
        let folder = newCopy.url.deletingLastPathComponent()
        #expect(newCopy.url.lastPathComponent == "copy_\(OfflineDownloads.digest(new.id)).mkv")
        #expect(try folderEntries(folder) == [
            "copy_\(OfflineDownloads.digest(new.id)).json",
            "copy_\(OfflineDownloads.digest(new.id)).mkv", "title.txt"
        ])
        #expect(!FileManager.default.fileExists(atPath: oldCopy.url.path))
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let restored = try await reopened.restore()
        #expect(restored.map(\.item) == [new])
        #expect(try Data(contentsOf: try #require(restored.first).url) == Data("new-video".utf8))
    }

    @Test("store keeps separate local copies for multiple download ids of the same media")
    func storeMultipleRenditions() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try ready(media: "m1", id: "d1", title: "Old", bytes: 5, createdAt: 1_700_000_000)
        let new = try ready(media: "m1", id: "d2", title: "New", bytes: 9, createdAt: 1_700_000_100)
        let store = DownloadsStore(directory: root, userID: "u1", transfer: { _, item, destination, _ in
            try Data((item.id == "d1" ? "old!!" : "new-video").utf8).write(to: destination)
        })
        let client = MarinerClient(baseURL: try #require(URL(string: "https://example.test")))
        await store.restoreLocalCopies()
        await store.save(old, client: client)
        await store.save(new, client: client)
        #expect(store.items.map(\.id) == ["d2", "d1"])
        let oldLocal = try #require(store.localURL(for: "m1", downloadID: "d1"))
        let newLocal = try #require(store.localURL(for: "m1", downloadID: "d2"))
        #expect(try Data(contentsOf: oldLocal) == Data("old!!".utf8))
        #expect(try Data(contentsOf: newLocal) == Data("new-video".utf8))
        #expect(store.localURL(for: "m1")?.lastPathComponent == newLocal.lastPathComponent)
        let names = try folderEntries(root.appendingPathComponent("m1"))
        #expect(names == ([
            oldLocal.lastPathComponent, recordName(old),
            newLocal.lastPathComponent, recordName(new), "title.txt"
        ]).sorted())
    }

    @Test("failed same-id replacement preserves the previous indexed protected copy")
    func failedReplacementWrite() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let folder = oldCopy.url.deletingLastPathComponent()
        let title = folder.appendingPathComponent("title.txt")
        try FileManager.default.removeItem(at: title)
        try FileManager.default.createDirectory(at: title, withIntermediateDirectories: true)
        let new = try ready(title: "New", bytes: 9)
        let stagedNew = try staged("new-video")
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await repository.commit(stagedNew, item: new)
        }
        #expect(!FileManager.default.fileExists(atPath: stagedNew.path))
        #expect(try folderEntries(folder).allSatisfy { !$0.hasPrefix(".txn-") })
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let copies = try await reopened.restore()
        #expect(copies.map(\.item) == [old])
        #expect(try Data(contentsOf: try #require(copies.first).url) == Data("old!!".utf8))
        #expect(FileManager.default.fileExists(atPath: title.path))
    }

    @Test("cancelled replacement leaves the previous copy playable after reopen")
    func cancelledReplacement() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let new = try ready(title: "New", bytes: 9)
        let stagedNew = try staged("new-video")
        let task = Task { try await repository.commit(stagedNew, item: new) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: stagedNew.path))
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let copies = try await reopened.restore()
        #expect(copies.map(\.item) == [old])
        #expect(try Data(contentsOf: oldCopy.url) == Data("old!!".utf8))
        #expect(try folderEntries(oldCopy.url.deletingLastPathComponent())
            .allSatisfy { !$0.hasPrefix(".txn-") })
    }

    @Test("every uncommitted replacement boundary rolls back to the previous copy on reopen")
    func interruptionBoundaries() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try ready(title: "Old", bytes: 5)
        let new = try ready(title: "New", bytes: 9)
        let destination = OfflineRepository.fileName(old)
        let record = recordName(old)
        let names = [destination, record, "title.txt"]
        let stagedNames = ["new-media", "new-record", "new-title"]
        for boundary in 0..<5 {
            let directory = root.appendingPathComponent("boundary-\(boundary)", isDirectory: true)
            let repository = OfflineRepository(directory: directory, userID: "u1")
            let oldCopy = try await repository.commit(staged("old!!"), item: old)
            let folder = oldCopy.url.deletingLastPathComponent()
            let transaction = try preparedTransaction(in: folder, item: new, content: "new-video")
            if boundary >= 1 {
                for name in names {
                    try FileManager.default.moveItem(
                        at: folder.appendingPathComponent(name),
                        to: transaction.appendingPathComponent("backup-" + name)
                    )
                }
            }
            if boundary >= 2 {
                try FileManager.default.moveItem(
                    at: transaction.appendingPathComponent(stagedNames[0]),
                    to: folder.appendingPathComponent(names[0])
                )
            }
            if boundary >= 3 {
                try FileManager.default.moveItem(
                    at: transaction.appendingPathComponent(stagedNames[1]),
                    to: folder.appendingPathComponent(names[1])
                )
            }
            if boundary >= 4 {
                try FileManager.default.moveItem(
                    at: transaction.appendingPathComponent(stagedNames[2]),
                    to: folder.appendingPathComponent(names[2])
                )
            }
            let reopened = OfflineRepository(directory: directory, userID: "u1")
            let copies = try await reopened.restore()
            #expect(copies.map(\.item) == [old], "boundary \(boundary)")
            #expect(try Data(contentsOf: try #require(copies.first).url) == Data("old!!".utf8))
            #expect(try String(contentsOf: folder.appendingPathComponent("title.txt"), encoding: .utf8)
                == "Old")
            #expect(try folderEntries(folder).allSatisfy { !$0.hasPrefix(".txn-") },
                    "boundary \(boundary)")
        }
    }

    @Test("an interrupted rollback is idempotent and preserves restored artifacts")
    func interruptedRollback() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let folder = oldCopy.url.deletingLastPathComponent()
        let new = try ready(title: "New", bytes: 9)
        let transaction = try preparedTransaction(in: folder, item: new, content: "new-video")
        let destination = OfflineRepository.fileName(old)
        let record = recordName(old)
        let names = [destination, record, "title.txt"]
        for name in names {
            try FileManager.default.moveItem(
                at: folder.appendingPathComponent(name),
                to: transaction.appendingPathComponent("backup-" + name)
            )
        }
        let stagedNames = ["new-media", "new-record", "new-title"]
        for (index, name) in names.enumerated() {
            try FileManager.default.moveItem(
                at: transaction.appendingPathComponent(stagedNames[index]),
                to: folder.appendingPathComponent(name)
            )
        }
        // Destination restore completed, record restore only marked, title
        // restore completed: a repeated recovery must still converge on old.
        for name in [destination, "title.txt"] {
            try Data().write(to: transaction.appendingPathComponent("restore-" + name))
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            try FileManager.default.moveItem(
                at: transaction.appendingPathComponent("backup-" + name),
                to: folder.appendingPathComponent(name)
            )
        }
        try Data().write(to: transaction.appendingPathComponent("restore-" + record))
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let copies = try await reopened.restore()
        #expect(copies.map(\.item) == [old])
        #expect(try Data(contentsOf: try #require(copies.first).url) == Data("old!!".utf8))
        #expect(try String(contentsOf: folder.appendingPathComponent("title.txt"), encoding: .utf8)
            == "Old")
        #expect(try folderEntries(folder).allSatisfy { !$0.hasPrefix(".txn-") })
    }

    @Test("interrupted same-id container change restores the old extension and removes new media")
    func containerChangeInterruption() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(container: "mp4", title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let folder = oldCopy.url.deletingLastPathComponent()
        let new = try ready(container: "mkv", title: "New", bytes: 9)
        let oldName = oldCopy.url.lastPathComponent
        let transaction = try preparedTransaction(
            in: folder, item: new, content: "new-video", replacedMedia: [oldName]
        )
        let record = recordName(old)
        for name in [oldName, record, "title.txt"] {
            try FileManager.default.moveItem(
                at: folder.appendingPathComponent(name),
                to: transaction.appendingPathComponent("backup-" + name)
            )
        }
        try FileManager.default.moveItem(
            at: transaction.appendingPathComponent("new-media"),
            to: folder.appendingPathComponent(OfflineRepository.fileName(new))
        )
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let copies = try await reopened.restore()
        #expect(copies.map(\.item) == [old])
        #expect(try Data(contentsOf: try #require(copies.first).url) == Data("old!!".utf8))
        #expect(FileManager.default.fileExists(atPath: oldCopy.url.path))
        #expect(!FileManager.default.fileExists(
            atPath: folder.appendingPathComponent(OfflineRepository.fileName(new)).path
        ))
        #expect(try String(contentsOf: folder.appendingPathComponent("title.txt"), encoding: .utf8)
            == "Old")
        #expect(try folderEntries(folder).allSatisfy { !$0.hasPrefix(".txn-") })
    }

    @Test("malformed manifest with backups is unresolved and blocks further publishing")
    func malformedRecovery() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let folder = oldCopy.url.deletingLastPathComponent()
        let new = try ready(title: "New", bytes: 9)
        let transaction = try preparedTransaction(in: folder, item: new, content: "new-video")
        let names = [OfflineRepository.fileName(old), recordName(old), "title.txt"]
        for name in names {
            try FileManager.default.moveItem(
                at: folder.appendingPathComponent(name),
                to: transaction.appendingPathComponent("backup-" + name)
            )
        }
        try Data("not-json".utf8).write(to: transaction.appendingPathComponent("manifest.json"))
        let reopened = OfflineRepository(directory: root, userID: "u1")
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await reopened.restore()
        }
        #expect(FileManager.default.fileExists(
            atPath: transaction.appendingPathComponent("backup-\(names[0])").path
        ))
        #expect(try Data(contentsOf: transaction.appendingPathComponent("backup-\(names[0])"))
            == Data("old!!".utf8))
        let stagedNew = try staged("other-video")
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await reopened.commit(stagedNew, item: new)
        }
        #expect(!FileManager.default.fileExists(atPath: stagedNew.path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(names[0]).path))
        #expect(FileManager.default.fileExists(atPath: transaction.path))
        #expect(try Data(contentsOf: transaction.appendingPathComponent("backup-\(names[0])"))
            == Data("old!!".utf8))
    }

    @Test("symlinked backups and existing symlink targets are never published or followed")
    func symlinkSafety() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let folder = oldCopy.url.deletingLastPathComponent()
        let outside = root.appendingPathComponent("outside.mp4")
        try Data("outside".utf8).write(to: outside)
        let new = try ready(title: "New", bytes: 9)
        let transaction = try preparedTransaction(in: folder, item: new, content: "new-video")
        let destination = OfflineRepository.fileName(old)
        let record = recordName(old)
        try manager.moveItem(
            at: folder.appendingPathComponent(destination),
            to: transaction.appendingPathComponent("backup-" + destination)
        )
        try manager.removeItem(at: transaction.appendingPathComponent("backup-" + destination))
        try manager.createSymbolicLink(
            at: transaction.appendingPathComponent("backup-" + destination),
            withDestinationURL: outside
        )
        for name in [record, "title.txt"] {
            try manager.moveItem(
                at: folder.appendingPathComponent(name),
                to: transaction.appendingPathComponent("backup-" + name)
            )
        }
        let reopened = OfflineRepository(directory: root, userID: "u1")
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await reopened.restore()
        }
        #expect(try Data(contentsOf: outside) == Data("outside".utf8))
        #expect(!manager.fileExists(atPath: folder.appendingPathComponent(destination).path))
        #expect(manager.fileExists(atPath: transaction.path))

        let item = try ready(media: "m2", id: "d2", title: "Blocked", bytes: 5)
        let itemFolder = root.appendingPathComponent("m2", isDirectory: true)
        try manager.createDirectory(at: itemFolder, withIntermediateDirectories: true)
        let target = itemFolder.appendingPathComponent(OfflineRepository.fileName(item))
        try manager.createSymbolicLink(at: target, withDestinationURL: outside)
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await OfflineRepository(directory: root, userID: "u1")
                .commit(staged("video"), item: item)
        }
        #expect(try Data(contentsOf: outside) == Data("outside".utf8))
        #expect(manager.fileExists(atPath: target.path))
    }

    @Test("committed replacement keeps new media and finishes cleanup after reopen", arguments: [false, true])
    func committedRecovery(interruptedCleanup: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let folder = oldCopy.url.deletingLastPathComponent()
        let new = try ready(title: "New", bytes: 9)
        let transaction = try preparedTransaction(in: folder, item: new, content: "new-video")
        let destination = OfflineRepository.fileName(new)
        let record = recordName(new)
        let names = [destination, record, "title.txt"]
        for name in names {
            try FileManager.default.moveItem(
                at: folder.appendingPathComponent(name),
                to: transaction.appendingPathComponent("backup-" + name)
            )
        }
        let stagedNames = ["new-media", "new-record", "new-title"]
        for (index, name) in names.enumerated() {
            try FileManager.default.moveItem(
                at: transaction.appendingPathComponent(stagedNames[index]),
                to: folder.appendingPathComponent(name)
            )
        }
        try Data().write(to: transaction.appendingPathComponent("committed"))
        let reopened = OfflineRepository(directory: root, userID: "u1")
        if interruptedCleanup {
            try FileManager.default.removeItem(at: transaction.appendingPathComponent("backup-" + destination))
            let index = folder.appendingPathComponent(record)
            let saved = try Data(contentsOf: index)
            try Data("unreadable".utf8).write(to: index)
            await #expect(throws: MarinerError.invalidResponse) {
                _ = try await reopened.restore()
            }
            #expect(try Data(contentsOf: folder.appendingPathComponent(destination)) == Data("new-video".utf8))
            #expect(FileManager.default.fileExists(atPath: transaction.appendingPathComponent("backup-" + record).path))
            try saved.write(to: index)
        }
        let copies = try await reopened.restore()
        #expect(copies.map(\.item) == [new])
        #expect(try Data(contentsOf: try #require(copies.first).url) == Data("new-video".utf8))
        #expect(try String(contentsOf: folder.appendingPathComponent("title.txt"), encoding: .utf8)
            == "New")
        #expect(try folderEntries(folder) == [
            "copy_\(OfflineDownloads.digest(new.id)).json",
            "copy_\(OfflineDownloads.digest(new.id)).mp4", "title.txt"
        ])
    }

    @Test("orphan recovery removes only regular owned stage UUIDs and keeps unknown files")
    func scopedOrphans() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = FileManager.default
        let repository = OfflineRepository(directory: root, userID: "u1")
        let item = try ready()
        let copy = try await repository.commit(staged(), item: item)
        let folder = copy.url.deletingLastPathComponent()
        let ownedStage = folder.appendingPathComponent(".stage-\(UUID().uuidString)")
        try Data("partial".utf8).write(to: ownedStage)
        let arbitraryStage = folder.appendingPathComponent(".stage-interrupted")
        try Data("partial".utf8).write(to: arbitraryStage)
        let directoryStage = folder.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: directoryStage, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside.bin")
        try Data("outside".utf8).write(to: outside)
        let symlinkStage = folder.appendingPathComponent(".stage-\(UUID().uuidString)")
        try manager.createSymbolicLink(at: symlinkStage, withDestinationURL: outside)
        let orphan = try ready(media: "m1", id: "d2")
        let orphanRecord = folder.appendingPathComponent(recordName(orphan))
        try JSONEncoder().encode(DiskRecord(item: orphan, bytes: 5)).write(to: orphanRecord)
        let stray = folder.appendingPathComponent("stray.json")
        try Data("{\"note\":true}".utf8).write(to: stray)
        let unowned = folder.appendingPathComponent("copy_unowned.mp4")
        try Data("keep".utf8).write(to: unowned)
        let rootStage = root.appendingPathComponent(".stage-unowned")
        try Data("keep".utf8).write(to: rootStage)
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let copies = try await reopened.restore()
        #expect(copies.map(\.item) == [item])
        #expect(!manager.fileExists(atPath: ownedStage.path))
        #expect(manager.fileExists(atPath: arbitraryStage.path))
        #expect(manager.fileExists(atPath: directoryStage.path))
        #expect(manager.fileExists(atPath: symlinkStage.path))
        #expect(try Data(contentsOf: outside) == Data("outside".utf8))
        #expect(manager.fileExists(atPath: orphanRecord.path))
        #expect(manager.fileExists(atPath: stray.path))
        #expect(manager.fileExists(atPath: unowned.path))
        #expect(manager.fileExists(atPath: rootStage.path))
    }

    private func resumeURL(for downloadID: String, in folder: URL) -> URL {
        folder.appendingPathComponent(OfflineRepository.resumeFileName(for: downloadID))
    }

    @Test("offline resume is durable, protected and independent per saved download id")
    func offlineResumePerRendition() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try ready(media: "m1", id: "d1", title: "Old", bytes: 5, createdAt: 1_700_000_000)
        let new = try ready(media: "m1", id: "d2", title: "New", bytes: 9, createdAt: 1_700_000_100)
        let store = DownloadsStore(directory: root, userID: "u1", transfer: { _, item, destination, _ in
            try Data((item.id == "d1" ? "old!!" : "new-video").utf8).write(to: destination)
        })
        let client = MarinerClient(baseURL: try #require(URL(string: "https://example.test")))
        await store.restoreLocalCopies()
        await store.save(old, client: client)
        await store.save(new, client: client)
        #expect(store.localDownloadID(for: "m1", downloadID: "d1") == "d1")
        #expect(store.localDownloadID(for: "m1") == "d2")
        #expect(store.localTitle(for: "m1") == "New")
        #expect(store.localTitle(for: "m1", downloadID: "d1") == "Old")
        #expect(store.localTitle(for: "other", downloadID: "d1") == nil)
        #expect(store.localFiles["m1"] == store.localURL(for: "m1", downloadID: "d2"))
        #expect(await store.saveLocalResume(downloadID: "d1", itemID: "m1", position: 40, duration: 100))
        #expect(await store.saveLocalResume(downloadID: "d2", itemID: "m1", position: 70, duration: 100))
        #expect(store.localResume(for: "d1", itemID: "m1")?.positionSeconds == 40)
        #expect(store.localResume(for: "d2", itemID: "m1")?.positionSeconds == 70)
        #expect(store.localResume(for: "d1", itemID: "other") == nil)
        let folder = root.appendingPathComponent("m1")
        for id in ["d1", "d2"] {
            let file = resumeURL(for: id, in: folder)
            #expect(FileManager.default.fileExists(atPath: file.path))
            let values = try file.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(values.isExcludedFromBackup == true)
        }
        let reopened = OfflineRepository(directory: root, userID: "u1")
        let restored = try await reopened.restore()
        #expect(restored.count == 2)
        #expect(restored.first { $0.item.id == "d1" }?.resume?.positionSeconds == 40)
        #expect(restored.first { $0.item.id == "d2" }?.resume?.positionSeconds == 70)
        await store.delete(old, client: client)
        #expect(store.localResume(for: "d1", itemID: "m1") == nil)
        #expect(store.localResume(for: "d2", itemID: "m1")?.positionSeconds == 70)
        #expect(!FileManager.default.fileExists(atPath: resumeURL(for: "d1", in: folder).path))
        #expect(FileManager.default.fileExists(atPath: resumeURL(for: "d2", in: folder).path))
        await store.delete(new, client: client)
        #expect(store.localDownloadID(for: "m1") == nil)
        #expect(store.localFiles["m1"] == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("offline resume ignores missing and malformed entries and restores the copy")
    func offlineResumeMalformed() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let item = try ready()
        let copy = try await repository.commit(staged(), item: item)
        let folder = copy.url.deletingLastPathComponent()
        let neverSaved = OfflineRepository(directory: root, userID: "u1")
        let initial = try await neverSaved.restore()
        #expect(initial.map(\.item) == [item])
        #expect(initial.first?.resume == nil)
        let resume = resumeURL(for: item.id, in: folder)
        try Data("not-json".utf8).write(to: resume)
        let malformed = try await OfflineRepository(directory: root, userID: "u1").restore()
        #expect(malformed.map(\.item) == [item])
        #expect(malformed.first?.resume == nil)
        let wrongID = OfflineResumeRecord(
            downloadId: "other", mediaItemId: item.mediaItemId,
            positionSeconds: 40, durationSeconds: 100, completed: false, updatedAt: 1
        )
        try JSONEncoder().encode(wrongID).write(to: resume)
        let mismatched = try await OfflineRepository(directory: root, userID: "u1").restore()
        #expect(mismatched.map(\.item) == [item])
        #expect(mismatched.first?.resume == nil)
        let store = DownloadsStore(directory: root, userID: "u1")
        await store.restoreLocalCopies()
        #expect(store.localResume(for: item.id, itemID: item.mediaItemId) == nil)
        #expect(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: 40, duration: 100
        ))
        let reopened = try await OfflineRepository(directory: root, userID: "u1").restore()
        #expect(reopened.first?.resume?.positionSeconds == 40)
    }

    @Test("offline resume matches server floor and completion thresholds")
    func offlineResumeThresholds() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let item = try ready()
        _ = try await repository.commit(staged(), item: item)
        let store = DownloadsStore(directory: root, userID: "u1")
        await store.restoreLocalCopies()
        #expect(!(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: 4, duration: 100
        )))
        #expect(store.localResume(for: item.id, itemID: item.mediaItemId) == nil)
        #expect(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: 10, duration: 100
        ))
        #expect(store.localResume(for: item.id, itemID: item.mediaItemId)?.completed == false)
        #expect(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: 94, duration: 100
        ))
        #expect(store.localResume(for: item.id, itemID: item.mediaItemId)?.completed == false)
        #expect(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: 96, duration: 100
        ))
        #expect(store.localResume(for: item.id, itemID: item.mediaItemId)?.completed == true)
        #expect(!(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: 2, duration: 100
        )))
        #expect(store.localResume(for: item.id, itemID: item.mediaItemId)?.positionSeconds == 96)
        #expect(!(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: .nan, duration: 100
        )))
        #expect(!(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: 10, duration: 0
        )))
    }

    @Test("offline resume is rejected after explicit purge or repository close")
    func offlineResumeRetirement() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let item = try ready()
        let copy = try await repository.commit(staged(), item: item)
        let store = DownloadsStore(directory: root, userID: "u1")
        await store.restoreLocalCopies()
        #expect(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: 40, duration: 100
        ))
        let resume = resumeURL(for: item.id, in: copy.url.deletingLastPathComponent())
        #expect(await store.clearLocalCopies().value)
        #expect(!FileManager.default.fileExists(atPath: resume.path))
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(!(await store.saveLocalResume(
            downloadID: item.id, itemID: item.mediaItemId, position: 50, duration: 100
        )))
        #expect(store.localResume(for: item.id, itemID: item.mediaItemId) == nil)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        let closedRepo = OfflineRepository(directory: root, userID: "u1")
        let closedItem = try ready(media: "m2", id: "d2")
        let closedCopy = try await closedRepo.commit(staged(), item: closedItem)
        await closedRepo.close()
        let record = OfflineResumeRecord(
            downloadId: closedItem.id, mediaItemId: closedItem.mediaItemId,
            positionSeconds: 40, durationSeconds: 100, completed: false, updatedAt: 1
        )
        await #expect(throws: CancellationError.self) {
            try await closedRepo.saveResume(record, copy: closedCopy)
        }
        let closedResume = resumeURL(for: closedItem.id, in: closedCopy.url.deletingLastPathComponent())
        #expect(!FileManager.default.fileExists(atPath: closedResume.path))
        #expect(await closedRepo.purge())
        await #expect(throws: CancellationError.self) {
            try await closedRepo.saveResume(record, copy: closedCopy)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test("offline resume survives same-id replacement and interrupted transactions")
    func offlineResumeInterruptedReplacement() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        let folder = oldCopy.url.deletingLastPathComponent()
        let store = DownloadsStore(directory: root, userID: "u1")
        await store.restoreLocalCopies()
        #expect(await store.saveLocalResume(
            downloadID: old.id, itemID: old.mediaItemId, position: 40, duration: 100
        ))
        let new = try ready(title: "New", bytes: 9)
        _ = try await repository.commit(staged("new-video"), item: new)
        let afterReplace = try await OfflineRepository(directory: root, userID: "u1").restore()
        #expect(afterReplace.map(\.item) == [new])
        #expect(afterReplace.first?.resume?.positionSeconds == 40)
        let transaction = try preparedTransaction(in: folder, item: new, content: "newer-video")
        let names = [OfflineRepository.fileName(new), recordName(new), "title.txt"]
        for name in names {
            try FileManager.default.moveItem(
                at: folder.appendingPathComponent(name),
                to: transaction.appendingPathComponent("backup-" + name)
            )
        }
        try FileManager.default.moveItem(
            at: transaction.appendingPathComponent("new-media"),
            to: folder.appendingPathComponent(names[0])
        )
        let partial = folder.appendingPathComponent(".resume-\(UUID().uuidString)")
        try Data("partial".utf8).write(to: partial)
        let reopened = try await OfflineRepository(directory: root, userID: "u1").restore()
        #expect(reopened.map(\.item) == [new])
        #expect(reopened.first?.resume?.positionSeconds == 40)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        #expect(FileManager.default.fileExists(atPath: resumeURL(for: new.id, in: folder).path))
    }

    @Test("delete and resave of the same download id fences stale resume writers")
    func offlineResumeStaleWriter() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try ready(media: "m1", id: "d1", title: "Old", bytes: 5)
        let client = MarinerClient(baseURL: try #require(URL(string: "https://example.test")))
        let oldStore = DownloadsStore(directory: root, userID: "u1", transfer: { _, _, destination, _ in
            try Data("old!!".utf8).write(to: destination)
        })
        await oldStore.restoreLocalCopies()
        await oldStore.save(old, client: client)
        let oldCopy = try #require(oldStore.localPlaybackCopy(for: "m1", downloadID: "d1"))
        #expect(await oldStore.saveLocalResume(for: oldCopy, position: 40, duration: 100))
        await oldStore.delete(old, client: client)
        #expect(oldStore.localPlaybackCopy(for: "m1", downloadID: "d1") == nil)
        #expect(oldStore.localResume(for: oldCopy) == nil)

        let resaved = try ready(media: "m1", id: "d1", title: "Resaved", bytes: 9)
        let newStore = DownloadsStore(directory: root, userID: "u1", transfer: { _, _, destination, _ in
            try Data("new-video".utf8).write(to: destination)
        })
        await newStore.restoreLocalCopies()
        await newStore.save(resaved, client: client)
        let newCopy = try #require(newStore.localPlaybackCopy(for: "m1", downloadID: "d1"))
        #expect(newCopy.downloadID == oldCopy.downloadID)
        #expect(newCopy.url == oldCopy.url)
        #expect(newCopy.resume == nil)
        #expect(newCopy.generation != oldCopy.generation)
        #expect(!(await oldStore.saveLocalResume(for: oldCopy, position: 70, duration: 100)))
        #expect(!(await newStore.saveLocalResume(for: oldCopy, position: 70, duration: 100)))
        #expect(newStore.localResume(for: newCopy) == nil)
        #expect(await newStore.saveLocalResume(for: newCopy, position: 20, duration: 100))
        #expect(!(await newStore.saveLocalResume(for: oldCopy, position: 80, duration: 100)))
        #expect(newStore.localResume(for: newCopy)?.positionSeconds == 20)
        #expect(newStore.localResume(for: oldCopy) == nil)
        let reopened = try await OfflineRepository(directory: root, userID: "u1").restore()
        #expect(reopened.map(\.item) == [resaved])
        #expect(reopened.first?.resume?.positionSeconds == 20)
    }

    @Test("repository generation rejects stale resume writes and deletes after replacement")
    func repositoryStaleGeneration() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let old = try ready(media: "m1", id: "d1", title: "Old", bytes: 5)
        let oldCopy = try await repository.commit(staged("old!!"), item: old)
        _ = try await repository.delete(oldCopy)
        let replacement = try ready(media: "m1", id: "d1", title: "New", bytes: 9)
        let newCopy = try await repository.commit(staged("new-video"), item: replacement)
        #expect(newCopy.url == oldCopy.url)
        #expect(newCopy.generation != oldCopy.generation)
        let record = OfflineResumeRecord(
            downloadId: "d1", mediaItemId: "m1",
            positionSeconds: 60, durationSeconds: 100, completed: false, updatedAt: 1
        )
        await #expect(throws: StaleOfflineCopy.self) {
            try await repository.saveResume(record, copy: oldCopy)
        }
        await #expect(throws: StaleOfflineCopy.self) {
            try await repository.delete(oldCopy)
        }
        let restored = try await repository.restore()
        #expect(restored.map(\.item) == [replacement])
        #expect(restored.first?.resume == nil)
    }

    @Test("delete validates an existing resume destination before removing media")
    func deleteValidatesResumeDestination() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = OfflineRepository(directory: root, userID: "u1")
        let item = try ready()
        let copy = try await repository.commit(staged(), item: item)
        let folder = copy.url.deletingLastPathComponent()
        let record = copy.url.deletingPathExtension().appendingPathExtension("json")
        let resume = resumeURL(for: item.id, in: folder)
        try FileManager.default.createDirectory(at: resume, withIntermediateDirectories: true)
        await #expect(throws: MarinerError.invalidResponse) {
            try await repository.delete(copy)
        }
        #expect(FileManager.default.fileExists(atPath: copy.url.path))
        #expect(FileManager.default.fileExists(atPath: record.path))
        #expect(FileManager.default.fileExists(atPath: resume.path))
        try FileManager.default.removeItem(at: resume)
        try await repository.delete(copy)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("delete prefers a just-committed copy and removes stale same-id copies")
    func deleteTargetsAndStaleCleanup() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let oldItem = try ready(media: "m1", id: "d1", title: "Old", bytes: 5)
        let newItem = try ready(media: "m2", id: "d1", title: "New", bytes: 9)
        let oldURL = root.appendingPathComponent("m1/copy.mp4")
        let newURL = root.appendingPathComponent("m2/copy.mp4")
        let oldCopy = OfflineCopy(
            item: oldItem, url: oldURL, resume: nil, generation: UUID()
        )
        let newCopy = OfflineCopy(
            item: newItem, url: newURL, resume: nil, generation: UUID()
        )
        #expect(DownloadsStore.deletionTargets(existing: oldCopy, completed: newCopy)
            .map(\.generation) == [newCopy.generation, oldCopy.generation])
        #expect(DownloadsStore.deletionTargets(existing: nil, completed: newCopy)
            .map(\.generation) == [newCopy.generation])
        #expect(DownloadsStore.deletionTargets(existing: newCopy, completed: newCopy)
            .map(\.generation) == [newCopy.generation])
        #expect(DownloadsStore.deletionTargets(existing: oldCopy, completed: nil)
            .map(\.generation) == [oldCopy.generation])
        #expect(DownloadsStore.deletionTargets(existing: nil, completed: nil).isEmpty)
        let repository = OfflineRepository(directory: root, userID: "u1")
        let oldCommitted = try await repository.commit(staged("old!!"), item: oldItem)
        let newCommitted = try await repository.commit(staged("new-video"), item: newItem)
        try await repository.delete(newCommitted)
        try await repository.delete(oldCommitted)
        #expect(try await repository.restore().isEmpty)
    }

    @Test("offline resume stays isolated between accounts with the same item and download id")
    func offlineResumeAccountIsolation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try #require(URL(string: "https://example.test"))
        let u1 = DownloadsStore(
            directory: OfflineDownloads.accountPath(serverURL: server, userID: "u1", in: root),
            userID: "u1",
            transfer: { _, _, destination, _ in
                try Data("video".utf8).write(to: destination)
            }
        )
        let u2 = DownloadsStore(
            directory: OfflineDownloads.accountPath(serverURL: server, userID: "u2", in: root),
            userID: "u2",
            transfer: { _, _, destination, _ in
                try Data("video".utf8).write(to: destination)
            }
        )
        let client = MarinerClient(baseURL: server)
        let item1 = try ready(media: "m1", id: "d1", title: "One")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let item2 = try decoder.decode(DownloadItem.self, from: Data("""
        {"id":"d1","user_id":"u2","media_item_id":"m1","title":"Two","status":"ready",
         "tier_name":"720p","container":"mp4","video_codec":"h264","audio_codec":"aac",
         "estimated_bytes":5,"file_size":5,"created_at":1700000000}
        """.utf8))
        await u1.restoreLocalCopies()
        await u2.restoreLocalCopies()
        await u1.save(item1, client: client)
        await u2.save(item2, client: client)
        #expect(await u1.saveLocalResume(downloadID: "d1", itemID: "m1", position: 40, duration: 100))
        #expect(await u2.saveLocalResume(downloadID: "d1", itemID: "m1", position: 80, duration: 100))
        #expect(u1.localResume(for: "d1", itemID: "m1")?.positionSeconds == 40)
        #expect(u2.localResume(for: "d1", itemID: "m1")?.positionSeconds == 80)
        #expect(await u1.clearLocalCopies().value)
        #expect(u1.localResume(for: "d1", itemID: "m1") == nil)
        let restored = DownloadsStore(
            directory: OfflineDownloads.accountPath(serverURL: server, userID: "u2", in: root),
            userID: "u2"
        )
        await restored.restoreLocalCopies()
        #expect(restored.localResume(for: "d1", itemID: "m1")?.positionSeconds == 80)
    }
}

@Suite("Download dialog models")
struct DownloadDialogModelTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private func technical(
        probeState: String = "ok",
        container: String? = "mp4",
        video: String? = "h264",
        audio: String? = "aac",
        pixFmt: String? = "yuv420p"
    ) -> TechnicalInfo {
        TechnicalInfo(
            probeState: probeState,
            summary: probeState == "ok" ? TechnicalSummary(
                container: container,
                videoCodec: video,
                audioCodec: audio,
                videoPixFmt: pixFmt,
                durationSeconds: 3600
            ) : nil
        )
    }

    @Test("recommendation follows the verified technical summary")
    func recommendation() {
        #expect(DownloadMode.recommended(for: technical()) == .original)
        #expect(DownloadMode.recommended(for: technical(container: "matroska", video: "hevc")) == .copy)
        #expect(DownloadMode.recommended(for: technical(pixFmt: "yuv420p10le")) == .copy)
        #expect(DownloadMode.recommended(for: technical(probeState: "pending")) == .copy)
        #expect(DownloadMode.recommended(for: nil) == .copy)
    }

    @Test("subtitle choices keep servable and burnable tracks with honest burn-in labels")
    func subtitleChoices() throws {
        let json = """
        [
          {"id":"srt","media_item_id":"m1","format":"srt","source":"embedded","servable":true,
           "burnable":false,"forced":false,"is_default":false,"hearing_impaired":false,"language":"fr","title":"French"},
          {"id":"pgs","media_item_id":"m1","format":"hdmv_pgs_subtitle","source":"embedded","servable":false,
           "burnable":true,"forced":false,"is_default":false,"hearing_impaired":false,"title":"Signs"},
          {"id":"text","media_item_id":"m1","format":"ass","source":"external","servable":true,
           "burnable":true,"forced":false,"is_default":false,"hearing_impaired":false,"title":"Full"},
          {"id":"unsupported","media_item_id":"m1","format":"dvb_subtitle","source":"embedded","servable":false,
           "burnable":false,"forced":false,"is_default":false,"hearing_impaired":false,"title":"Hidden"}
        ]
        """
        let tracks = try decoder.decode([SubtitleTrack].self, from: Data(json.utf8))
        let choices = DownloadSubtitleChoice.choices(from: tracks)
        #expect(choices.map(\.id) == ["srt", "pgs", "text"])
        #expect(choices.map(\.isBurnInOnly) == [false, true, false])
        let locale = Locale(identifier: "en")
        #expect(choices[0].label(locale: locale, burnInLabel: "Burned into the video")
            .contains("Burned into the video") == false)
        #expect(choices[1].label(locale: locale, burnInLabel: "Burned into the video")
            == "Signs · Burned into the video")
        #expect(choices[2].label(locale: locale, burnInLabel: "Burned into the video") == "Full")
    }

    @Test("manager metadata exposes waiting, format, size and expiry")
    func managerMetadata() throws {
        let waitingJSON = """
        {"id":"d1","user_id":"u1","media_item_id":"m1","title":"Arrival","status":"waiting",
         "tier_name":"720p","container":"mp4","video_codec":"h264","audio_codec":"aac",
         "estimated_bytes":1048576,"created_at":1700000000,"device_label":"Living room",
         "waiting_reason":"playback_active","expires_at":null}
        """
        let waiting = try decoder.decode(DownloadItem.self, from: Data(waitingJSON.utf8))
        #expect(waiting.isAwaitingPlayback)
        #expect(!waiting.hasFinalSize)
        #expect(waiting.readyExpiryDate == nil)
        #expect(waiting.formatLabel == "MP4 · H264")
        #expect(waiting.deviceLabel == "Living room")
        #expect(waiting.waitingReason == "playback_active")

        let readyJSON = """
        {"id":"d2","user_id":"u1","media_item_id":"m2","title":"Dune","status":"ready",
         "tier_name":"1080p","container":"mkv","video_codec":"hevc","audio_codec":"aac",
         "estimated_bytes":2097152,"file_size":3000000,"created_at":1700000100,
         "expires_at":1700000864}
        """
        let ready = try decoder.decode(DownloadItem.self, from: Data(readyJSON.utf8))
        #expect(!ready.isAwaitingPlayback)
        #expect(ready.hasFinalSize)
        #expect(ready.formatLabel == "MKV · HEVC")
        #expect(ready.readyExpiryDate == Date(timeIntervalSince1970: 1_700_000_864))

        let noExpiryJSON = """
        {"id":"d3","user_id":"u1","media_item_id":"m3","title":"Solo","status":"ready",
         "tier_name":"720p","container":"mp4","video_codec":"h264","audio_codec":"aac",
         "estimated_bytes":10,"file_size":10,"created_at":1700000200,"expires_at":null}
        """
        let noExpiry = try decoder.decode(DownloadItem.self, from: Data(noExpiryJSON.utf8))
        #expect(noExpiry.readyExpiryDate == nil)
        #expect(noExpiry.hasFinalSize)
    }

    @Test("temporary filenames cannot escape a single path component")
    func safeFilename() {
        #expect(DownloadFileNaming.safeFilename("../../etc/passwd") == "passwd")
        #expect(DownloadFileNaming.safeFilename("..\\..\\evil movie.mkv") == "evil movie.mkv")
        #expect(DownloadFileNaming.safeFilename("..") == "download")
        #expect(DownloadFileNaming.safeFilename(".") == "download")
        #expect(DownloadFileNaming.safeFilename("") == "download")
        #expect(DownloadFileNaming.safeFilename(".hidden") == "hidden")
        #expect(DownloadFileNaming.safeFilename("bad:name\u{0000}.mp4") == "bad_name_.mp4")
        let long = String(repeating: "a", count: 300) + ".mkv"
        let sanitized = DownloadFileNaming.safeFilename(long)
        #expect(sanitized.hasSuffix(".mkv"))
        #expect(sanitized.utf8.count <= 120)
        #expect(!sanitized.contains("/"))
        #expect(!sanitized.contains("\\"))
    }

    @Test("localized helper labels interpolate tier, codec and sizes")
    func localizedDownloadLabels() throws {
        #expect(AppStrings.english.downloads.start == "Prepare copy")
        let tierJSON = #"{"name":"720p","width":1280,"height":720,"video_bitrate_kbps":2500}"#
        let tier = try decoder.decode(DownloadTier.self, from: Data(tierJSON.utf8))
        #expect(AppStrings.english.downloadTierOption(tier) == "720p · 1280x720 · 2500 kbps")
        let h264 = try decoder.decode(
            DownloadCodec.self,
            from: Data(#"{"video_codec":"h264","container":"mp4","label":"H.264","hardware":true}"#.utf8)
        )
        #expect(AppStrings.english.downloadCodecLabel(h264) == "H.264: widely supported")
        let hevc = try decoder.decode(
            DownloadCodec.self,
            from: Data(#"{"video_codec":"hevc","container":"mp4","label":"HEVC","hardware":false}"#.utf8)
        )
        #expect(AppStrings.english.downloadCodecLabel(hevc) == "HEVC: smaller, needs a compatible player")
        #expect(AppStrings.english.downloadEstimatedSize("1.2 GB") == "~1.2 GB")
        #expect(AppStrings.english.downloadExpiresOn("Mar 1") == "Expires Mar 1")
        #expect(AppStrings.english.downloadDeleteTitle("Arrival") == "Delete Arrival?")
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            #expect(!catalog.downloadTierOption(tier).isEmpty)
            #expect(!catalog.downloadCodecLabel(hevc).isEmpty)
            #expect(!catalog.downloadDeleteTitle("Arrival").isEmpty)
        }
    }
}

@Suite("Original download transfer")
struct OriginalDownloadTransferTests {
    private let baseURL = URL(string: "https://mariner.test:7797")!

    @Test("original transfer stays authenticated, sanitized and disposable")
    func originalTransfer() async throws {
        let body = Data("original-source-bytes".utf8)
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "video/x-matroska",
                    "Content-Length": "\(body.count)"
                ],
                body: body
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "secret-token",
            deviceToken: "device-token",
            session: stub.session
        )
        let staged = try await client.stageOriginalDownload(
            itemId: "m1",
            filename: "../../Arrival: Final.mkv",
            expectedBytes: body.count
        )
        defer { MarinerClient.removeStagedOriginalFile(at: staged) }

        let request = try #require(box.request)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/api/v1/items/m1/download/original")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")
        #expect(request.value(forHTTPHeaderField: "X-Mariner-Device") == "device-token")
        #expect(request.url?.absoluteString.contains("secret-token") == false)
        #expect(request.url?.absoluteString.contains("device-token") == false)

        #expect(staged.lastPathComponent == "Arrival_ Final.mkv")
        #expect(staged.pathComponents.contains("MarinerOriginalDownload"))
        #expect(staged.pathComponents.contains("..") == false)
        #expect(try Data(contentsOf: staged) == body)
        #expect(try staged.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let folder = staged.deletingLastPathComponent()
        MarinerClient.removeStagedOriginalFile(at: staged)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("original transfer rejects empty, mismatched, html and server error responses")
    func originalTransferValidation() async throws {
        let body = Data("source".utf8)
        let stub = StubSession { request in
            let path = request.url?.path ?? ""
            if path.contains("/items/empty/") {
                return .init(status: 200, headers: ["Content-Type": "video/mp4"], body: Data())
            }
            if path.contains("/items/html/") {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/html"],
                    body: Data("<html></html>".utf8)
                )
            }
            if path.contains("/items/missing/") {
                return .init(status: 404, json: #"{"code":"not_found","message":"Item or source file not found"}"#)
            }
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "video/mp4",
                    "Content-Length": "\(body.count)"
                ],
                body: body
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)

        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.stageOriginalDownload(itemId: "empty", filename: "a.mp4")
        }
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.stageOriginalDownload(itemId: "html", filename: "a.mp4")
        }
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.stageOriginalDownload(
                itemId: "mismatch",
                filename: "a.mp4",
                expectedBytes: body.count + 1
            )
        }
        await #expect(throws: MarinerError.server(
            status: 404,
            code: "not_found",
            message: AppLanguage.strings.errors.notFound
        )) {
            _ = try await client.stageOriginalDownload(itemId: "missing", filename: "a.mp4")
        }
    }
}

@Suite("Download dialog store")
@MainActor
struct DownloadDialogStoreTests {
    private let baseURL = URL(string: "https://mariner.test:7797")!
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private let optionsJSON = """
    {"tiers":[{"name":"720p","width":1280,"height":720,"video_bitrate_kbps":2500}],
     "codecs":[{"video_codec":"h264","container":"mp4","label":"H.264","hardware":true}],
     "original":{"filename":"arrival.mkv","size_bytes":12,"content_type":"video/x-matroska"}}
    """
    private let tracksJSON = """
    [{"id":"sub-pgs","media_item_id":"m1","format":"hdmv_pgs_subtitle","source":"embedded",
      "servable":false,"burnable":true,"forced":false,"is_default":false,"hearing_impaired":false,
      "language":"en","title":null}]
    """
    private let technicalJSON = """
    {"probe_state":"ok","summary":{"container":"matroska","video_codec":"hevc","audio_codec":"aac"},
     "audio_tracks":[]}
    """

    @Test("loads options, tracks and verified technical summary together")
    func loadsSupplementalData() async {
        let stub = StubSession { [optionsJSON, tracksJSON, technicalJSON] request in
            switch request.url?.path ?? "" {
            case "/api/v1/items/m1/download/options": return .init(json: optionsJSON)
            case "/api/v1/items/m1/subtitles": return .init(json: tracksJSON)
            case "/api/v1/items/m1/technical-info": return .init(json: technicalJSON)
            default: return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadOptionsStore()
        await store.load(itemId: "m1", client: client)
        #expect(store.options?.tiers.first?.name == "720p")
        #expect(store.tracks.map(\.id) == ["sub-pgs"])
        #expect(store.technicalInfo?.summary?.videoCodec == "hevc")
        #expect(store.tracksErrorMessage == nil)
        #expect(store.errorMessage == nil)
        #expect(!store.isLoading)
        #expect(!store.isLoadingTracks)
        #expect(DownloadMode.recommended(for: store.technicalInfo) == .copy)
    }

    @Test("fallback item title loads only when requested and never blocks options")
    func fallbackTitle() async throws {
        let log = RequestLog()
        let stub = StubSession { [optionsJSON, tracksJSON, technicalJSON] request in
            log.append(request)
            switch request.url?.path ?? "" {
            case "/api/v1/items/m1/download/options": return .init(json: optionsJSON)
            case "/api/v1/items/m1/subtitles": return .init(json: tracksJSON)
            case "/api/v1/items/m1/technical-info": return .init(json: technicalJSON)
            case "/api/v1/items/m1":
                return .init(json: #"{"id":"m1","library_id":"lib","title":"Arrival","favorited":false}"#)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadOptionsStore()
        await store.load(itemId: "m1", client: client, includeTitle: true)
        #expect(store.options != nil)
        #expect(store.itemTitle == "Arrival")
        #expect(store.errorMessage == nil)
        let itemRequests = log.requests.filter { $0.url?.path == "/api/v1/items/m1" }.count
        #expect(itemRequests == 1)

        let passive = DownloadOptionsStore()
        await passive.load(itemId: "m1", client: client)
        #expect(passive.itemTitle == nil)
        let afterPassive = log.requests.filter { $0.url?.path == "/api/v1/items/m1" }.count
        #expect(afterPassive == 1)

        let missing = StubSession { [optionsJSON, tracksJSON, technicalJSON] request in
            switch request.url?.path ?? "" {
            case "/api/v1/items/m1/download/options": return .init(json: optionsJSON)
            case "/api/v1/items/m1/subtitles": return .init(json: tracksJSON)
            case "/api/v1/items/m1/technical-info": return .init(json: technicalJSON)
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { missing.invalidate() }
        let missingClient = MarinerClient(baseURL: baseURL, token: "t", session: missing.session)
        let degraded = DownloadOptionsStore()
        await degraded.load(itemId: "m1", client: missingClient, includeTitle: true)
        #expect(degraded.options != nil)
        #expect(degraded.itemTitle == nil)
        #expect(degraded.errorMessage == nil)
    }

    @Test("supplemental track failure keeps loaded options and surfaces its message")
    func trackFailureIsIsolated() async {
        let stub = StubSession { [optionsJSON, technicalJSON] request in
            switch request.url?.path ?? "" {
            case "/api/v1/items/m1/download/options": return .init(json: optionsJSON)
            case "/api/v1/items/m1/subtitles":
                return .init(status: 500, json: #"{"code":"internal","message":"tracks unavailable"}"#)
            case "/api/v1/items/m1/technical-info": return .init(json: technicalJSON)
            default: return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadOptionsStore()
        await store.load(itemId: "m1", client: client)
        #expect(store.options != nil)
        #expect(store.tracks.isEmpty)
        #expect(store.tracksErrorMessage == AppLanguage.strings.errors.serverFailure)
        #expect(store.errorMessage == nil)
        #expect(!store.authExpired)
    }

    @Test("supplemental unauthorized response still expires the session")
    func trackUnauthorizedExpires() async {
        let stub = StubSession { [optionsJSON, technicalJSON] request in
            switch request.url?.path ?? "" {
            case "/api/v1/items/m1/download/options": return .init(json: optionsJSON)
            case "/api/v1/items/m1/subtitles":
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            case "/api/v1/items/m1/technical-info": return .init(json: technicalJSON)
            default: return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadOptionsStore()
        await store.load(itemId: "m1", client: client)
        #expect(store.options != nil)
        #expect(store.authExpired)
    }

    @Test("options failure maps to the primary dialog error")
    func optionsFailure() async {
        let stub = StubSession { _ in
            .init(status: 404, json: #"{"code":"not_found","message":"Item not found"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let store = DownloadOptionsStore()
        await store.load(itemId: "m1", client: client)
        #expect(store.options == nil)
        #expect(store.errorMessage == AppLanguage.strings.errors.notFound)
        #expect(!store.isLoading)
    }

    @Test("original staging exposes a sanitized temporary file and discards it")
    func stagesAndDiscardsOriginal() async throws {
        let body = Data("original-bytes".utf8)
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/items/m1/download/original" {
                return .init(
                    status: 200,
                    headers: [
                        "Content-Type": "video/x-matroska",
                        "Content-Length": "\(body.count)"
                    ],
                    body: body
                )
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let original = try decoder.decode(
            DownloadOriginal.self,
            from: Data("""
            {"filename":"../../arrival final.mkv","size_bytes":\(body.count),
             "content_type":"video/x-matroska"}
            """.utf8)
        )
        let store = DownloadOptionsStore()
        store.prepareOriginal(itemId: "m1", original: original, client: client)
        for _ in 0..<200 where store.originalFileURL == nil && store.isDownloadingOriginal {
            try await Task.sleep(for: .milliseconds(10))
        }
        let url = try #require(store.originalFileURL)
        #expect(url.lastPathComponent == "arrival final.mkv")
        #expect(try Data(contentsOf: url) == body)
        #expect(store.originalErrorMessage == nil)
        #expect(!store.isDownloadingOriginal)
        #expect(log.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer t")

        let folder = url.deletingLastPathComponent()
        store.discardOriginal()
        #expect(store.originalFileURL == nil)
        for _ in 0..<500 where FileManager.default.fileExists(atPath: folder.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("original staging failure keeps a plain-language error without a file")
    func originalFailure() async throws {
        let stub = StubSession { _ in
            .init(status: 404, json: #"{"code":"not_found","message":"Item or source file not found"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "t", session: stub.session)
        let original = try decoder.decode(
            DownloadOriginal.self,
            from: Data(#"{"filename":"arrival.mkv","size_bytes":12,"content_type":"video/x-matroska"}"#.utf8)
        )
        let store = DownloadOptionsStore()
        store.prepareOriginal(itemId: "m1", original: original, client: client)
        for _ in 0..<200 where store.originalErrorMessage == nil && store.isDownloadingOriginal {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.originalFileURL == nil)
        #expect(store.originalErrorMessage == AppLanguage.strings.errors.notFound)
        #expect(!store.isDownloadingOriginal)
    }
}

@Suite("Downloads manager behavior")
@MainActor
struct DownloadsManagerBehaviorTests {
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let baseURL = URL(string: "https://mariner.test:7797")!

    private let activeJSON = """
    [{"id":"d1","user_id":"u1","media_item_id":"m1","title":"Arrival","status":"preparing",
      "tier_name":"720p","container":"mp4","video_codec":"h264","audio_codec":"aac",
      "estimated_bytes":1048576,"created_at":1700000000}]
    """

    @Test("refresh failure preserves the populated catalogue and reports the error")
    func refreshPreservesContent() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = RequestLog()
        let stub = StubSession { [activeJSON] request in
            log.append(request)
            if request.url?.path == "/api/v1/downloads" {
                let listCalls = log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count
                if listCalls == 1 { return .init(json: activeJSON) }
                return .init(status: 404, json: #"{"code":"not_found","message":"gone"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = DownloadsStore(directory: root)
        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        await store.load(client: client)
        #expect(store.items.map(\.id) == ["d1"])
        #expect(store.errorMessage == nil)

        await store.refresh(client: client)
        #expect(store.items.map(\.id) == ["d1"])
        #expect(store.errorMessage == AppLanguage.strings.errors.notFound)
        #expect(!store.isLoading)
        #expect(!store.isRefreshing)
    }

    @Test("Listing errors survive repeated and cancelled retries until a current success", .timeLimit(.minutes(1)))
    func listingRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let stub = DownloadTestSession { [activeJSON] _ in .init(body: Data(activeJSON.utf8)) }
        defer { stub.invalidate() }
        let store = DownloadsStore(directory: root)
        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        await store.load(client: client)
        let missing = Data(#"{"code":"not_found","message":"gone"}"#.utf8)
        stub.setHandler { _ in .init(status: 404, body: missing) }
        await store.refresh(client: client)
        let error = try #require(store.errorMessage)

        for cancel in [false, true] {
            let started = DownloadTestGate()
            let response = DownloadTestGate()
            defer { response.open() }
            stub.setHandler { _ in
                started.open()
                return .init(status: 404, body: missing, beforeResponse: response)
            }
            let retry = Task { await store.refreshIfActive(client: client) }
            await started.wait()
            #expect(store.isRefreshing)
            #expect(store.errorMessage == error)
            if cancel { retry.cancel() }
            response.open()
            await retry.value
            #expect(!store.isRefreshing)
            #expect(store.errorMessage == error)
            #expect(store.items.map(\.id) == ["d1"])
        }
        stub.setHandler { [activeJSON] _ in .init(body: Data(activeJSON.utf8)) }
        await store.refresh(client: client)
        #expect(store.errorMessage == nil)
    }

    @Test("A successful listing leaves a concurrent device save failure visible", .timeLimit(.minutes(1)))
    func listingDuringSaveFailure() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let ready = Data(activeJSON.replacingOccurrences(of: "preparing", with: "ready").utf8)
        let stub = DownloadTestSession { _ in .init(body: ready) }
        defer { stub.invalidate() }
        let store = DownloadsStore(
            directory: root, userID: nil, automaticallySavesReadyCopies: false,
            transfer: { _, _, _, _ in throw MarinerError.invalidResponse }
        )
        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        await store.load(client: client)
        let item = try #require(store.items.first)
        stub.setHandler { _ in .init(status: 404, body: Data(#"{"code":"not_found","message":"gone"}"#.utf8)) }
        await store.refresh(client: client)
        let started = DownloadTestGate()
        let response = DownloadTestGate()
        defer { response.open() }
        stub.setHandler { _ in
            started.open()
            return .init(body: ready, beforeResponse: response)
        }
        let retry = Task { await store.refresh(client: client) }
        await started.wait()
        await store.save(item, client: client)
        let message = try #require(store.localTransfers[item.id]?.message)
        response.open()
        await retry.value
        #expect(store.errorMessage == message)
    }

    @Test("monitoring polls active downloads and stops after invalidation")
    func monitoringPollsAndStops() async throws {
        let log = RequestLog()
        let stub = StubSession { [activeJSON] request in
            log.append(request)
            if request.url?.path == "/api/v1/downloads" { return .init(json: activeJSON) }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = DownloadsStore(directory: root)
        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        let listCalls = { log.requests.filter { $0.url?.path == "/api/v1/downloads" }.count }
        await store.load(client: client)
        #expect(listCalls() == 1)
        #expect(store.items.map(\.id) == ["d1"])
        store.startMonitoring(client: client, interval: .milliseconds(10))
        for _ in 0..<200 where listCalls() < 3 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(listCalls() >= 3)
        #expect(store.items.map(\.id) == ["d1"])

        store.invalidate()
        try await Task.sleep(for: .milliseconds(40))
        let settled = listCalls()
        try await Task.sleep(for: .milliseconds(60))
        #expect(listCalls() == settled)
        #expect(store.isInvalidated)
        try? FileManager.default.removeItem(at: root)
    }
}
