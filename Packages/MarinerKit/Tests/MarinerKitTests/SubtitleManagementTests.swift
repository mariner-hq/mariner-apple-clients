import Foundation
import Testing
@testable import MarinerKit

private func subtitleTrackJSON(
    id: String,
    source: String = "downloaded",
    language: String? = "en",
    title: String? = "English",
    format: String = "srt",
    servable: Bool = true,
    burnable: Bool = false,
    forced: Bool = false,
    isDefault: Bool = false,
    hearingImpaired: Bool = false,
    trackIndex: Int? = nil
) -> String {
    let languageJSON = language.map { "\"\($0)\"" } ?? "null"
    let titleJSON = title.map { "\"\($0)\"" } ?? "null"
    let trackIndexJSON = trackIndex.map(String.init) ?? "null"
    return """
    {"id":"\(id)","media_item_id":"m1","language":\(languageJSON),"title":\(titleJSON),"format":"\(format)","source":"\(source)","servable":\(servable),"burnable":\(burnable),"forced":\(forced),"is_default":\(isDefault),"hearing_impaired":\(hearingImpaired),"track_index":\(trackIndexJSON),"created_at":1,"updated_at":2}
    """
}

private func subtitleCandidateJSON(
    providerFileId: String = "file-1",
    provider: String = "opensubtitles",
    language: String? = "en",
    title: String? = "English",
    releaseName: String? = "Blue.Hour.2024.1080p",
    hearingImpaired: Bool = false,
    forced: Bool = false,
    downloads: Int? = 1200,
    fps: Double? = 23.976,
    uploader: String? = "uploader",
    year: Int? = 2024,
    format: String? = "srt"
) -> String {
    func optional<T: CustomStringConvertible>(_ value: T?) -> String {
        value.map { "\"\($0)\"" } ?? "null"
    }
    let downloadsJSON = downloads.map(String.init) ?? "null"
    let fpsJSON = fps.map { String($0) } ?? "null"
    let yearJSON = year.map(String.init) ?? "null"
    return """
    {"provider":"\(provider)","provider_file_id":"\(providerFileId)","language":\(optional(language)),"format":\(optional(format)),"title":\(optional(title)),"release_name":\(optional(releaseName)),"hearing_impaired":\(hearingImpaired),"forced":\(forced),"downloads":\(downloadsJSON),"fps":\(fpsJSON),"uploader":\(optional(uploader)),"year":\(yearJSON)}
    """
}

private func subtitleRequestJSON(_ request: URLRequest) -> [String: Any] {
    let data = requestBodyData(request)
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}


private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        storage = value
    }

    func get() -> Value {
        lock.withLock { storage }
    }

    func set(_ value: Value) {
        lock.withLock { storage = value }
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.withLock { body(&storage) }
    }
}

@Suite("Subtitle management client")
struct SubtitleManagementClientTests {
    private let baseURL = URL(string: "http://mariner.test:7997")!

