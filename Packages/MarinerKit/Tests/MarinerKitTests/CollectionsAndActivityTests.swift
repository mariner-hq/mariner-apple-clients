import Foundation
import Testing
@testable import MarinerKit

@Suite("Collections and activity models")
struct CollectionsAndActivityTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("decodes collection summaries with membership probe")
    func decodesCollections() throws {
        let json = #"[{"id":"c1","name":"Comfort films","item_count":4,"contains_target":true,"created_at":1,"updated_at":2},{"id":"c2","name":"Watch later","item_count":2,"contains_target":false,"created_at":1,"updated_at":2}]"#
        let collections = try decoder.decode([CollectionSummary].self, from: Data(json.utf8))
        #expect(collections.count == 2)
        #expect(collections[0].name == "Comfort films")
        #expect(collections[0].itemCount == 4)
        #expect(collections[0].containsTarget == true)
        #expect(collections[1].containsTarget == false)
    }

    @Test("decodes activity feed entries and derives readable metadata")
    func decodesActivity() throws {
        let json = """
        {
          "items": [
            {"id": "a1", "event_name": "library.scan_completed", "event_data": {"event": "library.scanned", "items": 12}, "created_at": 1700000000}
          ],
          "total": 21
        }
        """
        let feed = try decoder.decode(ActivityFeedResponse.self, from: Data(json.utf8))
        #expect(feed.total == 21)
        #expect(feed.items.count == 1)
        #expect(feed.items[0].readableName == "Library Scan Completed")
        #expect(feed.items[0].createdDate == Date(timeIntervalSince1970: 1_700_000_000))
        if case let .object(data) = feed.items[0].eventData {
            #expect(data["items"] == .number(12))
        } else {
            Issue.record("expected object event_data")
        }
    }

    @Test("localizes every real server event label in all six locales")
    func localizesEventLabels() {
        let english: [String: String] = [
            "library.scanned": "Library scanned",
            "settings.updated": "Settings updated",
            "session.revoked": "Session revoked",
            "backup.created": "Backup created",
            "backup.restored": "Backup restored",
            "scan_schedule.updated": "Scan schedule updated",
            "scheduled_task.updated": "Scheduled task updated",
            "job.updated": "Job queue updated",
            "item.metadata_updated": "Item metadata updated",
            "download.updated": "Download updated",
            "enrichment.progress": "Enrichment progress",
            "probe.batch_progress": "Probing progress",
            "stream.started": "Playback started",
            "scan.started": "Scan started",
            "scan.walk_progress": "Scanning files",
            "scan.completed": "Scan completed",
            "trickplay.generated": "Thumbnails generated",
            "trickplay.failed": "Thumbnail generation failed",
            "trickplay.batch_progress": "Thumbnail generation progress",
        ]
        for (event, label) in english {
            #expect(AppStrings.english.activityEventLabel(event) == label)
        }
        #expect(AppStrings.french.activityEventLabel("stream.started") == "Lecture démarrée")
        #expect(AppStrings.german.activityEventLabel("stream.started") == "Wiedergabe gestartet")
        #expect(AppStrings.arabic.activityEventLabel("stream.started") == "بدأ التشغيل")
        #expect(AppStrings.spanish.activityEventLabel("stream.started") == "Reproducción iniciada")
        #expect(AppStrings.portuguese.activityEventLabel("stream.started") == "Reprodução iniciada")
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            for event in english.keys {
                let label = strings.activityEventLabel(event)
                #expect(!label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                #expect(label != ActivityEntry.humanReadableEventName(event))
            }
        }
    }

    @Test("unknown event names keep humanized fixture labels")
    func unknownEventFallback() {
        #expect(AppStrings.english.activityEventLabel("playback.first_light") == "Playback First Light")
        #expect(AppStrings.english.activityEventLabel("library.scan_02") == "Library Scan 02")
        #expect(AppStrings.english.activityEventLabel("playback.last_beacon") == "Playback Last Beacon")
        #expect(AppStrings.french.activityEventLabel("playback.first_light") == "Playback First Light")
        let entry = ActivityEntry(
            id: "f1",
            eventName: "library.scan_completed",
            eventData: .object([:]),
            createdAt: 1_700_000_000
        )
        #expect(entry.readableName == "Library Scan Completed")
        #expect(entry.kind == .scan)
    }

    @Test("maps activity icons from the Web event catalog with useful fallbacks")
    func mapsActivityKinds() {
        let cases: [(String, ActivityKind)] = [
            ("stream.started", .playback),
            ("library.scanned", .scan),
            ("scan.started", .scan),
            ("scan.walk_progress", .scan),
            ("scan.completed", .scan),
            ("item.metadata_updated", .enrich),
            ("enrichment.progress", .enrich),
            ("probe.batch_progress", .enrich),
            ("trickplay.generated", .enrich),
            ("trickplay.failed", .enrich),
            ("trickplay.batch_progress", .enrich),
            ("download.updated", .download),
            ("party.ready", .party),
            ("playback.first_light", .playback),
            ("library.scan_02", .scan),
            ("metadata.refresh", .enrich),
            ("settings.updated", .unknown),
            ("backup.created", .unknown),
            ("custom.event", .unknown),
        ]
        for (event, kind) in cases {
            let entry = ActivityEntry(
                id: event,
                eventName: event,
                eventData: .object([:]),
                createdAt: 0
            )
            #expect(entry.kind == kind, "\(event)")
        }
    }

    @Test("formats localized unread activity counts with singular and plural forms")
    func formatsUnreadCounts() {
        #expect(AppStrings.english.activityUnreadCount(1) == "Activity (1 unread)")
        #expect(AppStrings.english.activityUnreadCount(4) == "Activity (4 unread)")
        #expect(AppStrings.french.activityUnreadCount(1) == "Activité (1 non lu)")
        #expect(AppStrings.french.activityUnreadCount(2) == "Activité (2 non lus)")
        #expect(AppStrings.german.activityUnreadCount(3) == "Aktivität (3 ungelesen)")
        #expect(AppStrings.arabic.activityUnreadCount(2) == "النشاط (غير المقروء: 2)")
        #expect(AppStrings.spanish.activityUnreadCount(2) == "Actividad (2 sin leer)")
        #expect(AppStrings.portuguese.activityUnreadCount(1) == "Atividade (1 não lido)")
        #expect(AppStrings.portuguese.activityUnreadCount(2) == "Atividade (2 não lidos)")
    }
}
