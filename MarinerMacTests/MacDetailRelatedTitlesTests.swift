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

// MARK: - Related-title fixtures

private func macDetailOptionalJSONString(_ value: String?) -> String {
    value.map { "\"\($0)\"" } ?? "null"
}

private func macDetailBrowsePageJSON(entries: [String], limit: Int = 24) -> String {
    let items = entries.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(entries.count),"offset":0,"limit":\#(limit),"next_cursor":null}"#
}

private func macDetailMovieEntryJSON(
    id: String,
    title: String,
    year: Int = 2022,
    posterUrl: String? = nil
) -> String {
    let poster = macDetailOptionalJSONString(posterUrl)
    return #"{"kind":"movie","item":{"id":"\#(id)","library_id":"movies","title":"\#(title)","year":\#(year),"poster_url":\#(poster),"favorited":false}}"#
}

private func macDetailShowEntryJSON(
    id: String,
    title: String,
    year: Int = 2021,
    posterUrl: String? = nil
) -> String {
    let show = macDetailShowSummaryJSON(
        id: id,
        title: title,
        year: year,
        posterUrl: posterUrl
    )
    return #"{"kind":"tv","show":\#(show),"seasons":[]}"#
}

private func macDetailShowSummaryJSON(
    id: String,
    title: String,
    year: Int? = nil,
    posterUrl: String? = nil
) -> String {
    let yearJSON = year.map(String.init) ?? "null"
    let poster = macDetailOptionalJSONString(posterUrl)
    return #"{"id":"\#(id)","library_id":"shows","title":"\#(title)","year":\#(yearJSON),"poster_url":\#(poster)}"#
}

private func macDetailGenreMovieJSON(
    id: String,
    title: String,
    genreId: String = "g1"
) -> String {
    """
    {"id":"\(id)","library_id":"movies","title":"\(title)","year":2021,"poster_url":"/poster-\(id).jpg","favorited":false,"genres":[{"id":"\(genreId)","name":"Drama","key":"drama"}]}
    """
}

// MARK: - Related titles