    @Test("search decodes every candidate field and delete uses the track route")
    func searchAndDelete() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/items/m1/subtitles/search" {
                return .init(json: "[\(subtitleCandidateJSON())]")
            }
            if request.url?.path == "/api/v1/items/m1/subtitles/t9",
               request.httpMethod == "DELETE" {
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "token", session: stub.session)

        let candidates = try await client.searchSubtitles(itemId: "m1")
        #expect(candidates.count == 1)
        let candidate = try #require(candidates.first)
        #expect(candidate.provider == "opensubtitles")
        #expect(candidate.providerFileId == "file-1")
        #expect(candidate.releaseName == "Blue.Hour.2024.1080p")
        #expect(candidate.hearingImpaired == false)
        #expect(candidate.downloads == 1200)
        #expect(candidate.fps == 23.976)
        #expect(candidate.year == 2024)
        #expect(candidate.id == "opensubtitles:file-1")
        let searchRequest = try #require(log.requests.first)
        #expect(searchRequest.httpMethod == "GET")
        #expect(searchRequest.url?.path == "/api/v1/items/m1/subtitles/search")
        #expect(searchRequest.value(forHTTPHeaderField: "Authorization") == "Bearer token")

        try await client.deleteSubtitle(itemId: "m1", trackId: "t9")
        let deleteRequest = try #require(log.requests.last)
        #expect(deleteRequest.httpMethod == "DELETE")
        #expect(deleteRequest.url?.path == "/api/v1/items/m1/subtitles/t9")
        #expect(deleteRequest.value(forHTTPHeaderField: "Authorization") == "Bearer token")
    }

    @Test("download posts the verified candidate provenance and decodes the stored track")
    func download() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(json: subtitleTrackJSON(id: "t-downloaded", source: "downloaded", title: "Blue.Hour.2024.1080p"))
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
        let candidate = SubtitleCandidate(
            provider: "opensubtitles",
            providerFileId: "file-42",
            language: "fr",
            format: "srt",
            title: "French",
            releaseName: "Film.FR",
            hearingImpaired: true,
            forced: true,
            downloads: 10,
            fps: 24,
            uploader: "someone",
            year: 2024
        )

        let track = try await client.downloadSubtitle(itemId: "m1", candidate: candidate)
        #expect(track.id == "t-downloaded")
        #expect(track.source == "downloaded")
        #expect(track.title == "Blue.Hour.2024.1080p")

        let request = try #require(box.request)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/v1/items/m1/subtitles/download")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        let body = subtitleRequestJSON(request)
        #expect(Set(body.keys) == [
            "provider", "provider_file_id", "language", "title", "release_name",
            "forced", "hearing_impaired",
        ])
        #expect(body["provider"] as? String == "opensubtitles")
        #expect(body["provider_file_id"] as? String == "file-42")
        #expect(body["language"] as? String == "fr")
        #expect(body["title"] as? String == "French")
        #expect(body["release_name"] as? String == "Film.FR")
        #expect(body["forced"] as? Bool == true)
        #expect(body["hearing_impaired"] as? Bool == true)
        #expect(body["format"] == nil)
    }

    @Test("preview posts the candidate body and returns UTF-8 WebVTT")
    func preview() async throws {
        let box = RequestBox()
        let stub = StubSession { request in
            box.set(request)
            return .init(
                status: 200,
                headers: ["Content-Type": "text/vtt; charset=utf-8"],
                body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello".utf8)
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
        let candidate = SubtitleCandidate(
            provider: "opensubtitles",
            providerFileId: "file-7",
            language: "en",
            title: "English",
            releaseName: "Film.EN",
            hearingImpaired: false,
            forced: false
        )

        let text = try await client.previewSubtitle(itemId: "m1", candidate: candidate)
        #expect(text.contains("Hello"))
        let request = try #require(box.request)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/v1/items/m1/subtitles/preview")
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/vtt")
        let body = subtitleRequestJSON(request)
        #expect(Set(body.keys) == [
            "provider", "provider_file_id", "language", "title", "release_name",
            "forced", "hearing_impaired",
        ])
        #expect(body["provider_file_id"] as? String == "file-7")
    }

    @Test("download quota maps to the typed rate limit error")
    func downloadQuota() async throws {
        let stub = StubSession { _ in
            .init(status: 429, json: #"{"code":"too_many_requests","message":"too many downloaded subtitles for this item"}"#)
        }
        defer { stub.invalidate() }
        let client = MarinerClient(baseURL: baseURL, token: "token", session: stub.session)
        let candidate = SubtitleCandidate(provider: "opensubtitles", providerFileId: "file-1")
        await #expect(throws: MarinerError.rateLimited(retryAfterSeconds: nil)) {
            _ = try await client.downloadSubtitle(itemId: "m1", candidate: candidate)
        }
    }
}

@Suite("Subtitle management models")
struct SubtitleManagementModelTests {
    @Test("orders candidates by fps distance, language and downloads")
    func ordering() {
        let good = SubtitleCandidate(provider: "p", providerFileId: "good", language: "fr", downloads: 10, fps: 23.9)
        let perfect = SubtitleCandidate(provider: "p", providerFileId: "perfect", language: "en", downloads: 5, fps: 23.976)
        let unknown = SubtitleCandidate(provider: "p", providerFileId: "unknown", language: "de", downloads: 900)
        let sameFpsLow = SubtitleCandidate(provider: "p", providerFileId: "low", language: "es", downloads: 20, fps: 24.0)
        let sorted = SubtitleCandidateOrdering.sorted(
            [unknown, good, perfect, sameFpsLow],
            itemFps: 23.976
        )
        #expect(sorted.map(\.providerFileId) == ["perfect", "low", "good", "unknown"])
        #expect(SubtitleCandidateOrdering.isPerfectMatch(perfect, itemFps: 23.976))
        #expect(!SubtitleCandidateOrdering.isPerfectMatch(good, itemFps: 23.976))
        #expect(SubtitleCandidateOrdering.languageCodes(in: [good, perfect, unknown, good]) == ["de", "en", "fr"])
        #expect(SubtitleCandidateOrdering.languageCodes(in: [SubtitleCandidate(provider: "p", providerFileId: "x")]).isEmpty)
        let counts = [
            SubtitleCandidate(provider: "p", providerFileId: "a", language: "en", downloads: 1),
            SubtitleCandidate(provider: "p", providerFileId: "b", language: "en", downloads: 99),
        ]
        #expect(SubtitleCandidateOrdering.sorted(counts, itemFps: nil).map(\.providerFileId) == ["b", "a"])
    }

