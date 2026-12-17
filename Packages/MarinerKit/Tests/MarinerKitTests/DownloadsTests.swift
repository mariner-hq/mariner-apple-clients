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
