import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import MarinerKit
import Observation
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Subtitle fixtures

private let macDetailTechnicalWithFPSJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":3600,"video_frame_rate":23.976}}"#

private func macDetailMusicJSON(id: String, title: String) -> String {
    """
    {"id":"\(id)","library_id":"music","title":"\(title)","year":2021,"album_id":"album-1","favorited":false}
    """
}

private func macDetailTrackJSON(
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
    func optional<T: CustomStringConvertible>(_ value: T?) -> String {
        value.map { "\"\($0)\"" } ?? "null"
    }
    let trackIndexJSON = trackIndex.map(String.init) ?? "null"
    return """
    {"id":"\(id)","media_item_id":"m1","language":\(optional(language)),"title":\(optional(title)),"format":"\(format)","source":"\(source)","servable":\(servable),"burnable":\(burnable),"forced":\(forced),"is_default":\(isDefault),"hearing_impaired":\(hearingImpaired),"track_index":\(trackIndexJSON),"created_at":1,"updated_at":2}
    """
}

private func macDetailCandidateJSON(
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

// MARK: - Subtitle management

@Suite("Mac detail subtitle management", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDetailSubtitleTests {
    private let hostSize = CGSize(width: 1180, height: 1000)

    @Test("item detail gates Subtitles to video libraries and opens the refreshed sheet")
    func itemDetailSubtitleSheetAndGating() async throws {
        let log = MacDetailRequestLog()
        let trackIds = MacDetailLocked<[(id: String, source: String, language: String, title: String)]>([
            ("embedded", "embedded", "en", "English"),
            ("downloaded-fr", "downloaded", "fr", "French"),
        ])
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalWithFPSJSON)
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                let tracks = trackIds.get().map {
                    macDetailTrackJSON(
                        id: $0.id,
                        source: $0.source,
                        language: $0.language,
                        title: $0.title
                    )
                }.joined(separator: ",")
                return .init(json: "[\(tracks)]")
            }
            if method == "GET", path == "/api/v1/items/song" {
                return .init(json: macDetailMusicJSON(id: "song", title: "Blue Hour"))
            }
            if method == "GET", path == "/api/v1/items/song/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let strings = AppStrings.forLocale(.en)

        do {
            let host = MacHostedAXHost(
                root: macDetailRoot(
                    MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0)
                        .environment(
                            \.macBrowseLibraries,
                            [MediaLibrary(id: "movies", name: "Movies", type: "movie", itemCount: 2)]
                        ),
                    sessionStore: sessionStore,
                    play: { _ in }
                ),
                size: hostSize
            )
            defer { host.tearDown() }

            try await macHostedAXWait("item detail loaded with Subtitles") {
                let snapshot = host.accessibilitySnapshot()
                return snapshot.contains("Arrival")
                    && snapshot.contains(strings.subtitles.heading)
            }
            try await macHostedAXWait("item technical info loaded before opening subtitles") {
                host.accessibilitySnapshot().contains(strings.player.directPlay)
            }
            try await host.settle()
            #expect(log.requests(path: "/api/v1/items/m1/subtitles").isEmpty)

            #expect(host.press(label: strings.subtitles.heading))
            try await macHostedAXWait("native subtitle sheet loaded tracks") {
                host.allWindowsSnapshot().contains(strings.subtitles.available)
                    && log.count(path: "/api/v1/items/m1/subtitles") == 1
            }
            try await host.settle()
            let sheetSnapshot = host.allWindowsSnapshot()
            #expect(sheetSnapshot.contains(strings.subtitles.heading))
            #expect(
                sheetSnapshot.strings.contains {
                    $0.contains("Arrival") && $0.contains(strings.subtitles.fps)
                }
            )
            #expect(sheetSnapshot.contains("English"))
            #expect(sheetSnapshot.contains("French"))
            #expect(sheetSnapshot.contains(strings.removeTrack("French")))
            #expect(!sheetSnapshot.contains(strings.removeTrack("English")))
            let tracksRequest = try #require(log.requests(path: "/api/v1/items/m1/subtitles").first)
            #expect(tracksRequest.method == "GET")
            #expect(tracksRequest.header("Authorization") == "Bearer token-1")
            #expect(tracksRequest.header("X-Mariner-Device") == "dev-1")

            #expect(host.pressInAnyWindow(label: strings.common.close))
            try await macHostedAXWait("subtitle sheet closed") {
                !host.allWindowsSnapshot().contains(strings.subtitles.available)
            }

            trackIds.mutate { $0.append(("downloaded-new", "downloaded", "en", "New Track")) }
            #expect(host.press(label: strings.subtitles.heading))
            try await macHostedAXWait("subtitle sheet refreshed on reopen") {
                let snapshot = host.allWindowsSnapshot()
                return snapshot.contains("New Track")
                    && snapshot.contains(strings.removeTrack("New Track"))
                    && log.count(path: "/api/v1/items/m1/subtitles") == 2
            }
        }

        let musicHost = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "song", session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 1180, height: 900)
        )
        defer { musicHost.tearDown() }
        try await macHostedAXWait("music detail loaded") {
            musicHost.accessibilitySnapshot().contains("Blue Hour")
        }
        try await musicHost.settle()
        #expect(!musicHost.accessibilitySnapshot().contains(strings.subtitles.heading))
        #expect(log.requests(path: "/api/v1/items/song/subtitles").isEmpty)
    }

    @Test("subtitle sheet searches, filters and previews readable cues without downloading")
    func subtitleSearchFilterPreview() async throws {
        let log = MacDetailRequestLog()
        let previewFails = MacDetailLocked(true)
        let candidatesJSON = "[" + [
            macDetailCandidateJSON(
                providerFileId: "file-fr-24",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.FR.24",
                hearingImpaired: true,
                forced: true,
                downloads: 1200,
                fps: 23.976,
                uploader: "alice",
                year: 2024
            ),
            macDetailCandidateJSON(
                providerFileId: "file-fr-25",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.FR.25",
                downloads: 50,
                fps: 25,
                uploader: "bob",
                year: 2024
            ),
            macDetailCandidateJSON(
                providerFileId: "file-en",
                language: "en",
                title: "English",
                releaseName: "Blue.Hour.EN",
                downloads: 900,
                fps: 24,
                uploader: "carol",
                year: 2024
            ),
        ].joined(separator: ",") + "]"
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                return .init(json: "[\(macDetailTrackJSON(id: "embedded", source: "embedded", language: "en", title: "English"))]")
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles/search" {
                return .init(json: candidatesJSON)
            }
            if method == "POST", path == "/api/v1/items/m1/subtitles/preview" {
                if previewFails.get() {
                    return .init(status: 500, json: #"{"code":"internal_error","message":"preview failed"}"#)
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/vtt; charset=utf-8"],
                    body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello from preview".utf8)
                )
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "Arrival",
                    itemFps: 23.976,
                    session: session
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 720, height: 900)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macHostedAXWait("subtitle sheet tracks loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.available)
                && snapshot.contains("English")
                && snapshot.contains(strings.subtitles.findOnline)
        }
        try await host.settle()
        #expect(host.press(label: strings.subtitles.findOnline))
        try await macHostedAXWait("provider candidates loaded") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/m1/subtitles/search") == 1
                && snapshot.contains("Blue.Hour.FR.24")
                && snapshot.contains("Blue.Hour.FR.25")
                && snapshot.contains("Blue.Hour.EN")
        }
        try await host.settle()
        let searchRequest = try #require(
            log.requests(path: "/api/v1/items/m1/subtitles/search").first
        )
        #expect(searchRequest.method == "GET")
        #expect(searchRequest.header("Authorization") == "Bearer token-1")
        let candidateSnapshot = host.accessibilitySnapshot()
        #expect(candidateSnapshot.contains(strings.subtitles.perfectMatch))
        #expect(candidateSnapshot.contains(strings.subtitles.forced))
        #expect(candidateSnapshot.contains(strings.subtitles.sdH))
        #expect(candidateSnapshot.contains(strings.subtitles.downloads))
        #expect(candidateSnapshot.contains(strings.subtitles.fps))
        #expect(candidateSnapshot.contains("2024"))
        #expect(candidateSnapshot.contains("alice"))

        let frenchName = try #require(
            SubtitleLanguage.displayName(for: "fr", locale: AppLocale.en.foundationLocale)
        )
        #expect(host.press(label: frenchName))
        try await macHostedAXWait("language chip filters candidates") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Blue.Hour.FR.24")
                && snapshot.contains("Blue.Hour.FR.25")
                && !snapshot.contains("Blue.Hour.EN")
        }

        let previewLabel = "\(strings.subtitles.preview), Blue.Hour.FR.24"
        #expect(host.press(label: previewLabel))
        try await macHostedAXWait("preview failure shown") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/m1/subtitles/preview", method: "POST") == 1
                && snapshot.contains(strings.subtitles.previewFailed)
        }
        let previewRequest = try #require(
            log.requests(path: "/api/v1/items/m1/subtitles/preview", method: "POST").first
        )
        #expect(previewRequest.header("Authorization") == "Bearer token-1")
        let previewBody = macDetailJSONObject(previewRequest)
        #expect(Set(previewBody.keys) == [
            "provider", "provider_file_id", "language", "title", "release_name",
            "forced", "hearing_impaired",
        ])
        #expect(previewBody["provider"] as? String == "opensubtitles")
        #expect(previewBody["provider_file_id"] as? String == "file-fr-24")
        #expect(previewBody["language"] as? String == "fr")
        #expect(previewBody["title"] as? String == "French")
        #expect(previewBody["release_name"] as? String == "Blue.Hour.FR.24")
        #expect(previewBody["forced"] as? Bool == true)
        #expect(previewBody["hearing_impaired"] as? Bool == true)
        #expect(log.requests(path: "/api/v1/items/m1/subtitles/download").isEmpty)

        previewFails.set(false)
        let retryLabel = "\(strings.common.tryAgain), \(strings.subtitles.previewFailed)"
        try await macHostedAXWait("preview retry enabled") {
            host.press(label: retryLabel)
        }
        try await macHostedAXWait("readable preview loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Hello from preview")
                && snapshot.contains("00:01 --> 00:03")
                && !snapshot.contains("WEBVTT")
        }
        try await host.settle()
        #expect(log.count(path: "/api/v1/items/m1/subtitles/preview", method: "POST") == 2)
        #expect(log.requests(path: "/api/v1/items/m1/subtitles/download").isEmpty)

        let closePreviewLabel = "\(strings.common.close), \(strings.subtitles.preview)"
        #expect(host.press(label: closePreviewLabel))
        try await macHostedAXWait("preview closed") {
            !host.accessibilitySnapshot().contains("Hello from preview")
        }
    }

    @Test("subtitle sheet reports search states and download quota with refreshed tracks")
    func subtitleSearchStatesAndDownload() async throws {
        let log = MacDetailRequestLog()
        let searchPhase = MacDetailLocked(0)
        let candidatesJSON = "[" + [
            macDetailCandidateJSON(
                providerFileId: "file-ok",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.OK",
                forced: true,
                downloads: 1200,
                fps: 23.976,
                uploader: "alice",
                year: 2024
            ),
            macDetailCandidateJSON(
                providerFileId: "file-quota",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.Quota",
                downloads: 10,
                fps: 25
            ),
            macDetailCandidateJSON(
                providerFileId: "file-disabled",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.Disabled",
                downloads: 20,
                fps: 25
            ),
            macDetailCandidateJSON(
                providerFileId: "file-bad",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.Bad",
                downloads: 30,
                fps: 25
            ),
        ].joined(separator: ",") + "]"
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                return .init(json: "[]")
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles/search" {
                switch searchPhase.get() {
                case 0:
                    return .init(status: 404, json: #"{"code":"not_found","message":"no subtitles found"}"#)
                case 1:
                    return .init(status: 422, json: #"{"code":"unprocessable_entity","message":"disabled"}"#)
                case 2:
                    return .init(status: 400, json: #"{"code":"invalid_request","message":"busy"}"#)
                default:
                    return .init(json: candidatesJSON)
                }
            }
            if method == "POST", path == "/api/v1/items/m1/subtitles/download" {
                let body = macDetailJSONObject(request)
                let fileId = body["provider_file_id"] as? String ?? ""
                switch fileId {
                case "file-ok":
                    return .init(json: macDetailTrackJSON(
                        id: "downloaded-ok",
                        source: "downloaded",
                        language: "fr",
                        title: "Downloaded OK"
                    ))
                case "file-quota":
                    return .init(
                        status: 429,
                        json: #"{"code":"too_many_requests","message":"too many downloaded subtitles for this item"}"#
                    )
                case "file-disabled":
                    return .init(status: 422, json: #"{"code":"unprocessable_entity","message":"disabled"}"#)
                default:
                    return .init(status: 500, json: #"{"code":"internal_error","message":"download failed"}"#)
                }
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "Arrival",
                    itemFps: 23.976,
                    session: session
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 720, height: 1100)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macHostedAXWait("empty subtitle library loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.none)
                && snapshot.contains(strings.subtitles.findOnline)
        }
        try await host.settle()

        #expect(host.press(label: strings.subtitles.findOnline), "phase 0 press")
        try await macHostedAXWait("search no-results state") {
            host.accessibilitySnapshot().contains(strings.subtitles.noneFound)
                && log.count(path: "/api/v1/items/m1/subtitles/search") == 1
        }

        searchPhase.set(1)
        #expect(host.press(label: strings.subtitles.findOnline), "phase 1 press")
        try await macHostedAXWait("search disabled state") {
            host.accessibilitySnapshot().contains(strings.subtitles.disabled)
                && log.count(path: "/api/v1/items/m1/subtitles/search") == 2
        }

        searchPhase.set(2)
        #expect(host.press(label: strings.subtitles.findOnline), "phase 2 press")
        try await macHostedAXWait("search failure state") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.searchFailed)
                && snapshot.contains(strings.common.tryAgain)
                && log.count(path: "/api/v1/items/m1/subtitles/search") == 3
        }

        searchPhase.set(3)
        try await macHostedAXWait("search retry enabled") {
            host.press(label: strings.common.tryAgain)
        }
        try await macHostedAXWait("search results loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Blue.Hour.OK")
                && snapshot.contains("Blue.Hour.Quota")
                && snapshot.contains("Blue.Hour.Disabled")
                && snapshot.contains("Blue.Hour.Bad")
                && log.count(path: "/api/v1/items/m1/subtitles/search") == 4
        }
        try await host.settle()

        #expect(host.press(label: "\(strings.subtitles.download), Blue.Hour.OK"))
        try await macHostedAXWait("downloaded track appears immediately") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Downloaded OK")
                && snapshot.contains(strings.removeTrack("Downloaded OK"))
                && log.count(path: "/api/v1/items/m1/subtitles/download", method: "POST") == 1
        }
        let downloadRequest = try #require(
            log.requests(path: "/api/v1/items/m1/subtitles/download", method: "POST").first
        )
        #expect(downloadRequest.header("Authorization") == "Bearer token-1")
        let downloadBody = macDetailJSONObject(downloadRequest)
        #expect(Set(downloadBody.keys) == [
            "provider", "provider_file_id", "language", "title", "release_name",
            "forced", "hearing_impaired",
        ])
        #expect(downloadBody["provider_file_id"] as? String == "file-ok")
        #expect(downloadBody["language"] as? String == "fr")
        #expect(downloadBody["title"] as? String == "French")
        #expect(downloadBody["release_name"] as? String == "Blue.Hour.OK")
        #expect(downloadBody["forced"] as? Bool == true)
        #expect(downloadBody["hearing_impaired"] as? Bool == false)

        #expect(host.press(label: "\(strings.subtitles.download), Blue.Hour.Quota"))
        try await macHostedAXWait("download quota feedback shown") {
            host.accessibilitySnapshot().contains(strings.subtitles.quotaExceeded)
                && log.count(path: "/api/v1/items/m1/subtitles/download", method: "POST") == 2
        }

        #expect(host.press(label: "\(strings.subtitles.download), Blue.Hour.Disabled"))
        try await macHostedAXWait("download disabled feedback shown") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.disabled)
                && !snapshot.contains(strings.subtitles.quotaExceeded)
        }

        #expect(host.press(label: "\(strings.subtitles.download), Blue.Hour.Bad"))
        try await macHostedAXWait("download failure feedback shown") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.downloadFailed)
                && log.count(path: "/api/v1/items/m1/subtitles/download", method: "POST") == 4
        }
        try await host.settle()
        let finalSnapshot = host.accessibilitySnapshot()
        #expect(finalSnapshot.contains("Downloaded OK"))
        #expect(finalSnapshot.contains(strings.removeTrack("Downloaded OK")))
    }

    @Test("subtitle sheet confirms deletion, reports failures and refreshes tracks")
    func subtitleConfirmedDeletion() async throws {
        let log = MacDetailRequestLog()
        let trackIds = MacDetailLocked(["embedded", "downloaded-a", "downloaded-b"])
        let deleteFails = MacDetailLocked(false)
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                let tracks = trackIds.get().map { id -> String in
                    switch id {
                    case "embedded":
                        return macDetailTrackJSON(
                            id: "embedded",
                            source: "embedded",
                            language: "en",
                            title: "Embedded"
                        )
                    case "downloaded-a":
                        return macDetailTrackJSON(
                            id: "downloaded-a",
                            source: "downloaded",
                            language: "en",
                            title: "Downloaded A"
                        )
                    default:
                        return macDetailTrackJSON(
                            id: "downloaded-b",
                            source: "downloaded",
                            language: "en",
                            title: "Downloaded B"
                        )
                    }
                }.joined(separator: ",")
                return .init(json: "[\(tracks)]")
            }
            if method == "DELETE", path.hasPrefix("/api/v1/items/m1/subtitles/") {
                if deleteFails.get() {
                    return .init(
                        status: 422,
                        json: #"{"code":"unprocessable_entity","message":"cannot delete"}"#
                    )
                }
                let trackId = String(path.split(separator: "/").last ?? "")
                trackIds.mutate { $0.removeAll { $0 == trackId } }
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "Arrival",
                    itemFps: nil,
                    session: session
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 720, height: 1100)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macHostedAXWait("downloaded subtitle tracks loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Downloaded A")
                && snapshot.contains("Downloaded B")
                && snapshot.contains(strings.removeTrack("Downloaded A"))
                && snapshot.contains(strings.removeTrack("Downloaded B"))
        }
        try await host.settle()

        #expect(host.press(label: strings.removeTrack("Downloaded A")))
        try await macHostedAXWait("removal confirmation shown") {
            host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        #expect(log.requests(path: "/api/v1/items/m1/subtitles/downloaded-a", method: "DELETE").isEmpty)
        _ = host.pressInAnyWindow(label: strings.collections.cancel)
        try await macHostedAXWait("removal confirmation cancelled") {
            !host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        #expect(host.accessibilitySnapshot().contains("Downloaded A"))
        #expect(log.requests(path: "/api/v1/items/m1/subtitles/downloaded-a", method: "DELETE").isEmpty)

        #expect(host.press(label: strings.removeTrack("Downloaded A")))
        try await macHostedAXWait("second removal confirmation shown") {
            host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        _ = host.pressInAnyWindow(label: strings.subtitles.remove)
        try await macHostedAXWait("downloaded track removed") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/m1/subtitles/downloaded-a", method: "DELETE") == 1
                && !snapshot.contains("Downloaded A")
                && !snapshot.contains(strings.removeTrack("Downloaded A"))
                && snapshot.contains("Embedded")
        }
        let deleteA = try #require(
            log.requests(path: "/api/v1/items/m1/subtitles/downloaded-a", method: "DELETE").first
        )
        #expect(deleteA.header("Authorization") == "Bearer token-1")
        try await macHostedAXWait("confirmation closed after delete") {
            !host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }

        deleteFails.set(true)
        #expect(host.press(label: strings.removeTrack("Downloaded B")))
        try await macHostedAXWait("failure removal confirmation shown") {
            host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        _ = host.pressInAnyWindow(label: strings.subtitles.remove)
        try await macHostedAXWait("delete failure keeps track") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.removeFailed)
                && snapshot.contains("Downloaded B")
                && snapshot.contains(strings.removeTrack("Downloaded B"))
                && log.count(path: "/api/v1/items/m1/subtitles/downloaded-b", method: "DELETE") == 1
        }
        try await macHostedAXWait("failure confirmation closed") {
            !host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }

        deleteFails.set(false)
        #expect(host.press(label: strings.removeTrack("Downloaded B")))
        try await macHostedAXWait("retry removal confirmation shown") {
            host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        _ = host.pressInAnyWindow(label: strings.subtitles.remove)
        try await macHostedAXWait("deleted track refreshed and failure cleared") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/m1/subtitles/downloaded-b", method: "DELETE") == 2
                && !snapshot.contains("Downloaded B")
                && !snapshot.contains(strings.subtitles.removeFailed)
                && snapshot.contains("Embedded")
        }
        #expect(trackIds.get() == ["embedded"])
    }

    @Test("subtitle sheet expires the current session once and retired sessions stay idle")
    func subtitleSessionFence() async throws {
        let strings = AppStrings.forLocale(.en)
        let log = MacDetailRequestLog()
        let currentStub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                return .init(json: "[]")
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles/search" {
                return .init(status: 401, json: macDetailUnauthorizedJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await currentStub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: currentStub)
        do {
            let host = MacHostedAXHost(
                root: macDetailRoot(
                    MacSubtitleManagementSheet(
                        itemId: "m1",
                        itemTitle: "Arrival",
                        itemFps: nil,
                        session: session
                    ),
                    sessionStore: sessionStore
                ),
                size: CGSize(width: 720, height: 800)
            )
            defer { host.tearDown() }

            try await macHostedAXWait("sheet ready for expiry") {
                let snapshot = host.accessibilitySnapshot()
                return snapshot.contains(strings.subtitles.none)
                    && snapshot.contains(strings.subtitles.findOnline)
            }
            #expect(host.press(label: strings.subtitles.findOnline))
            try await macHostedAXWait("subtitle search 401 expires session") {
                sessionStore.currentSession == nil && sessionStore.notice != nil
            }
            #expect(log.count(path: "/api/v1/items/m1/subtitles/search") == 1)
            _ = host.press(label: strings.subtitles.findOnline)
            try await Task.sleep(for: .milliseconds(80))
            #expect(log.count(path: "/api/v1/items/m1/subtitles/search") == 1)
        }

        let staleLog = MacDetailRequestLog()
        let loginJSON = #"{"token":"token-2","user":{"id":"u2","username":"other","display_name":"Other","is_admin":false,"profile":{"id":"profile-u2","display_name":"Other","kind":"standard"}}}"#
        let staleStub = MacDetailStubSession { request in
            staleLog.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/auth/login" {
                return .init(json: loginJSON)
            }
            if path == "/api/v1/items/m1/subtitles" {
                return .init(status: 401, json: macDetailUnauthorizedJSON)
            }
            if path == "/api/v1/items/m1/subtitles/search" {
                return .init(status: 401, json: macDetailUnauthorizedJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await staleStub.invalidate() }
        let (staleStore, staleSession) = try macDetailSession(stub: staleStub)
        _ = try await staleStore.signIn(
            serverAddress: macDetailBaseURLString,
            username: "other",
            password: "secret"
        )
        let active = try #require(staleStore.currentSession)
        #expect(active.id != staleSession.id)

        let staleHost = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "Arrival",
                    itemFps: nil,
                    session: staleSession
                ),
                sessionStore: staleStore
            ),
            size: CGSize(width: 720, height: 800)
        )
        defer { staleHost.tearDown() }
        try await macHostedAXWait("retired sheet remains mounted") {
            staleHost.accessibilitySnapshot().contains(strings.subtitles.available)
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(staleHost.press(label: strings.subtitles.findOnline))
        try await Task.sleep(for: .milliseconds(100))
        #expect(staleLog.requests(path: "/api/v1/items/m1/subtitles").isEmpty)
        #expect(staleLog.requests(path: "/api/v1/items/m1/subtitles/search").isEmpty)
        #expect(staleStore.currentSession?.id == active.id)
    }

    @Test("Arabic subtitle sheet keeps localized controls usable at accessibility sizes")
    func subtitleArabicAccessibilityLayout() async throws {
        let log = MacDetailRequestLog()
        let candidateJSON = "[" + macDetailCandidateJSON(
            providerFileId: "file-ar",
            language: "ar",
            title: "العربية",
            releaseName: "فيلم.العربية",
            hearingImpaired: true,
            forced: true,
            downloads: 1200,
            fps: 23.976,
            uploader: "راوي",
            year: 2024
        ) + "]"
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                let tracks = [
                    macDetailTrackJSON(
                        id: "downloaded-ar",
                        source: "downloaded",
                        language: "ar",
                        title: "العربية"
                    ),
                    macDetailTrackJSON(
                        id: "embedded-en",
                        source: "embedded",
                        language: "en",
                        title: "English",
                        format: "hdmv_pgs_subtitle",
                        servable: false,
                        forced: true,
                        hearingImpaired: true
                    ),
                ].joined(separator: ",")
                return .init(json: "[\(tracks)]")
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles/search" {
                return .init(json: candidateJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "الوصول",
                    itemFps: 23.976,
                    session: session
                )
                .environment(\.dynamicTypeSize, .accessibility3),
                sessionStore: sessionStore,
                locale: .ar
            ),
            size: CGSize(width: 760, height: 1400)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.ar)
        let deleteLabel = strings.removeTrack("العربية")

        try await macHostedAXWait("Arabic subtitle sheet loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.available)
                && snapshot.contains(strings.subtitles.heading)
                && snapshot.contains(strings.subtitles.findOnline)
                && snapshot.contains(strings.subtitles.creditPrefix)
                && snapshot.contains(strings.subtitles.creditLinkLabel)
                && snapshot.contains("العربية")
                && snapshot.contains("English")
                && snapshot.contains(strings.subtitles.forced)
                && snapshot.contains(strings.subtitles.sdH)
                && snapshot.contains(strings.subtitles.notSupported)
                && snapshot.contains(deleteLabel)
        }
        try await host.settle()
        let deleteFrame = try #require(host.frame(label: deleteLabel))
        #expect(deleteFrame.width >= 44)
        #expect(deleteFrame.height >= 44)

        #expect(host.press(label: strings.subtitles.findOnline))
        let previewLabel = "\(strings.subtitles.preview), فيلم.العربية"
        let downloadLabel = "\(strings.subtitles.download), فيلم.العربية"
        try await macHostedAXWait("Arabic candidate actions laid out") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("فيلم.العربية")
                && host.frame(label: previewLabel) != nil
                && host.frame(label: downloadLabel) != nil
        }
        try await host.settle()
        let previewFrame = try #require(host.frame(label: previewLabel))
        let downloadFrame = try #require(host.frame(label: downloadLabel))
        let window = try #require(host.windowFrame())
        #expect(previewFrame.height >= 44)
        #expect(downloadFrame.height >= 44)
        #expect(downloadFrame.minY >= previewFrame.maxY - 1)
        for frame in [previewFrame, downloadFrame] {
            #expect(frame.minX >= window.minX - 1)
            #expect(frame.maxX <= window.maxX + 1)
        }
    }
}

