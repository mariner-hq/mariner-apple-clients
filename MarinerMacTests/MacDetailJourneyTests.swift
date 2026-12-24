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

// MARK: - Detail-specific fixtures

private let macDetailKidUser = User(
    id: "u2",
    username: "kid",
    displayName: "Kid",
    isAdmin: false,
    profile: UserProfile(id: "p2", displayName: "Kid", kind: "kid")
)

private func macDetailEpisodeJSON(
    _ id: String,
    title: String,
    number: Int,
    missing: Int? = nil,
    rating: String? = "TV-14",
    runtime: Int? = 47,
    overview: String? = "An episode overview."
) -> String {
    var fields = [
        "\"id\":\"\(id)\"",
        "\"library_id\":\"shows\"",
        "\"title\":\"\(title)\"",
        "\"episode_number\":\(number)",
        "\"season_number\":1",
        "\"show_title\":\"Harbor Lights\"",
        "\"season_id\":\"sea1\"",
        "\"favorited\":false",
    ]
    if let missing { fields.append("\"missing_since\":\(missing)") }
    if let rating { fields.append("\"content_rating\":\"\(rating)\"") }
    if let runtime { fields.append("\"runtime\":\(runtime)") }
    if let overview { fields.append("\"overview\":\"\(overview)\"") }
    return "{" + fields.joined(separator: ",") + "}"
}

private func macDetailRichItemJSON(title: String, overview: String) -> String {
    """
    {"id":"m1","library_id":"movies","title":"\(title)","year":2016,"overview":"\(overview)","poster_url":"/synthetic/poster.jpg","backdrop_url":"/synthetic/backdrop.jpg","favorited":false,"content_rating":"PG-13","runtime":116,"genres":[{"id":"g1","name":"Drama","key":"drama"},{"id":"g2","name":"Science Fiction","key":"science_fiction"}],"cast":[{"id":"c1","person_id":"p1","name":"Ada Rivera","character_name":"Linguist"},{"id":"c2","person_id":"p2","name":"Tomas Vale","character_name":"Physicist"}],"crew":[{"id":"cr1","person_id":"p3","name":"Nora Chen","job":"Director"}],"trailers":[]}
    """
}

private let macDetailHomeJSON = """
{
  "libraries": [
    {"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},
    {"id":"shows","name":"Shows","type":"tv","path":"/media/tv","scan_status":"idle","item_count":2}
  ],
  "featured": [
    {"kind":"movie","item":{"id":"beacon","library_id":"movies","title":"Beacon","year":2019,"favorited":false}},
    {"kind":"tv","show":{"id":"harbor","library_id":"shows","title":"Harbor Lights","year":2020},"episode_count":2}
  ],
  "continue_watching": [
    {"id":"voyage","library_id":"movies","title":"The Long Voyage","year":2021,"overview":"A quiet crossing.","position_seconds":1500,"duration_seconds":3600,"content_rating":"PG-13","runtime":120,"favorited":false},
    {"id":"gone","library_id":"movies","title":"Gone","missing_since":1700000000,"position_seconds":30,"duration_seconds":120,"favorited":false},
    {"id":"second","library_id":"movies","title":"Second","position_seconds":10,"duration_seconds":100,"favorited":false}
  ],
  "up_next": [
    {"id":"next","library_id":"shows","title":"Episode 2","episode_number":2,"season_number":1,"show_title":"Harbor Lights","favorited":false},
    {"id":"next-gone","library_id":"shows","title":"Next Gone","episode_number":3,"season_number":1,"show_title":"Harbor Lights","missing_since":1700000000,"favorited":false}
  ],
  "favorites": [
    {"id":"beacon-fav","library_id":"movies","title":"Beacon","year":2019,"favorited":true}
  ],
  "recently_added": [
    {"library":{"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},"recently_added":[
      {"kind":"movie","item":{"id":"beacon","library_id":"movies","title":"Beacon","year":2019,"favorited":false}}
    ]}
  ]
}
"""

// MARK: - Session and notification helpers

@MainActor
private final class MacDetailRecorder {
    private(set) var played: [MediaItem] = []
    private(set) var playedOnline: [MediaItem] = []
    private(set) var downloaded: [MediaItem] = []
    private(set) var opened: [MacMediaTarget] = []

    func recordPlay(_ item: MediaItem) {
        played.append(item)
    }

    func recordPlayOnline(_ item: MediaItem) {
        playedOnline.append(item)
    }

    func recordDownload(_ item: MediaItem) {
        downloaded.append(item)
    }

    func recordOpen(_ target: MacMediaTarget) {
        opened.append(target)
    }
}

private final class MacDetailCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.withLock { storage }
    }

    func increment() {
        lock.withLock { storage += 1 }
    }
}

private struct MacDetailNotificationProbe: View {
    let counter: MacDetailCounter

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onReceive(NotificationCenter.default.publisher(for: .homeFeedDidChange)) { _ in
                counter.increment()
            }
    }
}

// MARK: - Hosted journey tests