@Suite("Mac detail related titles", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDetailRelatedTitlesTests {
    private let hostSize = CGSize(width: 1180, height: 1800)

    @Test("item related movies load authenticated art, filter inapplicable kinds and navigate")
    func itemRelatedMovies() async throws {
        let log = MacDetailRequestLog()
        let strings = AppStrings.forLocale(.en)
        let locale = AppLocale.en.foundationLocale
        let relatedPage = macDetailBrowsePageJSON(entries: [
            macDetailMovieEntryJSON(
                id: "m2",
                title: "Arrival Two",
                year: 2022,
                posterUrl: "/poster-m2.jpg"
            ),
            macDetailMovieEntryJSON(
                id: "m1",
                title: "Arrival",
                year: 2021,
                posterUrl: "/poster-m1.jpg"
            ),
            macDetailShowEntryJSON(
                id: "s9",
                title: "Not A Movie",
                year: 2020,
                posterUrl: "/poster-s9.jpg"
            ),
            macDetailMovieEntryJSON(
                id: "m3",
                title: "Arrival Three",
                year: 2023,
                posterUrl: "/missing-m3.jpg"
            ),
            #"{"kind":"music","item":{"id":"song-1","library_id":"music","title":"Song","album_id":"a1","favorited":false}}"#,
        ])
        let art = macDetailSyntheticPNG(width: 240, height: 360, seed: 4)
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailGenreMovieJSON(id: "m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(json: relatedPage)
            }
            if method == "GET", path == "/poster-m2.jpg" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "image/png"],
                    body: art
                )
            }
            if method == "GET", path == "/missing-m3.jpg" {
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
            if method == "GET", path == "/api/v1/items/m2" {
                return .init(json: macDetailMovieJSON("m2", title: "Arrival Two"))
            }
            if method == "GET", path == "/api/v1/items/m2/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let loader = MacArtworkLoader(
            namespace: session.client.cacheNamespace,
            waitForRetry: { _ in }
        )
        let pathModel = MacDetailPathModel(path: [.item("m1")])
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacDetailTestRoutes(
                    session: session,
                    refreshRevision: 0,
                    pathModel: pathModel
                ),
                sessionStore: sessionStore,
                loader: loader
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        try await macHostedAXWait("item detail and related movies loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Arrival")
                && snapshot.contains(strings.detail.related)
                && snapshot.contains("Arrival Two")
                && snapshot.contains("Arrival Three")
                && log.count(path: "/api/v1/browse", method: "POST") == 1
                && log.count(path: "/poster-m2.jpg") == 1
        }
        try await host.settle()
        let browseRequest = try #require(
            log.requests(path: "/api/v1/browse", method: "POST").first
        )
        #expect(browseRequest.header("Authorization") == "Bearer token-1")
        let browseBody = macDetailJSONObject(browseRequest)
        let scope = try #require(browseBody["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "genre")
        #expect(scope["id"] as? String == "g1")
        #expect(browseBody["limit"] as? Int == 24)
        let posterRequest = try #require(log.requests(path: "/poster-m2.jpg").first)
        #expect(posterRequest.header("Authorization") == "Bearer token-1")
        let posterKey = MacArtworkKey(
            namespace: session.client.cacheNamespace,
            path: "/poster-m2.jpg",
            rendition: .poster
        )
        try await macHostedAXWait("authenticated related poster decoded") {
            loader.cachedImage(for: posterKey) != nil
        }
        let m2Label = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(
                id: "m2",
                kind: .movie,
                title: "Arrival Two",
                year: 2022,
                posterUrl: "/poster-m2.jpg"
            ),
            strings: strings,
            locale: locale
        ).accessibilityLabel
        let selfLabel = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(id: "m1", kind: .movie, title: "Arrival", year: 2021),
            strings: strings,
            locale: locale
        ).accessibilityLabel
        let showLabel = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(id: "s9", kind: .show, title: "Not A Movie", year: 2020),
            strings: strings,
            locale: locale
        ).accessibilityLabel
        #expect(host.frame(label: m2Label) != nil)
        #expect(host.frame(label: selfLabel) == nil)
        #expect(host.frame(label: showLabel) == nil)
        #expect(!host.accessibilitySnapshot().contains("Song"))
        #expect(log.requests(path: "/missing-m3.jpg").count == 1)
        let missingKey = MacArtworkKey(
            namespace: session.client.cacheNamespace,
            path: "/missing-m3.jpg",
            rendition: .card
        )
        #expect(loader.cachedImage(for: missingKey) == nil)

        #expect(host.press(label: m2Label))
        try await macHostedAXWait("related movie detail pushed") {
            pathModel.path == [.item("m1"), .item("m2")]
                && log.count(path: "/api/v1/items/m2") == 1
                && host.accessibilitySnapshot().contains("Arrival Two")
        }
        try await host.settle()
        pathModel.path.removeLast()
        try await macHostedAXWait("back returns to related item detail") {
            pathModel.path == [.item("m1")]
                && host.accessibilitySnapshot().contains(strings.detail.related)
        }
    }

    @Test("show and season detail load related shows and open the selected show")
    func showAndSeasonRelatedShows() async throws {
        let strings = AppStrings.forLocale(.en)
        let locale = AppLocale.en.foundationLocale
        let showsJSON = "[" + [
            macDetailShowSummaryJSON(
                id: "s1",
                title: "Harbor Lights",
                year: 2020,
                posterUrl: "/poster-s1.jpg"
            ),
            macDetailShowSummaryJSON(
                id: "s2",
                title: "Tide Harbor",
                year: 2021,
                posterUrl: "/poster-s2.jpg"
            ),
            macDetailShowSummaryJSON(
                id: "s3",
                title: "Third Show",
                year: 2019,
                posterUrl: nil
            ),
        ].joined(separator: ",") + "]"
        let art = macDetailSyntheticPNG(width: 240, height: 360, seed: 7)
        let tideLabel = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(
                id: "s2",
                kind: .show,
                title: "Tide Harbor",
                year: 2021,
                posterUrl: "/poster-s2.jpg"
            ),
            strings: strings,
            locale: locale
        ).accessibilityLabel
        let currentLabel = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(
                id: "s1",
                kind: .show,
                title: "Harbor Lights",
                year: 2020,
                posterUrl: "/poster-s1.jpg"
            ),
            strings: strings,
            locale: locale
        ).accessibilityLabel

        let showLog = MacDetailRequestLog()
        let showStub = MacDetailStubSession { request in
            showLog.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/shows/s1" {
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            }
            if method == "GET", path == "/api/v1/shows/s2" {
                return .init(json: macDetailShowJSON(
                    "s2",
                    title: "Tide Harbor",
                    seasons: []
                ))
            }
            if method == "GET", path == "/api/v1/shows" {
                return .init(json: showsJSON)
            }
            if method == "GET", path == "/poster-s2.jpg" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "image/png"],
                    body: art
                )
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await showStub.invalidate() }
        let (showStore, showSession) = try macDetailSession(stub: showStub)
        let showLoader = MacArtworkLoader(
            namespace: showSession.client.cacheNamespace,
            waitForRetry: { _ in }
        )
        let showPath = MacDetailPathModel(path: [.show("s1")])
        let showHost = MacHostedAXHost(
            root: macDetailRoot(
                MacDetailTestRoutes(
                    session: showSession,
                    refreshRevision: 0,
                    pathModel: showPath
                ),
                sessionStore: showStore,
                loader: showLoader
            ),
            size: hostSize
        )
        defer { showHost.tearDown() }

        try await macHostedAXWait("show related titles loaded") {
            let snapshot = showHost.accessibilitySnapshot()
            return snapshot.contains("Harbor Lights")
                && snapshot.contains(strings.detail.related)
                && snapshot.contains("Tide Harbor")
                && snapshot.contains("Third Show")
                && showLog.count(path: "/api/v1/shows") == 1
                && showLog.count(path: "/poster-s2.jpg") == 1
        }
        try await showHost.settle()
        let listRequest = try #require(showLog.requests(path: "/api/v1/shows").first)
        #expect(listRequest.query["library_id"] == "shows")
        #expect(listRequest.query["limit"] == "21")
        #expect(listRequest.header("Authorization") == "Bearer token-1")
        let posterRequest = try #require(showLog.requests(path: "/poster-s2.jpg").first)
        #expect(posterRequest.header("Authorization") == "Bearer token-1")
        #expect(showHost.frame(label: tideLabel) != nil)
        #expect(showHost.frame(label: currentLabel) == nil)

        #expect(showHost.press(label: tideLabel))
        try await macHostedAXWait("related show detail pushed") {
            showPath.path == [.show("s1"), .show("s2")]
                && showLog.count(path: "/api/v1/shows/s2") == 1
                && showHost.accessibilitySnapshot().contains("Tide Harbor")
        }
        try await macHostedAXWait("related rail refreshes for the new current show") {
            showHost.frame(label: currentLabel) != nil
                && showHost.frame(label: tideLabel) == nil
                && showLog.count(path: "/api/v1/shows") == 2
        }

        let seasonLog = MacDetailRequestLog()
        let seasonStub = MacDetailStubSession { request in
            seasonLog.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/seasons/sea1" {
                return .init(json: macDetailSeasonJSON(
                    "sea1",
                    showTitle: "Harbor Lights",
                    name: "Season One"
                ))
            }
            if method == "GET", path == "/api/v1/seasons/sea1/items" {
                return .init(json: macDetailEpisodesPageJSON(
                    offset: 0,
                    limit: 20,
                    total: 0,
                    episodes: []
                ))
            }
            if method == "GET", path == "/api/v1/shows/s1" {
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            }
            if method == "GET", path == "/api/v1/shows/s2" {
                return .init(json: macDetailShowJSON(
                    "s2",
                    title: "Tide Harbor",
                    seasons: []
                ))
            }
            if method == "GET", path == "/api/v1/shows" {
                return .init(json: showsJSON)
            }
            if method == "GET", path == "/poster-s2.jpg" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "image/png"],
                    body: art
                )
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await seasonStub.invalidate() }
        let (seasonStore, seasonSession) = try macDetailSession(stub: seasonStub)
        let seasonPath = MacDetailPathModel(path: [.season("sea1")])
        let seasonHost = MacHostedAXHost(
            root: macDetailRoot(
                MacDetailTestRoutes(
                    session: seasonSession,
                    refreshRevision: 0,
                    pathModel: seasonPath
                ),
                sessionStore: seasonStore
            ),
            size: hostSize
        )
        defer { seasonHost.tearDown() }

        try await macHostedAXWait("season related titles loaded") {
            let snapshot = seasonHost.accessibilitySnapshot()
            return snapshot.contains("Season One")
                && snapshot.contains(strings.detail.related)
                && snapshot.contains("Tide Harbor")
                && seasonLog.count(path: "/api/v1/shows/s1") == 1
                && seasonLog.count(path: "/api/v1/shows") == 1
        }
        try await seasonHost.settle()
        let seasonListRequest = try #require(seasonLog.requests(path: "/api/v1/shows").first)
        #expect(seasonListRequest.query["library_id"] == "shows")
        #expect(seasonListRequest.query["limit"] == "21")
        #expect(seasonHost.frame(label: tideLabel) != nil)

        #expect(seasonHost.press(label: tideLabel))
        try await macHostedAXWait("season related show detail pushed") {
            seasonPath.path == [.season("sea1"), .show("s2")]
                && seasonLog.count(path: "/api/v1/shows/s2") == 1
                && seasonHost.accessibilitySnapshot().contains("Tide Harbor")
        }
    }

    @Test("related titles keep failures retryable and hide empty or inapplicable rows")
    func relatedFailureRetryAndEmptyRows() async throws {
        let strings = AppStrings.forLocale(.en)
        let phase = MacDetailLocked(0)
        let log = MacDetailRequestLog()
        let relatedPage = macDetailBrowsePageJSON(entries: [
            macDetailMovieEntryJSON(
                id: "m2",
                title: "After Retry",
                year: 2022,
                posterUrl: nil
            ),
        ])
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailGenreMovieJSON(id: "m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                if phase.get() == 0 {
                    return .init(
                        status: 500,
                        json: #"{"code":"internal_error","message":"Related failed"}"#
                    )
                }
                return .init(json: relatedPage)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        try await macHostedAXWait("related failure shown inline") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.detail.related)
                && snapshot.contains(strings.errors.serverFailure)
                && snapshot.contains(strings.common.tryAgain)
                && log.count(path: "/api/v1/browse", method: "POST") == 1
        }
        try await host.settle()
        phase.set(1)
        try await macHostedAXWait("related retry enabled") {
            host.press(label: strings.common.tryAgain)
        }
        try await macHostedAXWait("related titles recovered after retry") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("After Retry")
                && !snapshot.contains(strings.errors.serverFailure)
                && !snapshot.contains(strings.common.tryAgain)
                && log.count(path: "/api/v1/browse", method: "POST") == 2
        }

        let emptyLog = MacDetailRequestLog()
        let emptyStub = MacDetailStubSession { request in
            emptyLog.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/e1" {
                return .init(json: macDetailMovieJSON("e1", title: "No Genre Film"))
            }
            if method == "GET", path == "/api/v1/items/e1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await emptyStub.invalidate() }
        let (emptyStore, emptySession) = try macDetailSession(stub: emptyStub)
        let noGenreHost = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "e1", session: emptySession, refreshRevision: 0),
                sessionStore: emptyStore
            ),
            size: hostSize
        )
        defer { noGenreHost.tearDown() }
        try await macHostedAXWait("item without genres loaded") {
            noGenreHost.accessibilitySnapshot().contains("No Genre Film")
        }
        try await noGenreHost.settle()
        #expect(!noGenreHost.accessibilitySnapshot().contains(strings.detail.related))
        #expect(emptyLog.requests(path: "/api/v1/browse", method: "POST").isEmpty)

        let emptyPageLog = MacDetailRequestLog()
        let emptyPageStub = MacDetailStubSession { request in
            emptyPageLog.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/e2" {
                return .init(json: macDetailGenreMovieJSON(id: "e2", title: "Empty Related Film"))
            }
            if method == "GET", path == "/api/v1/items/e2/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(json: macDetailEmptyBrowsePageJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await emptyPageStub.invalidate() }
        let (emptyPageStore, emptyPageSession) = try macDetailSession(stub: emptyPageStub)
        let emptyHost = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "e2", session: emptyPageSession, refreshRevision: 0),
                sessionStore: emptyPageStore
            ),
            size: hostSize
        )
        defer { emptyHost.tearDown() }
        try await macHostedAXWait("empty related page requested") {
            emptyHost.accessibilitySnapshot().contains("Empty Related Film")
                && emptyPageLog.count(path: "/api/v1/browse", method: "POST") == 1
        }
        try await emptyHost.settle()
        let emptySnapshot = emptyHost.accessibilitySnapshot()
        #expect(!emptySnapshot.contains(strings.detail.related))
        #expect(!emptySnapshot.contains(strings.common.tryAgain))
    }

    @Test("related 401 expires the current session and retired clients stay idle")
    func relatedSessionFence() async throws {
        let log = MacDetailRequestLog()
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailGenreMovieJSON(id: "m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(status: 401, json: macDetailUnauthorizedJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }
        try await macHostedAXWait("related 401 expires current session") {
            sessionStore.currentSession == nil && sessionStore.notice != nil
        }
        #expect(log.count(path: "/api/v1/browse", method: "POST") == 1)

        let retiredLog = MacDetailRequestLog()
        let retiredStub = MacDetailStubSession { request in
            retiredLog.append(request)
            return .init(status: 401, json: macDetailUnauthorizedJSON)
        }
        defer { await retiredStub.invalidate() }
        let (retiredStore, retiredSession) = try macDetailSession(stub: retiredStub)
        retiredStore.handleUnauthorized(for: retiredSession.client)
        #expect(retiredStore.currentSession == nil)
        let retiredItem = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            genres: [GenreSummary(id: "g1", name: "Drama")]
        )
        let retiredHost = MacHostedAXHost(
            root: macDetailRoot(
                MacRelatedTitlesSection(
                    source: .item(retiredItem),
                    client: retiredSession.client
                ),
                sessionStore: retiredStore
            ),
            size: CGSize(width: 800, height: 400)
        )
        defer { retiredHost.tearDown() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(retiredLog.requests.isEmpty)
    }

    @Test("Arabic related rail renders localized cards at accessibility sizes")
    func relatedArabicAccessibilityLayout() async throws {
        let log = MacDetailRequestLog()
        let itemJSON = #"{"id":"m1","library_id":"movies","title":"الوصول","year":2021,"favorited":false,"genres":[{"id":"g1","name":"Drama","key":"drama"}]}"#
        let relatedPage = macDetailBrowsePageJSON(entries: [
            macDetailMovieEntryJSON(
                id: "m2",
                title: "فيلم ذو صلة",
                year: 2022,
                posterUrl: nil
            ),
            macDetailMovieEntryJSON(
                id: "m3",
                title: "فيلم آخر",
                year: 2023,
                posterUrl: nil
            ),
        ])
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: itemJSON)
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(json: relatedPage)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0)
                    .environment(\.dynamicTypeSize, .accessibility3),
                sessionStore: sessionStore,
                locale: .ar
            ),
            size: hostSize
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.ar)

        try await macHostedAXWait("Arabic related rail loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("الوصول")
                && snapshot.contains(strings.detail.related)
                && snapshot.contains("فيلم ذو صلة")
                && snapshot.contains("فيلم آخر")
        }
        try await host.settle()
        let cardFrame = try #require(host.frame(containing: "فيلم ذو صلة"))
        let window = try #require(host.windowFrame())
        #expect(cardFrame.height >= 44)
        #expect(cardFrame.width >= 44)
        #expect(cardFrame.minX >= window.minX - 1)
        #expect(cardFrame.maxX <= window.maxX + 1)
        #expect(log.count(path: "/api/v1/browse", method: "POST") == 1)
    }
}