    @Test("localizes language names and flags")
    func languagePresentation() {
        #expect(SubtitleLanguage.displayName(for: "en", locale: Locale(identifier: "en_US")) == "English")
        #expect(SubtitleLanguage.flag(for: "en") == "🇬🇧")
        #expect(SubtitleLanguage.flag(for: "ar") == "🇸🇦")
        #expect(SubtitleLanguage.flag(for: "unknown") == nil)
        #expect(SubtitleLanguage.displayName(for: "  ", locale: Locale(identifier: "en_US")) == nil)
    }

    @Test("preview text shows readable cues and falls back to plain text")
    func previewText() {
        let vtt = """
        WEBVTT

        00:00:01.000 --> 00:00:03.000
        Hello <b>there</b>

        01:01:01.000 --> 01:01:02.000
        Second line
        """
        let readable = SubtitlePreviewText.readable(vtt)
        #expect(readable.contains("00:01 --> 00:03"))
        #expect(readable.contains("Hello there"))
        #expect(readable.contains("01:01:01 --> 01:01:02"))
        #expect(!readable.contains("WEBVTT"))
        #expect(SubtitlePreviewText.readable("  plain text  ") == "plain text")

        let huge = "WEBVTT\n\n9999999999:00:00.000 --> 9999999999:00:01.000\nBounded"
        let bounded = SubtitlePreviewText.readable(huge)
        #expect(bounded.contains("596523:14:07 --> 596523:14:07"))
        #expect(bounded.contains("Bounded"))
    }
}