@Suite("Mac detail watch journey", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDetailJourneyTests {
    private let hostSize = CGSize(width: 1180, height: 1000)

    @Test("Credit disclosures independently reveal the last billed people and reset for a new title")
    func creditDisclosures() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: macDetailBaseURLString)))
        let cast = (1...9).map { CastSummary(id: "c\($0)", personId: "p\($0)", name: "Actor \($0)") }
        let crew = (1...7).map { CrewSummary(id: "j\($0)", personId: "p\($0)", name: "Crew \($0)", job: "Editor") }
        for locale in AppLocale.allCases {
            let detail = AppStrings.forLocale(locale).detail
            let castHeader = "credits.cast.header"
            let crewHeader = "credits.crew.header"
            let host = MacHostedAXHost(
                root: CreditDisclosureFixture(cast: cast, crew: crew, client: client)
                    .environment(\.locale, locale.foundationLocale)
                    .environment(\.layoutDirection, locale == .ar ? .rightToLeft : .leftToRight)
                    .modifier(MacEasyReadingModifier(enabled: locale == .ar)),
                size: hostSize
            )
            defer { host.tearDown() }
            func verify(castExpanded: Bool, crewExpanded: Bool) async throws {
                try await macHostedAXWait("\(locale.rawValue): cast \(castExpanded), crew \(crewExpanded)") {
                    let snapshot = host.accessibilitySnapshot()
                    return snapshot.contains("Actor 8") && snapshot.contains("Crew 6")
                        && snapshot.contains("Actor 9") == castExpanded
                        && snapshot.contains("Crew 7") == crewExpanded
                        && snapshot.contains("credits.cast.footer") == castExpanded
                        && snapshot.contains("credits.crew.footer") == crewExpanded
                        && host.value(label: castExpanded ? detail.showLess : detail.showMore,
                                      identifier: castHeader) == detail.cast
                        && host.value(label: crewExpanded ? detail.showLess : detail.showMore,
                                      identifier: crewHeader) == detail.crew
                }
            }
            try await verify(castExpanded: false, crewExpanded: false)
            let frame = try #require(host.frame(label: detail.showMore, identifier: castHeader))
            #expect(frame.height >= 44)
            try #require(host.press(label: detail.showMore, identifier: castHeader))
            try await verify(castExpanded: true, crewExpanded: false)
            try #require(host.press(label: detail.showMore, identifier: crewHeader))
            try await verify(castExpanded: true, crewExpanded: true)
            try #require(host.press(label: detail.showLess, identifier: "credits.cast.footer"))
            try await verify(castExpanded: false, crewExpanded: true)
            try #require(host.press(label: detail.showLess, identifier: crewHeader))
            try await verify(castExpanded: false, crewExpanded: false)
            try #require(host.press(label: detail.showMore, identifier: crewHeader))
            try await verify(castExpanded: false, crewExpanded: true)
            try #require(host.press(label: "Switch title"))
            try await verify(castExpanded: false, crewExpanded: false)
        }
    }

    @Test("Narrow credits at the billing limits have no disclosure and wrap within the available width")
    func creditBoundaries() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: macDetailBaseURLString)))
        let cast = (1...8).map { CastSummary(id: "c\($0)", personId: "p\($0)", name: "Actor \($0)") }
        let crew = (1...6).map {
            CrewSummary(id: "j\($0)", personId: "p\($0)", name: "Crew \($0)", job: "Assistant sound editor")
        }
        let host = MacHostedAXHost(
            root: MacLibraryCreditsSection(itemID: "one", cast: cast, crew: crew, client: client)
                .modifier(MacEasyReadingModifier(enabled: true)),
            size: CGSize(width: 210, height: 3000)
        )
        defer { host.tearDown() }
        try await macHostedAXWait("last billed credits") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Crew 6") && snapshot.contains("Actor 8")
        }
        let snapshot = host.accessibilitySnapshot()
        #expect(!snapshot.contains("credits.cast.header"))
        #expect(!snapshot.contains("credits.crew.header"))
        let role = try #require(host.frame(containing: "Assistant sound editor"))
        #expect(role.width <= 210)
        #expect(role.height > 44)
    }

    private struct CreditDisclosureFixture: View {
        let cast: [CastSummary]
        let crew: [CrewSummary]
        let client: MarinerClient
        @State private var titleID = "first"

        var body: some View {
            VStack {
                Button("Switch title") { titleID = "second" }
                MacLibraryCreditsSection(itemID: titleID, cast: cast, crew: crew, client: client)
            }
        }
    }

    private struct FavoriteRoutes: View {
        let session: SessionStore.Session
        @Bindable var path: MacDetailPathModel

        var body: some View {
            NavigationStack(path: $path.path) {
                MacFavoritesView(
                    session: session,
                    refreshRevision: 0,
                    onOpen: { path.path.append($0) },
                    onBrowseLibraries: {}
                )
                .navigationDestination(for: MacMediaTarget.self) { target in
                    if case let .item(id) = target {
                        MacItemDetailView(itemId: id, session: session, refreshRevision: 0)
                    }
                }
            }
            .modifier(FavoriteChanges(client: session.client))
        }
    }

    @Test("Favorites retains appended rows on return and rollback, then refreshes after unfavorite")
    func favoritesReturn() async throws {
        let log = MacDetailRequestLog()
        let browse = "/api/v1/browse/favorites"
        let remove = "/api/v1/favorites/m1"
        let stub = MacDetailStubSession { request in
            log.append(request)
            switch request.url?.path {
            case browse:
                if log.count(path: remove) == 2 {
                    return .init(json: #"{"items":[{"id":"m2","library_id":"movies","title":"Beacon","favorited":true}],"offset":0,"limit":40,"total":1}"#)
                }
                if log.count(path: browse) == 2 {
                    return .init(json: #"{"items":[{"id":"m2","library_id":"movies","title":"Beacon","favorited":true}],"offset":1,"limit":40,"total":2}"#)
                }
                return .init(json: #"{"items":[{"id":"m1","library_id":"movies","title":"Arrival","favorited":true}],"offset":0,"limit":40,"total":2}"#)
            case "/api/v1/items/m1":
                return .init(json: macDetailMovieJSON("m1", title: "Arrival")
                    .replacingOccurrences(of: "\"favorited\":false", with: "\"favorited\":true"))
            case "/api/v1/items/m1/technical-info":
                return .init(json: macDetailTechnicalJSON)
            case remove where request.httpMethod == "DELETE":
                if log.count(path: remove) == 1 { return .init(status: 422, json: #"{"code":"invalid"}"#) }
                return .init(status: 204, headers: [:], json: "")
            default:
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let (store, session) = try macDetailSession(stub: stub)
        let path = MacDetailPathModel(path: [])
        let host = MacHostedAXHost(
            root: macDetailRoot(FavoriteRoutes(session: session, path: path), sessionStore: store),
            size: hostSize
        )
        defer { host.tearDown() }
        let strings = AppStrings.english
        for attempt in 0...2 {
            try await macHostedAXWait("both favorite pages available") {
                let snapshot = host.accessibilitySnapshot()
                return snapshot.contains("Arrival") && snapshot.contains("Beacon")
            }
            try await host.settle()
            #expect(log.count(path: browse) == 2)
            path.path = [.item("m1")]
            try await macHostedAXWait("favorite detail presented") {
                host.accessibilitySnapshot().contains(strings.common.removeFavorite)
            }
            if attempt != 0 {
                try #require(host.press(label: strings.common.removeFavorite))
                try await macHostedAXWait("favorite mutation completed") {
                    let snapshot = host.accessibilitySnapshot()
                    return attempt == 1
                        ? snapshot.contains(strings.errors.requestRejected)
                        : snapshot.contains(strings.common.addFavorite) && log.count(path: remove) == 2
                }
                try await host.settle()
            }
            path.path = []
        }
        try await macHostedAXWait("successful removal invalidates only the affected listing") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Beacon") && !snapshot.contains("Arrival")
        }
        #expect(log.count(path: browse) == 3)
    }

    @Test("item detail offers Play, Download and favorites with refresh and rollback")
    func itemDetailActionsAndFavorites() async throws {
        let log = MacDetailRequestLog()
        let success = MacDetailURLProtocol.Response(status: 204, headers: [:], json: "")
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if (method == "PUT" || method == "DELETE"), path == "/api/v1/favorites/m1" {
                return .init(status: 422, json: #"{"code":"invalid","message":"Favorite failed"}"#)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let recorder = MacDetailRecorder()
        let feedChanges = MacDetailCounter()
        let host = MacHostedAXHost(
            root: macDetailRoot(
                ZStack {
                    MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0)
                    MacDetailNotificationProbe(counter: feedChanges)
                },
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) },
                download: { item in recorder.recordDownload(item) }
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("item detail loaded") {
            host.accessibilitySnapshot().contains("Arrival")
        }
        try await host.settle()
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.playNamed("Arrival")))
        #expect(snapshot.contains(strings.downloadNamed("Arrival")))
        #expect(snapshot.contains(strings.common.addFavorite))
        #expect(log.count(path: "/api/v1/items/m1") == 1)

        #expect(host.press(label: strings.playNamed("Arrival")))
        #expect(host.press(label: strings.downloadNamed("Arrival")))
        try await macHostedAXWait("handlers received item") {
            recorder.played.map(\.id) == ["m1"] && recorder.downloaded.map(\.id) == ["m1"]
        }

        #expect(host.press(label: strings.common.addFavorite))
        try await macHostedAXWait("favorite failure rolled back") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.errors.requestRejected)
                && snapshot.contains(strings.common.addFavorite)
                && snapshot.contains(strings.common.removeFavorite) == false
        }
        let firstRequest = log.requests(path: "/api/v1/favorites/m1").first
        #expect(log.requests(path: "/api/v1/favorites/m1").map(\.method) == ["PUT"])
        #expect(firstRequest?.header("Authorization") == "Bearer token-1")
        #expect(feedChanges.value == 0)

        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if (method == "PUT" || method == "DELETE"), path == "/api/v1/favorites/m1" {
                return success
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }

        try await macHostedAXWait("favorite retry enabled") {
            host.press(label: strings.common.addFavorite, requireEnabled: true)
        }
        try await macHostedAXWait("favorite add succeeded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.common.removeFavorite)
                && !snapshot.contains(strings.errors.requestRejected)
        }
        #expect(log.requests(path: "/api/v1/favorites/m1").map(\.method) == ["PUT", "PUT"])
        try await macHostedAXWait("favorite add announced Home refresh") {
            feedChanges.value == 1
        }

        try await macHostedAXWait("favorite removal enabled") {
            host.press(label: strings.common.removeFavorite, requireEnabled: true)
        }
        try await macHostedAXWait("favorite removal succeeded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.common.addFavorite)
                && !snapshot.contains(strings.common.removeFavorite)
        }
        try await macHostedAXWait("favorite removal announced Home refresh") {
            feedChanges.value == 2
        }
        #expect(log.requests(path: "/api/v1/favorites/m1").map(\.method) == ["PUT", "PUT", "DELETE"])
    }

    @Test("item detail hides Play and Download for a missing source and when handlers are absent")
    func itemDetailMissingSourceAndHandlerGating() async throws {
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") {
                return .init(json: macDetailTechnicalJSON)
            }
            if path == "/api/v1/items/missing" {
                return .init(json: macDetailMovieJSON(
                    "missing",
                    title: "Lost Film",
                    missing: 1_700_000_000
                ))
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let strings = AppStrings.forLocale(.en)

        let withHandlers = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "missing", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                play: { _ in },
                download: { _ in }
            ),
            size: hostSize
        )
        defer { withHandlers.tearDown() }
        try await macHostedAXWait("missing item loaded") {
            withHandlers.accessibilitySnapshot().contains("Lost Film")
        }
        try await withHandlers.settle()
        let snapshot = withHandlers.accessibilitySnapshot()
        #expect(snapshot.contains(strings.detail.sourceUnavailable))
        #expect(snapshot.contains(strings.playNamed("Lost Film")) == false)
        #expect(snapshot.contains(strings.downloadNamed("Lost Film")) == false)
        #expect(snapshot.contains(strings.common.addFavorite))

        let withoutHandlers = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "missing", session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { withoutHandlers.tearDown() }
        try await macHostedAXWait("missing item loaded without handlers") {
            withoutHandlers.accessibilitySnapshot().contains("Lost Film")
        }
        try await withoutHandlers.settle()
        let bare = withoutHandlers.accessibilitySnapshot()
        #expect(bare.contains(strings.playNamed("Lost Film")) == false)
        #expect(bare.contains(strings.downloadNamed("Lost Film")) == false)
    }

    @Test("item detail favorite 401 routes session expiry through the shared handler")
    func itemDetailFavoriteExpiry() async throws {
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "PUT", path == "/api/v1/favorites/m1" {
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

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("item detail loaded before expiry") {
            host.accessibilitySnapshot().contains("Arrival")
        }
        try await host.settle()
        #expect(host.press(label: strings.common.addFavorite))
        try await macHostedAXWait("session expired on favorite 401") {
            sessionStore.currentSession == nil
        }
        #expect(sessionStore.notice != nil)
    }

    @Test("show detail Play uses the shared first present episode lookup and seasons navigate")
    func showFirstPresentPlayAndSeasonNavigation() async throws {
        let log = MacDetailRequestLog()
        let showJSON = macDetailShowJSON(
            "s1",
            title: "Harbor Lights",
            seasons: [
                ("sea1", 1, "Season One"),
                ("sea2", 2, "Season Two"),
            ]
        )
        let season1Page = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 100,
            total: 1,
            episodes: [
                macDetailEpisodeJSON("s1e1", title: "Missing Opener", number: 1, missing: 1_700_000_000),
            ]
        )
        let season2Page = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 100,
            total: 2,
            episodes: [
                macDetailEpisodeJSON("s2e1", title: "Harbor Return", number: 1),
                macDetailEpisodeJSON("s2e2", title: "Tide Line", number: 2),
            ]
        )
        let season1Detail = macDetailSeasonJSON("sea1", showTitle: "Harbor Lights", number: 1, name: "Season One")
        let season1DetailPage = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 20,
            total: 1,
            episodes: [
                macDetailEpisodeJSON("s1e1", title: "Missing Opener", number: 1, missing: 1_700_000_000),
            ]
        )
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let query = URLComponents(url: request.url ?? URL(fileURLWithPath: "/"), resolvingAgainstBaseURL: false)?
                .queryItems ?? []
            let offset = query.first(where: { $0.name == "offset" })?.value ?? "0"
            let limit = query.first(where: { $0.name == "limit" })?.value ?? ""
            switch path {
            case "/api/v1/shows/s1":
                return .init(json: showJSON)
            case "/api/v1/shows":
                return .init(json: "[]")
            case "/api/v1/seasons/sea1/items":
                if limit == "100" { return .init(json: season1Page) }
                return .init(json: offset == "0" ? season1DetailPage : macDetailEpisodesPageJSON(
                    offset: 0, limit: 20, total: 1, episodes: []
                ))
            case "/api/v1/seasons/sea2/items":
                return .init(json: season2Page)
            case "/api/v1/seasons/sea1":
                return .init(json: season1Detail)
            case "/api/v1/items/s1e1":
                return .init(json: macDetailEpisodeJSON(
                    "s1e1",
                    title: "Missing Opener",
                    number: 1,
                    missing: 1_700_000_000
                ))
            case "/api/v1/items/s1e1/technical-info":
                return .init(json: macDetailTechnicalJSON)
            default:
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let recorder = MacDetailRecorder()
        let pathModel = MacDetailPathModel(path: [.show("s1")])
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacDetailTestRoutes(
                    session: session,
                    refreshRevision: 0,
                    pathModel: pathModel
                ),
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) }
            ),
            size: CGSize(width: 1180, height: 1400)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("show detail loaded with first present episode") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Harbor Lights")
                && snapshot.contains(strings.playNamed("Harbor Return"))
        }
        try await host.settle()
        #expect(pathModel.path == [.show("s1")])
        #expect(log.requests(path: "/api/v1/shows/s1").count == 1)
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").count == 1)
        #expect(log.requests(path: "/api/v1/seasons/sea2/items").count == 1)
        #expect(log.requests(path: "/api/v1/seasons/sea2/items").first?.query["limit"] == "100")
        #expect(host.accessibilitySnapshot().contains(strings.playNamed("Missing Opener")) == false)
        #expect(host.accessibilitySnapshot().contains(strings.openDetails("Season One")))

        #expect(host.press(label: strings.playNamed("Harbor Return")))
        try await macHostedAXWait("show Play handler called with first present episode") {
            recorder.played.map(\.id) == ["s2e1"]
        }

        #expect(host.press(label: strings.openDetails("Season One")))
        try await macHostedAXWait("season detail loaded after navigation") {
            pathModel.path == [.show("s1"), .season("sea1")]
                && log.count(path: "/api/v1/seasons/sea1") == 1
                && host.accessibilitySnapshot().contains(strings.detail.episodes)
                && host.accessibilitySnapshot().contains(strings.detail.sourceUnavailable)
        }
        try await host.settle()
        #expect(pathModel.path == [.show("s1"), .season("sea1")])
        #expect(host.accessibilitySnapshot().contains(strings.playNamed("Missing Opener")) == false)
        #expect(host.accessibilitySnapshot().contains(strings.openDetails("E1 Missing Opener")))
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").contains { $0.query["limit"] == "20" })

        let missingEpisode = MediaItem(
            id: "s1e1",
            libraryId: "shows",
            title: "Missing Opener",
            episodeNumber: 1,
            seasonNumber: 1,
            showTitle: "Harbor Lights",
            seasonId: "sea1",
            contentRating: "TV-14",
            runtime: 47,
            missingSince: 1_700_000_000
        )
        let episodeDetailLabel = MacDetailActionPolicy.episodeDetailAccessibilityLabel(
            missingEpisode,
            showsRating: true,
            strings: strings,
            locale: AppLocale.en.foundationLocale
        )
        #expect(host.press(label: episodeDetailLabel))
        try await macHostedAXWait("episode detail loaded after navigation") {
            pathModel.path == [.show("s1"), .season("sea1"), .item("s1e1")]
                && log.count(path: "/api/v1/items/s1e1") == 1
                && host.accessibilitySnapshot().contains(strings.common.addFavorite)
        }
        try await host.settle()
        let episodeSnapshot = host.accessibilitySnapshot()
        #expect(episodeSnapshot.contains(strings.detail.sourceUnavailable))
        #expect(episodeSnapshot.contains(strings.playNamed("Missing Opener")) == false)
        #expect(episodeSnapshot.contains(strings.common.addFavorite))

        pathModel.path.removeLast()
        try await macHostedAXWait("back returns to season from episode") {
            pathModel.path == [.show("s1"), .season("sea1")]
                && host.accessibilitySnapshot().contains(strings.openDetails("E1 Missing Opener"))
                && !host.accessibilitySnapshot().contains(strings.common.addFavorite)
        }

        pathModel.path.removeLast()
        try await macHostedAXWait("back returns to show from season") {
            let snapshot = host.accessibilitySnapshot()
            return pathModel.path == [.show("s1")]
                && snapshot.contains(strings.openDetails("Season One"))
                && snapshot.contains(strings.playNamed("Harbor Return"))
        }

        pathModel.path.removeLast()
        try await macHostedAXWait("back returns to root from show") {
            pathModel.path.isEmpty
                && !host.accessibilitySnapshot().contains(strings.openDetails("Season One"))
        }
    }

    @Test("shell bound route pushes show, season and episode through MacMediaTarget")
    func shellRoutePushesShowSeasonEpisode() async throws {
        let log = MacDetailRequestLog()
        let homeJSON = """
        {
          "libraries": [
            {"id":"shows","name":"Shows","type":"tv","path":"/media/tv","scan_status":"idle","item_count":2}
          ],
          "featured": [
            {"kind":"tv","show":{"id":"harbor","library_id":"shows","title":"Harbor Lights","year":2020,"favorited":false},"episode_count":2}
          ],
          "continue_watching": [],
          "up_next": [],
          "favorites": [],
          "recently_added": []
        }
        """
        let showJSON = macDetailShowJSON(
            "harbor",
            title: "Harbor Lights",
            seasons: [("sea1", 1, "Season One")]
        )
        let seasonJSON = macDetailSeasonJSON(
            "sea1",
            showTitle: "Harbor Lights",
            number: 1,
            name: "Season One"
        )
        let lookupPage = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 100,
            total: 1,
            episodes: [macDetailEpisodeJSON("e1", title: "Pilot", number: 1)]
        )
        let episodePage = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 20,
            total: 1,
            episodes: [macDetailEpisodeJSON("e1", title: "Pilot", number: 1)]
        )
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let query = URLComponents(url: request.url ?? URL(fileURLWithPath: "/"), resolvingAgainstBaseURL: false)?
                .queryItems ?? []
            let limit = query.first(where: { $0.name == "limit" })?.value ?? ""
            switch path {
            case "/api/v1/home":
                return .init(json: homeJSON)
            case "/api/v1/shows/harbor":
                return .init(json: showJSON)
            case "/api/v1/shows/s1":
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            case "/api/v1/shows":
                return .init(json: "[]")
            case "/api/v1/seasons/sea1":
                return .init(json: seasonJSON)
            case "/api/v1/seasons/sea1/items":
                return .init(json: limit == "100" ? lookupPage : episodePage)
            case "/api/v1/items/e1":
                return .init(json: macDetailEpisodeJSON("e1", title: "Pilot", number: 1))
            case "/api/v1/items/e1/technical-info":
                return .init(json: macDetailTechnicalJSON)
            default:
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let recorder = MacDetailRecorder()
        let theme = ThemeStore()
        let language = LanguageStore(deviceLanguage: "en")
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacLibraryShell(session: session)
                    .environment(theme)
                    .environment(language),
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) }
            ),
            size: CGSize(width: 1280, height: 1400)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("shell Home loaded spotlight show") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/home") == 1
                && snapshot.contains(strings.openDetails("Harbor Lights"))
        }
        try await host.settle()
        #expect(host.press(label: strings.openDetails("Harbor Lights")))
        try await macHostedAXWait("shell show detail loaded") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/shows/harbor") == 1
                && snapshot.contains(strings.openDetails("Season One"))
                && snapshot.contains(strings.playNamed("Pilot"))
        }
        try await host.settle()
        #expect(host.press(label: strings.openDetails("Season One")))
        let pilot = MediaItem(
            id: "e1",
            libraryId: "shows",
            title: "Pilot",
            episodeNumber: 1,
            seasonNumber: 1,
            showTitle: "Harbor Lights",
            seasonId: "sea1",
            contentRating: "TV-14",
            runtime: 47
        )
        let pilotDetailLabel = MacDetailActionPolicy.episodeDetailAccessibilityLabel(
            pilot,
            showsRating: true,
            strings: strings,
            locale: AppLocale.en.foundationLocale
        )
        try await macHostedAXWait("shell season detail loaded from MacMediaTarget season") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/seasons/sea1") == 1
                && snapshot.contains(pilotDetailLabel)
        }
        try await host.settle()
        #expect(host.press(label: pilotDetailLabel))
        try await macHostedAXWait("shell episode detail loaded from MacMediaTarget item") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/e1") == 1
                && snapshot.contains(strings.common.addFavorite)
        }
    }

    @Test("season detail paginates episodes, hides missing Play and passes the played item")
    func seasonPaginationAndMissingSources() async throws {
        let log = MacDetailRequestLog()
        let seasonDetail = macDetailSeasonJSON(
            "sea1",
            showTitle: "Harbor Lights",
            number: 1,
            name: "Season One",
            overview: "First season."
        )
        let firstPageEpisodes = (0..<20).map { index in
            if index == 0 {
                return macDetailEpisodeJSON(
                    "e0",
                    title: "Missing Episode",
                    number: 1,
                    missing: 1_700_000_000
                )
            }
            return macDetailEpisodeJSON("e\(index)", title: "Episode \(index + 1)", number: index + 1)
        }
        let secondPageEpisodes = [
            macDetailEpisodeJSON("e20", title: "Episode 21", number: 21),
            macDetailEpisodeJSON("e21", title: "Episode 22", number: 22),
        ]
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let query = URLComponents(url: request.url ?? URL(fileURLWithPath: "/"), resolvingAgainstBaseURL: false)?
                .queryItems ?? []
            let offset = query.first(where: { $0.name == "offset" })?.value ?? "0"
            let limit = query.first(where: { $0.name == "limit" })?.value ?? "20"
            switch path {
            case "/api/v1/shows/s1":
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            case "/api/v1/shows":
                return .init(json: "[]")
            case "/api/v1/seasons/sea1":
                return .init(json: seasonDetail)
            case "/api/v1/seasons/sea1/items":
                if offset == "0" {
                    return .init(json: macDetailEpisodesPageJSON(
                        offset: 0,
                        limit: Int(limit) ?? 20,
                        total: 22,
                        episodes: firstPageEpisodes
                    ))
                }
                return .init(json: macDetailEpisodesPageJSON(
                    offset: 20,
                    limit: 20,
                    total: 22,
                    episodes: secondPageEpisodes
                ))
            default:
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let recorder = MacDetailRecorder()
        let host = MacPartyHost(
            root: macDetailRoot(
                MacSeasonDetailView(seasonId: "sea1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) }
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("season detail loaded with paginated episodes") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Season One")
                && snapshot.contains(strings.episodesCount(22))
                && snapshot.contains("Episode 20")
                && !snapshot.contains(strings.common.loadMore)
        }
        try await host.settle()
        let firstSnapshot = host.accessibilitySnapshot()
        #expect(firstSnapshot.contains("Episode 20"))
        #expect(firstSnapshot.contains(strings.detail.sourceUnavailable))
        #expect(firstSnapshot.contains(strings.playNamed("Missing Episode")) == false)
        #expect(firstSnapshot.contains(strings.playNamed("Episode 2")))
        #expect(firstSnapshot.contains(strings.openDetails("E1 Missing Episode")))
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").count == 1)
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").first?.query["offset"] == "0")
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").first?.query["limit"] == "20")

        #expect(host.press(label: strings.playNamed("Episode 2")))
        try await macHostedAXWait("season Play handler called") {
            recorder.played.map(\.id) == ["e1"]
        }

        #expect(host.scrollVertically(toFraction: 1))
        try await macHostedAXWait("end of season scroll appends the remaining episodes") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Episode 21") && snapshot.contains("Episode 22")
                && !snapshot.contains(strings.common.loadMore)
        }
        let itemRequests = log.requests(path: "/api/v1/seasons/sea1/items")
        #expect(itemRequests.count == 2)
        #expect(itemRequests.last?.query["offset"] == "20")
        #expect(itemRequests.last?.query["limit"] == "20")
        #expect(log.count(path: "/api/v1/seasons/sea1") == 1)
        #expect(host.accessibilitySnapshot().contains(strings.playNamed("Episode 22")))
    }

    @Test("Home spotlight and Continue watching play directly while retaining Open Details")
    func homeDirectPlayAndOpenDetails() async throws {
        let log = MacDetailRequestLog()
        let stub = MacDetailStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/home" {
                return .init(json: macDetailHomeJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let home = HomeStore()
        await home.load(client: session.client)
        let recorder = MacDetailRecorder()
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacHomeView(
                    store: home,
                    session: session,
                    onOpen: { target in recorder.recordOpen(target) }
                ),
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) },
                playOnline: { item in recorder.recordPlayOnline(item) },
                playOffline: { itemID, downloadID in
                    Issue.record("Unexpected local playback for \(itemID) \(downloadID)")
                }
            ),
            size: CGSize(width: 1280, height: 1400)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("Home loaded") {
            host.accessibilitySnapshot().contains("The Long Voyage")
        }
        try await host.settle()
        let snapshot = host.accessibilitySnapshot()
        let resumeLabel = strings.playNamed("The Long Voyage")
        #expect(snapshot.contains(resumeLabel))
        #expect(!snapshot.contains("\(strings.home.resume), The Long Voyage"))
        #expect(snapshot.contains(strings.openDetails("The Long Voyage")))
        let secondLabel = strings.playNamed("Second")
        #expect(snapshot.contains(secondLabel))
        #expect(snapshot.contains(strings.playNamed("Gone")) == false)
        #expect(snapshot.contains(strings.playNamed("Next Gone")) == false)
        #expect(snapshot.contains("Gone"))
        #expect(
            host.values(containing: "Second")
                .contains(MacHomeFormatting.percentText(
                    0.1,
                    locale: AppLocale.en.foundationLocale
                ))
        )
        #expect(log.count(path: "/api/v1/home") == 1)
        #expect(log.requests.count == 1)

        #expect(host.press(label: resumeLabel, identifier: "home.spotlight.play"))
        try await macHostedAXWait("spotlight direct Play called") {
            recorder.playedOnline.map(\.id) == ["voyage"]
        }
        #expect(recorder.played.isEmpty)
        #expect(log.requests.count == 1, "Direct Play must not fan out network requests")

        #expect(host.press(label: strings.openDetails("The Long Voyage"), identifier: "home.spotlight.details"))
        try await macHostedAXWait("spotlight Open Details retained") {
            recorder.opened == [.item("voyage")]
        }

        #expect(host.press(label: resumeLabel, identifier: "home.continueWatching.play.voyage"))
        try await macHostedAXWait("promoted title also resumes from the rail") {
            recorder.playedOnline.map(\.id) == ["voyage", "voyage"]
        }
        #expect(recorder.played.isEmpty)
        #expect(host.press(label: secondLabel, identifier: "home.continueWatching.play.second"))
        try await macHostedAXWait("Continue watching direct Play called") {
            recorder.playedOnline.map(\.id) == ["voyage", "voyage", "second"]
        }
        #expect(recorder.played.isEmpty)
        #expect(recorder.playedOnline.map(\.displayTitle) == ["The Long Voyage", "The Long Voyage", "Second"])
        #expect(log.requests.count == 1, "Continue watching Play must not fan out network requests")
    }

    @Test("kid profiles hide ratings across item detail and localized Arabic layout renders")
    func kidRatingsAndArabicLayout() async throws {
        let log = MacDetailRequestLog()
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") {
                return .init(json: macDetailTechnicalJSON)
            }
            if path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival", rating: "PG-13"))
            }
            if path == "/api/v1/seasons/sea1" {
                return .init(json: macDetailSeasonJSON("sea1", showTitle: "Harbor Lights", name: "الموسم الأول"))
            }
            if path == "/api/v1/shows/s1" {
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            }
            if path == "/api/v1/shows" {
                return .init(json: "[]")
            }
            if path == "/api/v1/seasons/sea1/items" {
                return .init(json: macDetailEpisodesPageJSON(
                    offset: 0,
                    limit: 20,
                    total: 1,
                    episodes: [
                        macDetailEpisodeJSON("e1", title: "الحلقة", number: 1, rating: "TV-14"),
                    ]
                ))
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (kidStore, kidSession) = try macDetailSession(stub: stub, user: macDetailKidUser)

        let itemHost = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: kidSession, refreshRevision: 0),
                sessionStore: kidStore
            ),
            size: hostSize
        )
        defer { itemHost.tearDown() }
        try await macHostedAXWait("kid item detail loaded") {
            itemHost.accessibilitySnapshot().contains("Arrival")
        }
        try await itemHost.settle()
        #expect(itemHost.accessibilitySnapshot().contains("PG-13") == false)

        let (arabicStore, arabicSession) = try macDetailSession(stub: stub)
        let arabicStrings = AppStrings.forLocale(.ar)
        let seasonHost = MacHostedAXHost(
            root: macDetailRoot(
                MacSeasonDetailView(seasonId: "sea1", session: arabicSession, refreshRevision: 0),
                sessionStore: arabicStore,
                locale: .ar
            ),
            size: CGSize(width: 1180, height: 1400)
        )
        defer { seasonHost.tearDown() }
        let arabicEpisodeLabel = arabicStrings.openDetails(
            arabicStrings.episodeNumber(1, locale: AppLocale.ar.foundationLocale) + " الحلقة"
        )
        try await macHostedAXWait("Arabic season detail loaded") {
            let snapshot = seasonHost.accessibilitySnapshot()
            return snapshot.contains(arabicStrings.detail.episodes)
                && snapshot.contains(arabicEpisodeLabel)
        }
        try await seasonHost.settle()
        let arabicSnapshot = seasonHost.accessibilitySnapshot()
        #expect(arabicSnapshot.contains(arabicStrings.detail.sourceUnavailable) == false)
        #expect(arabicSnapshot.contains(arabicEpisodeLabel))
        #expect(arabicSnapshot.contains("TV-14"))
    }

    @Test("Arabic item detail keeps genres and playback mode in the hero with Play on the right")
    func arabicItemHeroSummaryAndActionOrder() async throws {
        let itemJSON = #"{"id":"m1","library_id":"movies","title":"Arrival","year":2016,"favorited":false,"content_rating":"PG-13","runtime":116,"overview":"A quiet crossing.","genres":[{"id":"g1","name":"Drama","key":"drama"},{"id":"g2","name":"Science Fiction","key":"science_fiction"}]}"#
        let technicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","resolution_width":1920,"resolution_height":1080,"duration_seconds":3600}}"#
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" { return .init(json: itemJSON) }
            if path == "/api/v1/items/m1/technical-info" { return .init(json: technicalJSON) }
            if path == "/api/v1/browse" { return .init(json: macDetailEmptyBrowsePageJSON) }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                locale: .ar,
                play: { _ in },
                download: { _ in }
            ),
            size: CGSize(width: 1180, height: 1500)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.ar)
        let technicalInfo = TechnicalInfo(
            probeState: "ok",
            summary: TechnicalSummary(
                container: "mp4",
                videoCodec: "h264",
                audioCodec: "aac",
                resolutionWidth: 1920,
                resolutionHeight: 1080
            )
        )
        let modeLabel = try #require(strings.playbackModeLabel(for: technicalInfo))
        try await macHostedAXWait("Arabic hero loaded with genres and playback mode") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Arrival")
                && snapshot.contains(strings.genres.drama)
                && snapshot.contains(modeLabel)
        }
        try await host.settle()

        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.genres.scienceFiction))
        #expect(snapshot.contains(strings.detail.genres) == false)
        #expect(snapshot.contains(strings.detail.details))
        #expect(snapshot.contains("H264"))
        #expect(snapshot.contains("1920 × 1080"))
        #expect(snapshot.strings.filter { $0.contains(modeLabel) }.count == 1)

        let play = try #require(host.frame(label: strings.playNamed("Arrival")))
        let favorite = try #require(host.frame(label: strings.common.addFavorite))
        let download = try #require(host.frame(label: strings.downloadNamed("Arrival")))
        let window = try #require(host.windowFrame())
        #expect(play.maxX > favorite.maxX)
        #expect(favorite.maxX > download.maxX)
        #expect(window.maxX - play.maxX < 100)
        #expect(abs(play.minY - favorite.minY) <= 2)
        #expect(abs(favorite.minY - download.minY) <= 2)

        let titleFrame = try #require(host.frame(label: "Arrival"))
        let modeFrame = try #require(host.frame(containing: modeLabel))
        #expect(modeFrame.midX > window.midX)
        #expect(modeFrame.minY >= titleFrame.maxY - 2)
        #expect(modeFrame.maxY <= play.minY + 2)
    }

    @Test("item detail hides playback mode when technical info fails and recovers from Details retry")
    func itemPlaybackModeFailureAndRetry() async throws {
        let itemJSON = #"{"id":"m1","library_id":"movies","title":"Arrival","year":2016,"favorited":false,"content_rating":"PG-13","runtime":116,"overview":"A quiet crossing.","genres":[{"id":"g1","name":"Drama","key":"drama"}]}"#
        let technicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","resolution_width":1920,"resolution_height":1080}}"#
        let failure = MacDetailURLProtocol.Response(
            status: 422,
            json: #"{"code":"invalid","message":"Probe unavailable"}"#
        )
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" { return .init(json: itemJSON) }
            if path == "/api/v1/items/m1/technical-info" { return failure }
            if path == "/api/v1/browse" { return .init(json: macDetailEmptyBrowsePageJSON) }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                locale: .en,
                play: { _ in }
            ),
            size: CGSize(width: 1180, height: 1400)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("technical info failure surfaced in Details") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Arrival")
                && snapshot.contains(strings.errors.requestRejected)
                && snapshot.contains(strings.common.tryAgain)
        }
        try await host.settle()
        let failedSnapshot = host.accessibilitySnapshot()
        #expect(failedSnapshot.contains(strings.player.directPlay) == false)
        #expect(failedSnapshot.contains(strings.player.adaptiveStream) == false)
        #expect(failedSnapshot.contains(strings.genres.drama))

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" { return .init(json: itemJSON) }
            if path == "/api/v1/items/m1/technical-info" { return .init(json: technicalJSON) }
            if path == "/api/v1/browse" { return .init(json: macDetailEmptyBrowsePageJSON) }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        #expect(host.press(label: strings.common.tryAgain))
        let modeLabel = strings.player.directPlay
        try await macHostedAXWait("technical info retry shows playback mode in hero") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(modeLabel)
                && snapshot.contains(strings.errors.requestRejected) == false
        }
        try await host.settle()
        let recovered = host.accessibilitySnapshot()
        #expect(recovered.contains(strings.player.adaptiveStream) == false)
        #expect(recovered.strings.filter { $0.contains(modeLabel) }.count == 1)
    }

    @Test("detail hero trims artwork paths and falls back to the poster")
    func detailResponsivePolicies() {
        #expect(
            MacDetailActionPolicy.heroArtworkPath(
                backdrop: " /backdrop.jpg ",
                poster: "/poster.jpg"
            ) == "/backdrop.jpg"
        )
        #expect(
            MacDetailActionPolicy.heroArtworkPath(
                backdrop: "   ",
                poster: " /poster.jpg "
            ) == "/poster.jpg"
        )
        #expect(MacDetailActionPolicy.heroArtworkPath(backdrop: nil, poster: "\n") == nil)
        #expect(MacDetailActionPolicy.heroArtworkPath(backdrop: nil, poster: nil) == nil)
    }

    @Test("Wide episode rows keep Play within reach and separate from detail navigation")
    func episodeRowActions() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: macDetailBaseURLString)))
        let recorder = MacDetailRecorder()
        let episode = MediaItem(id: "first", libraryId: "shows", title: "First Light", episodeNumber: 1)
        let missing = MediaItem(id: "lost", libraryId: "shows", title: "Lost", episodeNumber: 2, missingSince: 1)
        let strings = AppStrings.forLocale(.en)
        let locale = AppLocale.en.foundationLocale
        let root = NavigationStack {
            VStack(alignment: .leading) {
                ForEach([episode, missing]) { item in
                    MacLibraryEpisodeEntry(
                        episode: item, client: client, showsRating: true,
                        macPlay: { recorder.recordPlay($0) }
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .navigationDestination(for: MacMediaTarget.self) { target in
                Text("Details").onAppear { recorder.recordOpen(target) }
            }
        }
        .environment(\.locale, locale)
        .marinerThemeContext(.marinerDark)
        let host = MacHostedAXHost(root: root, size: CGSize(width: 1200, height: 600))
        defer { host.tearDown() }
        let play = strings.playNamed(episode.displayTitle)
        let detail = MacDetailActionPolicy.episodeDetailAccessibilityLabel(
            episode, showsRating: true, strings: strings, locale: locale
        )
        try await macHostedAXWait("episode actions available") {
            host.frame(label: detail) != nil && host.frame(label: play) != nil
        }
        let detailFrame = try #require(host.frame(label: detail))
        let playFrame = try #require(host.frame(label: play))
        #expect(!detailFrame.intersects(playFrame))
        #expect(detailFrame.union(playFrame).width <= 721)
        #expect(host.frame(label: strings.playNamed(missing.displayTitle)) == nil)
        #expect(host.press(label: play))
        try await macHostedAXWait("play acted once") { recorder.played == [episode] }
        #expect(recorder.opened.isEmpty)
        #expect(host.press(label: detail))
        try await macHostedAXWait("detail opened") { recorder.opened == [.item(episode.id)] }
        #expect(recorder.played == [episode])
    }

    @Test("narrow episode rows stack artwork above the text instead of squeezing a column")
    func narrowEpisodeRowStacks() async throws {
        let baseURL = try #require(URL(string: macDetailBaseURLString))
        let client = MarinerClient(baseURL: baseURL)
        let episode = MediaItem(
            id: "e1",
            libraryId: "shows",
            title: "A Very Long Episode Title That Needs Room",
            year: 2020,
            overview: "An episode overview that needs a readable measure.",
            episodeNumber: 2,
            seasonNumber: 1,
            showTitle: "Harbor Lights",
            seasonId: "sea1",
            runtime: 47
        )
        let strings = AppStrings.forLocale(.en)
        let locale = AppLocale.en.foundationLocale
        let label = MacDetailActionPolicy.episodeAccessibilityLabel(
            episode,
            showsRating: true,
            strings: strings,
            locale: locale
        )

        func root(width: CGFloat) -> some View {
            ScrollView {
                MacLibraryEpisodeRow(
                    episode: episode,
                    client: client,
                    showsRating: true
                )
                .frame(width: width)
                .padding(.vertical, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.locale, locale)
            .environment(\.marinerLayout, MarinerThemeLayout())
            .marinerThemeContext(.marinerDark)
            .background(MarinerPalette.background)
        }

        let wideHost = MacHostedAXHost(
            root: root(width: 520),
            size: CGSize(width: 520, height: 700)
        )
        defer { wideHost.tearDown() }
        try await macHostedAXWait("wide episode row laid out") {
            wideHost.frame(label: label) != nil
        }
        try await wideHost.settle()
        let wideHeight = try #require(wideHost.frame(label: label)).height

        let narrowHost = MacHostedAXHost(
            root: root(width: 260),
            size: CGSize(width: 260, height: 900)
        )
        defer { narrowHost.tearDown() }
        try await macHostedAXWait("narrow episode row stacked") {
            guard let frame = narrowHost.frame(label: label) else { return false }
            return frame.height > wideHeight + 20
        }
        try await narrowHost.settle()
        let narrowFrame = try #require(narrowHost.frame(label: label))
        #expect(narrowFrame.height > wideHeight + 20)
        #expect(narrowFrame.width <= 261)
    }

    @Test("narrow detail hero stacks its poster above the title")
    func narrowHeroStacksIdentity() async throws {
        let baseURL = try #require(URL(string: macDetailBaseURLString))
        let client = MarinerClient(baseURL: baseURL)

        func root(width: CGFloat) -> some View {
            ScrollView {
                MacLibraryDetailHeroView(
                    title: "Arrival",
                    eyebrow: "Film",
                    metadata: ["2016"],
                    overview: nil,
                    backdropPath: nil,
                    posterPath: nil,
                    client: client
                )
                .frame(width: width, alignment: .leading)
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.locale, AppLocale.en.foundationLocale)
            .environment(\.marinerLayout, MarinerThemeLayout())
            .environment(\.dynamicTypeSize, .large)
            .marinerThemeContext(.marinerDark)
            .background(MarinerPalette.background)
        }

        let wideHost = MacHostedAXHost(
            root: root(width: 460),
            size: CGSize(width: 500, height: 1200)
        )
        defer { wideHost.tearDown() }
        try await macHostedAXWait("wide hero laid out") {
            wideHost.frame(label: "Arrival") != nil
        }
        try await wideHost.settle()
        let wideTitle = try #require(wideHost.frame(label: "Arrival"))
        let wideWindow = try #require(wideHost.windowFrame())
        let wideOffset = wideTitle.minY - wideWindow.minY

        let narrowHost = MacHostedAXHost(
            root: root(width: 390),
            size: CGSize(width: 430, height: 1400)
        )
        defer { narrowHost.tearDown() }
        try await macHostedAXWait("narrow hero stacked") {
            guard let title = narrowHost.frame(label: "Arrival"),
                  let window = narrowHost.windowFrame()
            else { return false }
            return title.minY - window.minY > wideOffset + 100
        }
        try await narrowHost.settle()
        let narrowTitle = try #require(narrowHost.frame(label: "Arrival"))
        let narrowWindow = try #require(narrowHost.windowFrame())
        #expect(narrowTitle.minY - narrowWindow.minY > wideOffset + 100)
    }

    @Test("item detail renders populated English and Arabic captures with synthetic artwork")
    func populatedItemDetailRendering() async throws {
        let technicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","resolution_width":1920,"resolution_height":1080,"duration_seconds":3600}}"#
        let englishOverview = "A linguist meets visitors and learns to listen across time."
        let arabicOverview = "تلتقي لغوية بزوار وتتعلم الإنصات عبر الزمن."
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" {
                return .init(json: macDetailRichItemJSON(title: "Arrival", overview: englishOverview))
            }
            if path == "/api/v1/items/m1/technical-info" {
                return .init(json: technicalJSON)
            }
            if path == "/api/v1/browse" {
                return .init(json: macDetailEmptyBrowsePageJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let loader = MacArtworkLoader(
            namespace: session.client.cacheNamespace,
            waitForRetry: { _ in }
        )
        let backdropData = macDetailSyntheticPNG(width: 720, height: 360, seed: 2)
        let posterData = macDetailSyntheticPNG(width: 240, height: 360, seed: 5)
        _ = await loader.image(
            for: MacArtworkKey(
                namespace: session.client.cacheNamespace,
                path: "/synthetic/backdrop.jpg",
                rendition: .backdrop
            )
        ) { backdropData }
        _ = await loader.image(
            for: MacArtworkKey(
                namespace: session.client.cacheNamespace,
                path: "/synthetic/poster.jpg",
                rendition: .card
            )
        ) { posterData }

        var englishBitmap: MacPartyBitmap?
        var arabicBitmap: MacPartyBitmap?
        for locale in [AppLocale.en, .ar] {
            let title = locale == .ar ? "الوصول" : "Arrival"
            let overview = locale == .ar ? arabicOverview : englishOverview
            stub.setHandler { request in
                let path = request.url?.path ?? ""
                if path == "/api/v1/items/m1" {
                    return .init(json: macDetailRichItemJSON(title: title, overview: overview))
                }
                if path == "/api/v1/items/m1/technical-info" {
                    return .init(json: technicalJSON)
                }
                if path == "/api/v1/browse" {
                    return .init(json: macDetailEmptyBrowsePageJSON)
                }
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
            let strings = AppStrings.forLocale(locale)
            let host = MacHostedAXHost(
                root: macDetailRoot(
                    MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                    sessionStore: sessionStore,
                    locale: locale,
                    play: { _ in },
                    download: { _ in },
                    loader: loader
                ),
                size: CGSize(width: 1180, height: 1500)
            )
            defer { host.tearDown() }
            try await macHostedAXWait("\(locale.rawValue) populated item detail loaded") {
                let snapshot = host.accessibilitySnapshot()
                return snapshot.contains(title)
                    && snapshot.contains(strings.genres.drama)
                    && snapshot.contains(strings.player.directPlay)
            }
            try await host.settle()
            try await host.settle()
            let snapshot = host.accessibilitySnapshot()
            #expect(snapshot.contains(title))
            #expect(snapshot.contains(strings.genres.scienceFiction))
            #expect(snapshot.contains(strings.player.directPlay))
            #expect(snapshot.contains("Ada Rivera"))
            #expect(snapshot.contains(strings.detail.details))

            let play = try #require(host.frame(label: strings.playNamed(title)))
            let favorite = try #require(host.frame(label: strings.common.addFavorite))
            let window = try #require(host.windowFrame())
            #expect(play.height >= 44)
            #expect(play.minX >= window.minX - 1)
            #expect(play.maxX <= window.maxX + 1)
            if locale == .ar {
                #expect(play.maxX > favorite.maxX)
            } else {
                #expect(play.minX < favorite.minX)
            }

            let bitmap = try host.bitmap()
            #expect(bitmap.pixelWidth >= 1180)
            #expect(bitmap.pixelHeight >= 1500)
            #expect(bitmap.distinctColors >= 12)
            if locale == .en {
                englishBitmap = bitmap
            } else {
                arabicBitmap = bitmap
            }
        }
        let exportedEnglish = try #require(englishBitmap)
        let exportedArabic = try #require(arabicBitmap)
        #expect(exportedEnglish.png != exportedArabic.png)
    }
}

// MARK: - Detail hero geometry

private struct MacDetailActionProbe: View {
    let locale: AppLocale
    let width: CGFloat
    var typeSize: DynamicTypeSize = .large
    var showsPlay = true
    var showsDownload = true
    var showsAddToCollection = true
    var showsTogether = true

    var body: some View {
        MacItemDetailActionButtons(
            item: MediaItem(id: "m1", libraryId: "movies", title: "Arrival"),
            isFavorite: false,
            isUpdatingFavorite: false,
            showsPlay: showsPlay,
            showsDownload: showsDownload,
            showsAddToCollection: showsAddToCollection,
            onPlay: {},
            onFavorite: {},
            onDownload: {},
            onAddToCollection: {},
            showsTogether: showsTogether,
            existingPartySeatCount: nil,
            isActingOnParty: false,
            onTogether: {}
        )
        .frame(maxWidth: min(width, 720), alignment: .leading)
        .frame(width: width, alignment: .leading)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .environment(\.dynamicTypeSize, typeSize)
        .marinerThemeContext(.marinerDark)
        .background(MarinerPalette.background)
    }
}

private struct MacDetailFlowProbe: View {
    let locale: AppLocale
    let width: CGFloat
    let titles: [String]

    var body: some View {
        MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
            ForEach(titles, id: \.self) { title in
                MacBrowseChoiceChip(title: title, selected: false, action: {})
            }
        }
        .frame(width: width, alignment: .leading)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .marinerThemeContext(.marinerDark)
        .frame(width: width, alignment: .leading)
        .background(MarinerPalette.background)
    }
}

@Suite("Mac detail hero geometry", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDetailHeroGeometryTests {
    private func actionLabels(_ strings: AppStrings) -> [String] {
        [
            strings.playNamed("Arrival"),
            strings.common.addFavorite,
            strings.downloadNamed("Arrival"),
            strings.addToCollectionNamed("Arrival"),
            strings.party.start,
        ]
    }

    private func waitForFrames<Content: View>(
        _ host: MacHostedAXHost<Content>,
        labels: [String]
    ) async throws {
        try await macHostedAXWait("action frames laid out") {
            labels.allSatisfy { host.frame(label: $0) != nil }
        }
        try await host.settle()
    }

    private func assertNoOverlaps(_ frames: [CGRect], _ context: String) {
        for index in frames.indices {
            for other in frames.indices where other > index {
                #expect(!frames[index].intersects(frames[other]), "\(context)")
            }
        }
    }

    @Test("Arabic item actions flow right-to-left with Play rightmost; English places Play leftmost")
    func actionOrderByDirection() async throws {
        for locale in [AppLocale.ar, .en] {
            let strings = AppStrings.forLocale(locale)
            let labels = actionLabels(strings)
            let active = Array(labels.prefix(3))
            let host = MacHostedAXHost(
                root: MacDetailActionProbe(
                    locale: locale,
                    width: 700,
                    showsAddToCollection: false,
                    showsTogether: false
                ),
                size: CGSize(width: 700, height: 400)
            )
            defer { host.tearDown() }
            try await waitForFrames(host, labels: active)
            let frames = try active.map { label in try #require(host.frame(label: label)) }
            let window = try #require(host.windowFrame())
            for frame in frames {
                #expect(frame.height >= 44, "\(locale.rawValue)")
                #expect(frame.minX >= window.minX - 1, "\(locale.rawValue)")
                #expect(frame.maxX <= window.maxX + 1, "\(locale.rawValue)")
            }
            assertNoOverlaps(frames, locale.rawValue)
            #expect(abs(frames[0].minY - frames[1].minY) <= 2, "\(locale.rawValue)")
            #expect(abs(frames[1].minY - frames[2].minY) <= 2, "\(locale.rawValue)")
            if locale == .ar {
                #expect(frames[0].maxX > frames[1].maxX)
                #expect(frames[1].maxX > frames[2].maxX)
                #expect(window.maxX - frames[0].maxX <= 2)
            } else {
                #expect(frames[0].minX < frames[1].minX)
                #expect(frames[1].minX < frames[2].minX)
                #expect(frames[0].minX - window.minX <= 2)
            }
        }
    }

    @Test("wrapping chips keep RTL order and spacing for browse and people callers")
    func flowLayoutMirrorsAndSpacesChips() async throws {
        let titles = ["Alpha", "Beta", "Gamma"]
        for locale in [AppLocale.ar, .en] {
            let host = MacHostedAXHost(
                root: MacDetailFlowProbe(locale: locale, width: 520, titles: titles),
                size: CGSize(width: 520, height: 300)
            )
            defer { host.tearDown() }
            try await waitForFrames(host, labels: titles)
            let frames = try titles.map { title in try #require(host.frame(label: title)) }
            #expect(abs(frames[0].minY - frames[1].minY) <= 2, "\(locale.rawValue)")
            #expect(abs(frames[1].minY - frames[2].minY) <= 2, "\(locale.rawValue)")
            if locale == .ar {
                #expect(frames[0].maxX > frames[1].maxX)
                #expect(frames[1].maxX > frames[2].maxX)
                #expect(abs((frames[0].minX - frames[1].maxX) - MarinerSpacing.sm) <= 1)
                #expect(abs((frames[1].minX - frames[2].maxX) - MarinerSpacing.sm) <= 1)
            } else {
                #expect(frames[0].minX < frames[1].minX)
                #expect(frames[1].minX < frames[2].minX)
                #expect(abs((frames[1].minX - frames[0].maxX) - MarinerSpacing.sm) <= 1)
                #expect(abs((frames[2].minX - frames[1].maxX) - MarinerSpacing.sm) <= 1)
            }
        }
    }

    @Test("item actions wrap inside narrow and accessibility widths with wrapping labels")
    func actionWrapping() async throws {
        let english = AppStrings.forLocale(.en)
        let englishLabels = actionLabels(english)
        let addLabel = englishLabels[3]

        let wideHost = MacHostedAXHost(
            root: MacDetailActionProbe(
                locale: .en,
                width: 700,
                showsPlay: false,
                showsDownload: false,
                showsTogether: false
            ),
            size: CGSize(width: 700, height: 200)
        )
        defer { wideHost.tearDown() }
        try await waitForFrames(wideHost, labels: [addLabel])
        let wideAdd = try #require(wideHost.frame(label: addLabel))
        #expect(wideAdd.height >= 44)

        let narrowHost = MacHostedAXHost(
            root: MacDetailActionProbe(locale: .en, width: 130),
            size: CGSize(width: 130, height: 700)
        )
        defer { narrowHost.tearDown() }
        try await waitForFrames(narrowHost, labels: englishLabels)
        let narrowFrames = try englishLabels.map { label in
            try #require(narrowHost.frame(label: label))
        }
        let narrowWindow = try #require(narrowHost.windowFrame())
        #expect(Set(narrowFrames.map { Int($0.minY.rounded()) }).count >= 2)
        assertNoOverlaps(narrowFrames, "English narrow")
        for frame in narrowFrames {
            #expect(frame.height >= 44)
            #expect(frame.minX >= narrowWindow.minX - 1)
            #expect(frame.maxX <= narrowWindow.maxX + 1)
        }
        #expect(narrowFrames[3].height > wideAdd.height + 2, "wide=\(wideAdd) narrow=\(narrowFrames[3]) all=\(narrowFrames)")
        for row in Dictionary(grouping: narrowFrames.indices, by: { Int(narrowFrames[$0].minY.rounded()) }).values {
            let sorted = row.sorted()
            for pair in zip(sorted, sorted.dropFirst()) {
                #expect(narrowFrames[pair.0].maxX <= narrowFrames[pair.1].minX + 1)
            }
        }

        let arabic = AppStrings.forLocale(.ar)
        let arabicLabels = actionLabels(arabic)
        let accessibleHost = MacHostedAXHost(
            root: MacDetailActionProbe(
                locale: .ar,
                width: 120,
                typeSize: .accessibility3
            ),
            size: CGSize(width: 120, height: 1200)
        )
        defer { accessibleHost.tearDown() }
        try await waitForFrames(accessibleHost, labels: arabicLabels)
        let accessibleFrames = try arabicLabels.map { label in
            try #require(accessibleHost.frame(label: label))
        }
        let accessibleWindow = try #require(accessibleHost.windowFrame())
        #expect(Set(accessibleFrames.map { Int($0.minY.rounded()) }).count >= 2)
        assertNoOverlaps(accessibleFrames, "Arabic accessibility")
        for frame in accessibleFrames {
            #expect(frame.height >= 44)
            #expect(frame.minX >= accessibleWindow.minX - 1)
            #expect(frame.maxX <= accessibleWindow.maxX + 1)
        }
        let topY = try #require(accessibleFrames.map(\.minY).min())
        let topRow = accessibleFrames.indices.filter {
            abs(accessibleFrames[$0].minY - topY) <= 2
        }
        #expect(topRow.contains(0))
        #expect(topRow.allSatisfy {
            accessibleFrames[0].maxX >= accessibleFrames[$0].maxX - 2
        })
        for row in Dictionary(grouping: accessibleFrames.indices, by: {
            Int(accessibleFrames[$0].minY.rounded())
        }).values {
            let sorted = row.sorted()
            for pair in zip(sorted, sorted.dropFirst()) {
                #expect(accessibleFrames[pair.0].minX >= accessibleFrames[pair.1].maxX - 1)
            }
        }
        #expect(accessibleFrames.contains { $0.height > wideAdd.height + 2 }, "accessible=\(accessibleFrames)")
    }
}
