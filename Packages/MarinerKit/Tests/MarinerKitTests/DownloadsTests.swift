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
}

@Suite("Offline lifecycle")
@MainActor
struct OfflineLifecycleTests {
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    private func ready(container: String = "mp4", media: String = "m1", id: String = "d1") throws -> DownloadItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
        {"id":"\(id)","user_id":"u1","media_item_id":"\(media)","title":"Arrival","status":"ready",
         "tier_name":"720p","container":"\(container)","video_codec":"h264","audio_codec":"aac",
         "estimated_bytes":10,"file_size":5,"created_at":1700000000}
        """
        return try decoder.decode(DownloadItem.self, from: Data(json.utf8))
    }

    private func staged(_ text: String = "video") throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test("logout fences a non-cooperative completion and immediately revokes the old shell")
    func delayedTransfer() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try ready()
        let other = try ready(media: "m2", id: "d2")
        let files = ["d1": try staged(), "d2": try staged()]
        let started = AsyncStream.makeStream(of: String.self)
        let resume = AsyncStream.makeStream(of: Void.self)
        let release = Task {
            for await _ in resume.stream { break }
        }
        let store = DownloadsStore(directory: root, userID: "u1") { _, id in
            started.continuation.yield(id)
            await release.value
            #expect(Task.isCancelled)
            return try #require(files[id])
        }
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
        for file in files.values {
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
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
        let partial = copy.url.deletingLastPathComponent().appendingPathComponent(".stage-interrupted")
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
}