@Suite("Subtitle management store", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct SubtitleManagementStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7997")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: "token",
            deviceToken: "device",
            session: stub.session
        )
    }

    private func candidate(
        fileId: String = "file-1",
        language: String = "en",
        downloads: Int = 100,
        fps: Double = 23.976
    ) -> SubtitleCandidate {
        SubtitleCandidate(
            provider: "opensubtitles",
            providerFileId: fileId,
            language: language,
            title: "English",
            releaseName: "Film.\(fileId)",
            downloads: downloads,
            fps: fps
        )
    }

    @Test("loads tracks, retries failures and routes session expiry")
    func loadTracks() async {
        let phase = LockedValue(0)
        let stub = StubSession { _ in
            if phase.get() == 0 {
                return .init(status: 500, json: #"{"code":"internal_error","message":"boom"}"#)
            }
            if phase.get() == 1 {
                return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
            }
            return .init(json: "[\(subtitleTrackJSON(id: "t1", source: "embedded", title: "English"))]")
        }
        defer { stub.invalidate() }
        let store = SubtitleManagerStore()
        let mariner = client(stub)

        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        #expect(store.tracksLoadFailed)
        #expect(!store.isLoadingTracks)
        #expect(store.tracks.isEmpty)
        #expect(!store.hasLoadedTracks)
        #expect(!store.authExpired)

        phase.set(1)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner, force: true)
        #expect(store.authExpired)
        #expect(!store.tracksLoadFailed)

        phase.set(2)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner, force: true)
        #expect(store.tracks.map(\.id) == ["t1"])
        #expect(store.hasLoadedTracks)
        #expect(!store.authExpired)
        #expect(!store.tracksLoadFailed)
    }

    @Test("search distinguishes empty, disabled, failed and successful results")
    func searchStates() async {
        let phase = LockedValue(0)
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[]")
            }
            switch phase.get() {
            case 0:
                return .init(status: 404, json: #"{"code":"not_found","message":"no subtitles found"}"#)
            case 1:
                return .init(status: 422, json: #"{"code":"unprocessable_entity","message":"subtitle download is not enabled"}"#)
            case 2:
                return .init(status: 503, json: #"{"code":"service_unavailable","message":"busy"}"#)
            default:
                return .init(json: "[\(subtitleCandidateJSON())]")
            }
        }
        defer { stub.invalidate() }
        let store = SubtitleManagerStore()
        let mariner = client(stub)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        #expect(store.hasLoadedTracks)

        phase.set(0)
        #expect(await store.search(client: mariner) == false)
        #expect(store.hasSearched)
        #expect(store.searchFailure == .noResults)
        #expect(store.candidates.isEmpty)
        #expect(!store.isSearching)

        phase.set(1)
        #expect(await store.search(client: mariner) == false)
        #expect(store.searchFailure == .disabled)
        #expect(store.candidates.isEmpty)

        phase.set(2)
        #expect(await store.search(client: mariner) == false)
        #expect(store.searchFailure == .failed)
        #expect(store.candidates.isEmpty)

        phase.set(3)
        #expect(await store.search(client: mariner))
        #expect(store.searchFailure == nil)
        #expect(store.candidates.map(\.providerFileId) == ["file-1"])
    }

    @Test("download merges the stored track, notifies playback and maps quota and disabled errors")
    func downloadMutations() async {
        let phase = LockedValue(0)
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[\(subtitleTrackJSON(id: "embedded", source: "embedded", title: "English"))]")
            }
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles/download" {
                switch phase.get() {
                case 0:
                    return .init(json: subtitleTrackJSON(id: "downloaded-1", source: "downloaded", title: "Downloaded"))
                case 1:
                    return .init(status: 429, json: #"{"code":"too_many_requests","message":"too many downloaded subtitles for this item"}"#)
                case 2:
                    return .init(status: 422, json: #"{"code":"unprocessable_entity","message":"subtitle download is not enabled"}"#)
                default:
                    return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
                }
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = SubtitleManagerStore()
        let mariner = client(stub)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        let callbackItems = LockedValue<[String]>([])
        store.onTracksChanged = { item in callbackItems.mutate { items in items.append(item) } }
        let notifications = LockedValue<[String]>([])
        let observer = NotificationCenter.default.addObserver(
            forName: .subtitleTracksDidChange,
            object: nil,
            queue: .main
        ) { notification in
            if let item = notification.object as? String {
                notifications.mutate { items in items.append(item) }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        phase.set(0)
        #expect(await store.download(candidate(fileId: "file-1"), client: mariner))
        #expect(store.tracks.map(\.id) == ["embedded", "downloaded-1"])
        #expect(store.downloadFailure == nil)
        #expect(store.downloadingCandidateIds.isEmpty)
        #expect(callbackItems.get() == ["subtitle-store-item"])
        #expect(notifications.get() == ["subtitle-store-item"])

        phase.set(1)
        #expect(await store.download(candidate(fileId: "quota"), client: mariner) == false)
        #expect(store.downloadFailure == .quotaExceeded)
        #expect(store.tracks.map(\.id) == ["embedded", "downloaded-1"])
        #expect(callbackItems.get() == ["subtitle-store-item"])

        phase.set(2)
        #expect(await store.download(candidate(fileId: "disabled"), client: mariner) == false)
        #expect(store.downloadFailure == .disabled)
        #expect(store.tracks.map(\.id) == ["embedded", "downloaded-1"])

        phase.set(3)
        #expect(await store.download(candidate(fileId: "expired"), client: mariner) == false)
        #expect(store.authExpired)
        #expect(callbackItems.get() == ["subtitle-store-item"])
    }

    @Test("deletes only downloaded tracks after server confirmation and reports failures")
    func deleteMutations() async {
        let phase = LockedValue(0)
        let deleteRequests = LockedValue(0)
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[\(subtitleTrackJSON(id: "embedded", source: "embedded")),\(subtitleTrackJSON(id: "downloaded-a", source: "downloaded")),\(subtitleTrackJSON(id: "downloaded-b", source: "downloaded"))]")
            }
            if (request.url?.path ?? "").hasPrefix("/api/v1/items/subtitle-store-item/subtitles/"),
               request.httpMethod == "DELETE" {
                deleteRequests.mutate { $0 += 1 }
                if phase.get() == 0 {
                    return .init(status: 204, headers: [:], body: Data())
                }
                return .init(status: 422, json: #"{"code":"unprocessable_entity","message":"not deletable"}"#)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = SubtitleManagerStore()
        let mariner = client(stub)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        let callbackItems = LockedValue<[String]>([])
        store.onTracksChanged = { item in callbackItems.mutate { items in items.append(item) } }

        #expect(await store.delete(trackId: "embedded", client: mariner) == false)
        #expect(deleteRequests.get() == 0)

        phase.set(0)
        #expect(await store.delete(trackId: "downloaded-a", client: mariner))
        #expect(store.tracks.map(\.id) == ["embedded", "downloaded-b"])
        #expect(store.deleteFailure == nil)
        #expect(store.deletingTrackIds.isEmpty)
        #expect(callbackItems.get() == ["subtitle-store-item"])

        phase.set(1)
        #expect(await store.delete(trackId: "downloaded-b", client: mariner) == false)
        #expect(store.deleteFailure == .failed)
        #expect(store.tracks.map(\.id) == ["embedded", "downloaded-b"])
        #expect(callbackItems.get() == ["subtitle-store-item"])
    }

    @Test("preview is readable, saves nothing and older previews cannot overwrite newer ones")
    func previewStaleAndNoSave() async {
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[]")
            }
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles/preview" {
                let body = subtitleRequestJSON(request)
                if body["provider_file_id"] as? String == "slow" {
                    return barrier.hold(.init(
                        status: 200,
                        headers: ["Content-Type": "text/vtt"],
                        body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nSlow".utf8)
                    ))
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/vtt"],
                    body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nFast".utf8)
                )
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let store = SubtitleManagerStore()
        let mariner = client(stub)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)

        let slow = candidate(fileId: "slow")
        let fast = candidate(fileId: "fast")
        let first = Task { await store.preview(slow, client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isPreviewing)
        #expect(store.previewCandidate?.id == slow.id)
        #expect(await store.preview(fast, client: mariner))
        #expect(store.previewCandidate?.id == fast.id)
        #expect(store.previewText?.contains("Fast") == true)
        #expect(store.isPreviewing == false)
        barrier.release()
        #expect(await first.value == false)
        #expect(store.previewCandidate?.id == fast.id)
        #expect(store.previewText?.contains("Fast") == true)
        #expect(!store.previewText!.contains("Slow"))
        #expect(log.requests.contains { $0.url?.path == "/api/v1/items/subtitle-store-item/subtitles/download" } == false)

        let phase = LockedValue(0)
        stub.setHandler { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" { return .init(json: "[]") }
            if phase.get() == 0 {
                return .init(status: 500, json: #"{"code":"internal_error","message":"boom"}"#)
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "text/vtt"],
                body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nRetry".utf8)
            )
        }
        phase.set(0)
        #expect(await store.preview(slow, client: mariner) == false)
        #expect(store.previewFailure == .failed)
        #expect(store.previewText == nil)
        phase.set(1)
        #expect(await store.preview(slow, client: mariner))
        #expect(store.previewFailure == nil)
        #expect(store.previewText?.contains("Retry") == true)
        store.clearPreview()
        #expect(store.previewCandidate == nil)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == nil)
    }

    @Test("cancelling a pending preview clears its loading state without an error")
    func previewCancellation() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[]")
            }
            return barrier.hold(.init(
                status: 200,
                headers: ["Content-Type": "text/vtt"],
                body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nLate".utf8)
            ))
        }
        defer { stub.invalidate() }
        let store = SubtitleManagerStore()
        let mariner = client(stub)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        let task = Task { await store.preview(candidate(), client: mariner) }
        await barrier.waitForRequest()
        #expect(store.isPreviewing)
        task.cancel()
        barrier.release()
        #expect(await task.value == false)
        #expect(!store.isPreviewing)
        #expect(store.previewFailure == nil)
        #expect(store.previewText == nil)
    }

    @Test("stale search and download responses from a previous account cannot publish")
    func accountSwitchRejectsStaleResponses() async {
        let searchBarrier = ResponseBarrier()
        let stubA = StubSession { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[\(subtitleTrackJSON(id: "a-embed", source: "embedded"))]")
            }
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles/search" {
                return searchBarrier.hold(.init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#))
            }
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles/download" {
                return searchBarrier.hold(.init(json: subtitleTrackJSON(id: "old-download", source: "downloaded")))
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        let stubB = StubSession { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[\(subtitleTrackJSON(id: "b-embed", source: "embedded"))]")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer {
            stubA.invalidate()
            stubB.invalidate()
        }
        let store = SubtitleManagerStore()
        let clientA = client(stubA)
        let clientB = client(stubB)
        await store.loadTracks(itemId: "subtitle-store-item", client: clientA)
        #expect(store.tracks.map(\.id) == ["a-embed"])
        let callbackItems = LockedValue<[String]>([])
        store.onTracksChanged = { item in callbackItems.mutate { items in items.append(item) } }

        let staleSearch = Task { await store.search(client: clientA) }
        await searchBarrier.waitForRequest()
        await store.loadTracks(itemId: "subtitle-store-item", client: clientB)
        #expect(store.tracks.map(\.id) == ["b-embed"])
        searchBarrier.release()
        #expect(await staleSearch.value == false)
        #expect(store.candidates.isEmpty)
        #expect(store.searchFailure == nil)
        #expect(!store.authExpired)
        #expect(store.tracks.map(\.id) == ["b-embed"])

        let downloadBarrier = ResponseBarrier()
        stubB.setHandler { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[\(subtitleTrackJSON(id: "b-embed", source: "embedded"))]")
            }
            return downloadBarrier.hold(.init(json: subtitleTrackJSON(id: "old-download", source: "downloaded")))
        }
        let staleDownload = Task { await store.download(candidate(fileId: "old"), client: clientB) }
        await downloadBarrier.waitForRequest()
        await store.loadTracks(itemId: "subtitle-store-item", client: clientA)
        #expect(store.tracks.map(\.id) == ["a-embed"])
        downloadBarrier.release()
        #expect(await staleDownload.value == false)
        #expect(store.tracks.map(\.id) == ["a-embed"])
        #expect(callbackItems.get().isEmpty)
    }

    @Test("a newer track list supersedes an older in-flight load")
    func staleTracksLoad() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[\(subtitleTrackJSON(id: "old", source: "embedded"))]")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = SubtitleManagerStore()
        stub.setHandler { _ in
            barrier.hold(.init(json: "[\(subtitleTrackJSON(id: "old", source: "embedded"))]"))
        }
        let stale = Task { await store.loadTracks(itemId: "subtitle-store-item", client: mariner) }
        await barrier.waitForRequest()
        stub.setHandler { _ in
            .init(json: "[\(subtitleTrackJSON(id: "new", source: "embedded"))]")
        }
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner, force: true)
        #expect(store.tracks.map(\.id) == ["new"])
        barrier.release()
        await stale.value
        #expect(store.tracks.map(\.id) == ["new"])
    }

    @Test("stale preview text processing cannot clear newer loading or publish old text")
    func previewStaleProcessingKeepsNewerLoading() async {
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[]")
            }
            let file = subtitleRequestJSON(request)["provider_file_id"] as? String ?? ""
            return .init(
                status: 200,
                headers: ["Content-Type": "text/vtt"],
                body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n\(file)".utf8)
            )
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let processor = DeferredSubtitleTextProcessor()
        let slowGate = PlaybackSuspension()
        let fastGate = PlaybackSuspension()
        processor.previewGates = [slowGate, fastGate]
        let store = SubtitleManagerStore(textProcessor: processor)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        let slow = candidate(fileId: "Slow")
        let fast = candidate(fileId: "Fast")

        let slowTask = Task { await store.preview(slow, client: mariner) }
        await slowGate.waitUntilSuspended()
        #expect(store.isPreviewing)
        #expect(store.previewCandidate?.id == slow.id)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == nil)

        let fastTask = Task { await store.preview(fast, client: mariner) }
        await fastGate.waitUntilSuspended()
        #expect(store.isPreviewing)
        #expect(store.previewCandidate?.id == fast.id)
        #expect(store.previewText == nil)

        slowGate.resume()
        #expect(await slowTask.value == false)
        #expect(store.isPreviewing)
        #expect(store.previewCandidate?.id == fast.id)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == nil)

        fastGate.resume()
        #expect(await fastTask.value == true)
        #expect(!store.isPreviewing)
        #expect(store.previewCandidate?.id == fast.id)
        #expect(store.previewText?.contains("Fast") == true)
        #expect(store.previewText?.contains("Slow") == false)
        #expect(store.previewFailure == nil)
        #expect(processor.previewCalls.count == 2)
    }

    @Test("stale preview completion cannot clear a newer preview failure")
    func previewStaleProcessingKeepsNewerFailure() async {
        let phase = LockedValue(0)
        let stub = StubSession { request in
            if request.url?.path == "/api/v1/items/subtitle-store-item/subtitles" {
                return .init(json: "[]")
            }
            if phase.get() == 0 {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/vtt"],
                    body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nSlow".utf8)
                )
            }
            return .init(status: 500, json: #"{"code":"internal_error","message":"boom"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let processor = DeferredSubtitleTextProcessor()
        let slowGate = PlaybackSuspension()
        processor.previewGates = [slowGate]
        let store = SubtitleManagerStore(textProcessor: processor)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        let slow = candidate(fileId: "Slow")
        let fast = candidate(fileId: "Fast")
        let slowTask = Task { await store.preview(slow, client: mariner) }
        await slowGate.waitUntilSuspended()

        phase.set(1)
        let failed = await store.preview(fast, client: mariner)
        #expect(failed == false)
        #expect(!store.isPreviewing)
        #expect(store.previewCandidate?.id == fast.id)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == .failed)

        slowGate.resume()
        #expect(await slowTask.value == false)
        #expect(!store.isPreviewing)
        #expect(store.previewCandidate?.id == fast.id)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == .failed)
    }

    @Test("clearing or replacing the bound account prevents old preview processing from publishing")
    func previewStaleProcessingAfterReset() async {
        let stub = StubSession { request in
            if (request.url?.path ?? "").hasSuffix("/subtitles") {
                return .init(json: "[]")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "text/vtt"],
                body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nLate".utf8)
            )
        }
        let stubB = StubSession { request in
            if (request.url?.path ?? "").hasSuffix("/subtitles") {
                return .init(json: "[]")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer {
            stub.invalidate()
            stubB.invalidate()
        }
        let mariner = client(stub)
        let marinerB = client(stubB)
        let processor = DeferredSubtitleTextProcessor()
        let clearGate = PlaybackSuspension()
        let accountGate = PlaybackSuspension()
        processor.previewGates = [clearGate, accountGate]
        let store = SubtitleManagerStore(textProcessor: processor)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        let slow = candidate(fileId: "Slow")

        let slowTask = Task { await store.preview(slow, client: mariner) }
        await clearGate.waitUntilSuspended()
        store.clearPreview()
        #expect(!store.isPreviewing)
        #expect(store.previewCandidate == nil)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == nil)
        clearGate.resume()
        #expect(await slowTask.value == false)
        #expect(!store.isPreviewing)
        #expect(store.previewCandidate == nil)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == nil)

        let accountTask = Task { await store.preview(slow, client: mariner) }
        await accountGate.waitUntilSuspended()
        await store.loadTracks(itemId: "subtitle-store-item", client: marinerB)
        #expect(!store.isPreviewing)
        #expect(store.previewCandidate == nil)
        #expect(store.previewText == nil)
        accountGate.resume()
        #expect(await accountTask.value == false)
        #expect(!store.isPreviewing)
        #expect(store.previewCandidate == nil)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == nil)
    }

    @Test("cancelled preview processing clears loading or preserves newer loading")
    func previewCancellationDuringProcessing() async {
        let stub = StubSession { request in
            if (request.url?.path ?? "").hasSuffix("/subtitles") {
                return .init(json: "[]")
            }
            let file = subtitleRequestJSON(request)["provider_file_id"] as? String ?? ""
            return .init(
                status: 200,
                headers: ["Content-Type": "text/vtt"],
                body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n\(file)".utf8)
            )
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let processor = DeferredSubtitleTextProcessor()
        let gate = PlaybackSuspension()
        processor.previewGates = [gate]
        let store = SubtitleManagerStore(textProcessor: processor)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        let late = candidate(fileId: "Late")
        let task = Task { await store.preview(late, client: mariner) }
        await gate.waitUntilSuspended()
        task.cancel()
        gate.resume()
        #expect(await task.value == false)
        #expect(!store.isPreviewing)
        #expect(store.previewCandidate?.id == late.id)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == nil)

        let processor2 = DeferredSubtitleTextProcessor()
        let oldGate = PlaybackSuspension()
        let newGate = PlaybackSuspension()
        processor2.previewGates = [oldGate, newGate]
        let store2 = SubtitleManagerStore(textProcessor: processor2)
        await store2.loadTracks(itemId: "subtitle-store-item", client: mariner)
        let oldCandidate = candidate(fileId: "Old")
        let newCandidate = candidate(fileId: "New")
        let oldTask = Task { await store2.preview(oldCandidate, client: mariner) }
        await oldGate.waitUntilSuspended()
        let newTask = Task { await store2.preview(newCandidate, client: mariner) }
        await newGate.waitUntilSuspended()
        oldTask.cancel()
        oldGate.resume()
        #expect(await oldTask.value == false)
        #expect(store2.isPreviewing)
        #expect(store2.previewCandidate?.id == newCandidate.id)
        #expect(store2.previewText == nil)
        #expect(store2.previewFailure == nil)

        newGate.resume()
        #expect(await newTask.value == true)
        #expect(!store2.isPreviewing)
        #expect(store2.previewText?.contains("New") == true)
        #expect(store2.previewFailure == nil)
    }

    @Test("preview text construction failure clears loading and can be retried")
    func previewProcessingFailure() async {
        let stub = StubSession { request in
            if (request.url?.path ?? "").hasSuffix("/subtitles") {
                return .init(json: "[]")
            }
            return .init(
                status: 200,
                headers: ["Content-Type": "text/vtt"],
                body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nRecovered".utf8)
            )
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let processor = DeferredSubtitleTextProcessor()
        processor.previewError = MarinerError.invalidResponse
        let store = SubtitleManagerStore(textProcessor: processor)
        await store.loadTracks(itemId: "subtitle-store-item", client: mariner)
        let recovered = candidate(fileId: "Recovered")
        #expect(await store.preview(recovered, client: mariner) == false)
        #expect(!store.isPreviewing)
        #expect(store.previewCandidate?.id == recovered.id)
        #expect(store.previewText == nil)
        #expect(store.previewFailure == .failed)

        processor.previewError = nil
        #expect(await store.preview(recovered, client: mariner))
        #expect(!store.isPreviewing)
        #expect(store.previewText?.contains("Recovered") == true)
        #expect(store.previewFailure == nil)
    }
}

@MainActor
private final class ManagementSubtitleSource: SubtitleFetching {
    var tracks: [SubtitleTrack] = []
    var vttByTrack: [String: String] = [:]
    var subtitlesCalls: [String] = []
    var vttCalls: [String] = []
    var suspension: PlaybackSuspension?
    private var capturedResults: [Result<[SubtitleTrack], Error>] = []

    func subtitles(itemId: String) async throws -> [SubtitleTrack] {
        subtitlesCalls.append(itemId)
        let result: Result<[SubtitleTrack], Error>
        if !capturedResults.isEmpty {
            result = capturedResults.removeFirst()
        } else {
            result = .success(tracks)
        }
        await suspension?.suspend()
        return try result.get()
    }

    func subtitleVTT(itemId: String, trackId: String) async throws -> String {
        vttCalls.append(trackId)
        return vttByTrack[trackId] ?? ""
    }

    func queue(_ results: [Result<[SubtitleTrack], Error>]) {
        capturedResults = results
    }
}

private func managementTrack(
    id: String,
    language: String? = "en",
    isDefault: Bool = false
) -> SubtitleTrack {
    SubtitleTrack(
        id: id,
        mediaItemId: "m1",
        format: "vtt",
        source: "embedded",
        servable: true,
        isDefault: isDefault,
        language: language
    )
}

@Suite("Player subtitle list refresh", .timeLimit(.minutes(1)))
@MainActor
struct PlayerSubtitleListRefreshTests {
    private func waitUntil(_ predicate: @MainActor () -> Bool) async {
        for _ in 0..<500 {
            if predicate() { return }
            await Task.yield()
        }
    }

    @Test("refresh preserves selection and only reloads cues when the effective track changes")
    func refreshPreservesSelection() async {
        let source = ManagementSubtitleSource()
        let embedded = managementTrack(id: "embedded", isDefault: true)
        source.tracks = [embedded]
        source.vttByTrack = ["embedded": "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello"]
        let session = PlayerSubtitleSession()
        session.reset(itemID: "subtitle-refresh-item")
        let loaded = await session.loadTracks(
            itemId: "subtitle-refresh-item",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(loaded == .loaded)
        #expect(session.selectedSubtitleId == "embedded")
        #expect(source.vttCalls == ["embedded"])

        source.tracks = [embedded, managementTrack(id: "downloaded", language: "fr")]
        #expect(await session.refreshTracks() == .loaded)
        #expect(session.tracks.map(\.id) == ["embedded", "downloaded"])
        #expect(session.selectedSubtitleId == "embedded")
        #expect(source.vttCalls == ["embedded"])
        #expect(session.cueLoadState == .loaded)

        source.tracks = [managementTrack(id: "downloaded", language: "fr", isDefault: true)]
        source.vttByTrack["downloaded"] = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nBonjour"
        #expect(await session.refreshTracks() == .loaded)
        #expect(session.selectedSubtitleId == "downloaded")
        #expect(source.vttCalls == ["embedded", "downloaded"])
        #expect(session.activeSubtitleText == nil)
        session.updatePosition(1.5)
        #expect(session.activeSubtitleText == "Bonjour")
    }

    @Test("mutation notification refreshes the active item only")
    func notificationRefresh() async {
        let source = ManagementSubtitleSource()
        source.tracks = [managementTrack(id: "embedded", isDefault: true)]
        source.vttByTrack = ["embedded": "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello"]
        let session = PlayerSubtitleSession()
        session.reset(itemID: "subtitle-refresh-item")
        #expect(await session.loadTracks(
            itemId: "subtitle-refresh-item",
            using: source,
            preference: SubtitleSelectionPreference()
        ) == .loaded)

        source.tracks = [managementTrack(id: "embedded", isDefault: true), managementTrack(id: "added", language: "de")]
        NotificationCenter.default.post(name: .subtitleTracksDidChange, object: "other")
        for _ in 0..<5 { await Task.yield() }
        #expect(session.tracks.map(\.id) == ["embedded"])

        NotificationCenter.default.post(name: .subtitleTracksDidChange, object: "subtitle-refresh-item")
        await waitUntil { session.tracks.count == 2 }
        #expect(session.tracks.map(\.id) == ["embedded", "added"])
        #expect(source.subtitlesCalls.count == 2)
    }

    @Test("a late refresh response from a replaced item is ignored")
    func staleRefreshRejected() async {
        let source = ManagementSubtitleSource()
        source.tracks = [managementTrack(id: "embedded", isDefault: true)]
        source.vttByTrack = ["embedded": "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello"]
        let session = PlayerSubtitleSession()
        session.reset(itemID: "subtitle-refresh-item")
        #expect(await session.loadTracks(
            itemId: "subtitle-refresh-item",
            using: source,
            preference: SubtitleSelectionPreference()
        ) == .loaded)

        let suspension = PlaybackSuspension()
        source.suspension = suspension
        source.tracks = [managementTrack(id: "stale", isDefault: true)]
        let stale = Task { await session.refreshTracks() }
        await suspension.waitUntilSuspended()
        session.reset(itemID: "subtitle-refresh-other")
        source.suspension = nil
        source.tracks = [managementTrack(id: "fresh", isDefault: true)]
        source.vttByTrack["fresh"] = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nFresh"
        #expect(await session.loadTracks(
            itemId: "subtitle-refresh-other",
            using: source,
            preference: SubtitleSelectionPreference()
        ) == .loaded)
        suspension.resume()
        #expect(await stale.value == .stale)
        #expect(session.tracks.map(\.id) == ["fresh"])
    }
}
