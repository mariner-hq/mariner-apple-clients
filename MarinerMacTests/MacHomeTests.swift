import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MarinerKit
import Observation
import SwiftUI
import Testing
@testable import MarinerMac

private let moviesLibrary = MediaLibrary(id: "movies", name: "Movies", type: "movie", itemCount: 12)
private let showsLibrary = MediaLibrary(id: "shows", name: "Shows", type: "tv", itemCount: 6)
private let musicLibrary = MediaLibrary(id: "music", name: "Music", type: "music", itemCount: 4)

private func movie(
    _ id: String,
    library: String = "movies",
    title: String? = nil,
    year: Int? = nil,
    overview: String? = nil,
    poster: String? = nil,
    backdrop: String? = nil,
    position: Double? = nil,
    duration: Double? = nil,
    rating: String? = nil,
    runtime: Int? = nil,
    missing: Int? = nil
) -> MediaItem {
    MediaItem(
        id: id,
        libraryId: library,
        title: title ?? id,
        year: year,
        overview: overview,
        posterUrl: poster,
        backdropUrl: backdrop,
        positionSeconds: position,
        durationSeconds: duration,
        contentRating: rating,
        runtime: runtime,
        missingSince: missing
    )
}

private func episode(
    _ id: String,
    library: String = "shows",
    show: String = "Show",
    season: Int = 1,
    number: Int = 2,
    year: Int? = nil,
    poster: String? = nil,
    backdrop: String? = nil,
    position: Double? = nil,
    duration: Double? = nil
) -> MediaItem {
    MediaItem(
        id: id,
        libraryId: library,
        title: "Episode \(number)",
        year: year,
        posterUrl: poster,
        backdropUrl: backdrop,
        positionSeconds: position,
        durationSeconds: duration,
        episodeNumber: number,
        seasonNumber: season,
        showTitle: show
    )
}

private func tvEntry(
    _ id: String,
    library: String = "shows",
    title: String? = nil,
    year: Int? = nil,
    poster: String? = nil,
    backdrop: String? = nil,
    rating: String? = nil
) -> LibraryEntry {
    .tv(
        show: Show(
            id: id,
            libraryId: library,
            title: title ?? id,
            year: year,
            posterUrl: poster,
            backdropUrl: backdrop,
            contentRating: rating
        ),
        seasons: []
    )
}

private func decodedTVEntry(
    _ id: String,
    library: String = "shows",
    title: String,
    year: Int? = nil,
    poster: String? = nil,
    backdrop: String? = nil,
    rating: String? = nil,
    episodeCount: Int? = nil
) throws -> LibraryEntry {
    var fields = [
        "\"id\":\"\(id)\"",
        "\"library_id\":\"\(library)\"",
        "\"title\":\"\(title)\"",
    ]
    if let year { fields.append("\"year\":\(year)") }
    if let poster { fields.append("\"poster_url\":\"\(poster)\"") }
    if let backdrop { fields.append("\"backdrop_url\":\"\(backdrop)\"") }
    if let rating { fields.append("\"content_rating\":\"\(rating)\"") }
    let showJSON = "{" + fields.joined(separator: ",") + "}"
    let payload: String
    if let episodeCount {
        payload = "{\"kind\":\"tv\",\"show\":\(showJSON),\"episode_count\":\(episodeCount)}"
    } else {
        payload = "{\"kind\":\"tv\",\"show\":\(showJSON),\"seasons\":[]}"
    }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(LibraryEntry.self, from: Data(payload.utf8))
}

private func feed(
    libraries: [MediaLibrary] = [moviesLibrary, showsLibrary, musicLibrary],
    featured: [LibraryEntry] = [],
    continueWatching: [MediaItem] = [],
    upNext: [MediaItem] = [],
    favorites: [MediaItem] = [],
    recentlyAdded: [HomeLibraryRow] = []
) -> HomeResponse {
    HomeResponse(
        libraries: libraries,
        featured: featured,
        continueWatching: continueWatching,
        upNext: upNext,
        favorites: favorites,
        recentlyAdded: recentlyAdded
    )
}

private let englishStrings = AppStrings.forLocale(.en)
private let englishLocale = AppLocale.en.foundationLocale
private let dayZero = Date(timeIntervalSince1970: 0)
private let dayOne = Date(timeIntervalSince1970: 86_400)

private func snapshot(
    _ feed: HomeResponse,
    date: Date = dayZero,
    locale: AppLocale = .en,
    showsRating: Bool = true,
    showsSpotlight: Bool = true
) -> MacHomeFeedSnapshot {
    MacHomeFeedSnapshot(
        feed: feed,
        date: date,
        strings: AppStrings.forLocale(locale),
        locale: locale.foundationLocale,
        showsRating: showsRating,
        showsSpotlight: showsSpotlight
    )
}

private func pngData(width: Int, height: Int) -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let info = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: info
    ) else { return Data() }
    context.setFillColor(red: 0.09, green: 0.55, blue: 0.52, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else { return Data() }
    guard let data = CFDataCreateMutable(nil, 0) else { return Data() }
    guard let destination = CGImageDestinationCreateWithData(
        data,
        "public.png" as CFString,
        1,
        nil
    ) else { return Data() }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return Data() }
    return data as Data
}

private func macHomeLuminance(_ rep: NSBitmapImageRep, x: Int, y: Int) -> CGFloat {
    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return 0 }
    return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
}

private func macHomeRelativeLuminance(red: CGFloat, green: CGFloat, blue: CGFloat) -> Double {
    func linear(_ value: CGFloat) -> Double {
        let channel = max(0, min(1, Double(value)))
        return channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
}

private actor LoadCounter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

private actor ArtworkGate {
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]

    func wait(_ name: String, started: AsyncStream<String>.Continuation) async {
        await withCheckedContinuation { continuation in
            waiters[name] = continuation
            started.yield(name)
        }
    }

    func release(_ name: String) {
        waiters.removeValue(forKey: name)?.resume()
    }
}

private actor ArtworkDecodeGate {
    private let entries: AsyncStream<String>.Continuation
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    private var active = 0
    private var peak = 0
    private var released = false

    init(entries: AsyncStream<String>.Continuation) {
        self.entries = entries
    }

    func enter(_ name: String) async {
        active += 1
        peak = max(peak, active)
        entries.yield(name)
        if !released {
            await withCheckedContinuation { continuation in
                if released {
                    continuation.resume()
                } else {
                    waiters[name] = continuation
                }
            }
        }
        active -= 1
    }

    func releaseAll() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending.values {
            continuation.resume()
        }
    }

    var peakConcurrency: Int { peak }
}

private struct GatedArtworkDecoder: MacArtworkDecoding {
    let gate: ArtworkDecodeGate
    let inner: MacArtworkDecoder

    func decode(_ data: Data, rendition: MacArtworkRendition) async -> MacDecodedArtwork? {
        await gate.enter(UUID().uuidString)
        return await inner.decode(data, rendition: rendition)
    }
}

private struct MacHomeRailProbeItem: Identifiable {
    let id: Int
}

private struct MacHomeRailProbeLabel: View {
    let index: Int
    @Environment(\.macHomeArtworkActive) private var isActive

    var body: some View {
        Text(isActive ? "rail-\(index)-near" : "rail-\(index)-far")
            .frame(width: 120, height: 220)
    }
}

private final class MacArtworkURLProtocol: URLProtocol {
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: (@Sendable (URLRequest) -> Data)?
        private var lastRequest: URLRequest?

        func install(_ handler: @escaping @Sendable (URLRequest) -> Data) {
            lock.withLock {
                self.handler = handler
                lastRequest = nil
            }
        }

        func handle(_ request: URLRequest) -> Data? {
            lock.withLock {
                lastRequest = request
                return handler?(request)
            }
        }

        var recorded: URLRequest? {
            lock.withLock { lastRequest }
        }
    }

    private static let state = State()

    static func install(_ handler: @escaping @Sendable (URLRequest) -> Data) {
        state.install(handler)
    }

    static var lastRequest: URLRequest? {
        state.recorded
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let data = Self.state.handle(request),
              let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: 200,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "image/png"]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Mac Home", .timeLimit(.minutes(1)))
@MainActor
struct MacHomeTests {
    @Test("Local Home resume keeps one actionable card and the exact copy, including RTL")
    func hostedLocalResume() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "https://mariner.test")))
        let copy = HomeLocalContinueWatching(
            itemID: "film", downloadID: "chosen", title: "Harbor",
            resume: PlaybackState(
                mediaItemId: "film", positionSeconds: 180, durationSeconds: 240,
                completed: false, updatedAt: 12
            )
        )
        let local = HomeLocalContinueWatchingResolution(inProgress: [copy], completed: [:])
        let item = movie("film", title: "Harbor", position: 15, duration: 600, rating: "PG-13")
        for language in AppLocale.allCases {
            let strings = AppStrings.forLocale(language)
            let locale = language.foundationLocale
            let offline = language == .ar || language == .en
            let result = MacHomeFeedSnapshot(
                feed: feed(continueWatching: offline ? [] : [item]),
                date: dayZero, strings: strings, locale: locale, showsRating: false,
                showsSpotlight: true, localContinueWatching: local
            )
            #expect(result.emptyState == nil)
            #expect(result.continueWatching.count == 1)
            let card = try #require(result.continueWatching.first)
            #expect(card.progress == 0.75)
            #expect(card.subtitle == strings.homeMinutesLeft(minutes: 1))
            if offline {
                #expect(result.spotlight == nil)
            } else {
                let lead = try #require(result.spotlight)
                #expect(lead.progress == card.progress)
                #expect(lead.duration == 240)
                #expect(lead.metadata == card.subtitle)
                #expect(lead.localDownloadID == "chosen")
            }
            let size = CGSize(width: 640, height: offline ? 420 : 1120)
            let metrics = MacHomeLayoutMetrics(
                viewport: size, layout: .marinerDark, typeSize: .accessibility2
            )
            var requests: [MacPlayerRequest] = []
            var opened: [MacMediaTarget] = []
            let root = VStack {
                if let lead = result.spotlight {
                    MacHomeSpotlightView(
                        presentation: lead, client: client, metrics: metrics,
                        onOpen: { opened.append($0) }
                    )
                }
                MacHomeContinueWatchingRow(
                    cards: result.continueWatching, client: client, metrics: metrics,
                    onOpen: { opened.append($0) }
                )
            }
            .environment(\.macPlayOffline, { requests.append(.offline(itemId: $0, downloadID: $1)) })
            .environment(\.macPlay, { requests.append(.online($0)) })
            .environment(\.macPlayOnline, { requests.append(.onlineServer($0)) })
            .environment(\.locale, locale)
            .environment(\.layoutDirection, language.direction == .rtl ? .rightToLeft : .leftToRight)
            .modifier(MacEasyReadingModifier(enabled: true))
            .dynamicTypeSize(.accessibility2)
            .marinerThemeContext(.marinerDark)
            let host = MacPartyHost(root: root, size: size)
            defer { host.tearDown() }
            try await macPartyWait("local Home resume control in \(language.rawValue)") {
                host.layout()
                return host.exists(identifier: "home.continueWatching.play.film")
            }
            let label = "\(strings.home.resume), Harbor"
            let details = strings.openDetails("Harbor")
            let ax = host.accessibilitySnapshot()
            #expect(ax.contains(details) == !offline)
            #expect(ax.contains(MacHomeFormatting.percentText(0.75, locale: locale)))
            let remaining = try #require(card.subtitle)
            #expect(ax.contains(remaining))
            let bitmap = try host.bitmap()
            #expect(bitmap.distinctColors > 8)
            Attachment.record(bitmap.png, named: "mac-home-resume-\(language.rawValue).png")
            #expect(ax.contains(label))
            try #require(host.press(identifier: "home.continueWatching.play.film"))
            try await macPartyWait("local Home action") { !requests.isEmpty }
            #expect(requests == [.offline(itemId: "film", downloadID: "chosen")])
            #expect(opened.isEmpty)
            if !offline {
                try #require(host.press(identifier: "home.details.film"))
                try await macPartyWait("Home card details") { opened == [.item("film")] }
                #expect(requests.count == 1)
                try #require(host.press(identifier: "home.spotlight.play"))
                try await macPartyWait("spotlight resumes the same copy") { requests.count == 2 }
                #expect(requests.last == .offline(itemId: "film", downloadID: "chosen"))
            }
        }
    }

    @Test("Enriched local-only card exposes real details and exact rendition resume without connectivity")
    func enrichedLocalResumeDetails() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "https://mariner.test")))
        let copy = HomeLocalContinueWatching(
            itemID: "film", downloadID: "chosen", title: "Local File",
            resume: PlaybackState(
                mediaItemId: "film", positionSeconds: 180, durationSeconds: 240,
                completed: false, updatedAt: 12
            )
        )
        let local = HomeLocalContinueWatchingResolution(inProgress: [copy], completed: [:])
        let metadata = LocalItemMetadata(
            id: "film",
            libraryId: "movies",
            title: "Harbor Lights",
            year: 2020,
            posterUrl: "/api/v1/items/film/images/poster",
            backdropUrl: "/api/v1/items/film/images/backdrop"
        )
        let enriched = MacHomeFeedSnapshot(
            feed: feed(continueWatching: []),
            date: dayZero,
            strings: englishStrings,
            locale: englishLocale,
            showsRating: false,
            showsSpotlight: true,
            localContinueWatching: local,
            localLibraryItems: ["film": metadata]
        )
        let card = try #require(enriched.continueWatching.first)
        #expect(card.title == "Harbor Lights")
        #expect(card.artPath == "/api/v1/items/film/images/backdrop")
        #expect(card.opensDetails)
        #expect(card.isLocalOnly)
        #expect(card.target == .item("film"))
        #expect(card.localDownloadID == "chosen")
        #expect(card.mediaItem == nil)
        #expect(card.serverPlayableItem == nil)
        #expect(card.progress == 0.75)
        #expect(card.subtitle?.contains("2020") == true)

        let displayOnly = LocalItemMetadata(
            id: "film",
            libraryId: "movies",
            title: "Harbor Lights",
            year: 2020
        )
        let display = MacHomeFeedSnapshot(
            feed: feed(continueWatching: []),
            date: dayZero,
            strings: englishStrings,
            locale: englishLocale,
            showsRating: false,
            showsSpotlight: true,
            localContinueWatching: local,
            localLibraryItems: ["film": displayOnly]
        )
        let size = CGSize(width: 640, height: 420)
        let metrics = MacHomeLayoutMetrics(
            viewport: size,
            layout: .marinerDark,
            typeSize: .large
        )
        var requests: [MacPlayerRequest] = []
        var opened: [MacMediaTarget] = []
        let root = MacHomeContinueWatchingRow(
            cards: display.continueWatching,
            client: client,
            metrics: metrics,
            onOpen: { opened.append($0) }
        )
        .environment(\.macPlayOffline, { requests.append(.offline(itemId: $0, downloadID: $1)) })
        .environment(\.macPlay, { requests.append(.online($0)) })
        .environment(\.macPlayOnline, { requests.append(.onlineServer($0)) })
        .environment(\.locale, englishLocale)
        .environment(\.layoutDirection, .leftToRight)
        .marinerThemeContext(.marinerDark)
        let host = MacPartyHost(root: root, size: size)
        defer { host.tearDown() }
        try await macPartyWait("enriched Home details and resume controls") {
            host.layout()
            return host.exists(identifier: "home.details.film")
                && host.exists(identifier: "home.continueWatching.play.film")
        }
        let ax = host.accessibilitySnapshot()
        #expect(ax.contains(englishStrings.openDetails("Harbor Lights")))
        #expect(ax.contains("\(englishStrings.home.resume), Harbor Lights"))
        #expect(ax.contains(MacHomeFormatting.percentText(0.75, locale: englishLocale)))
        try #require(host.press(identifier: "home.details.film"))
        try await macPartyWait("enriched local Home details") { opened == [.item("film")] }
        #expect(requests.isEmpty)
        try #require(host.press(identifier: "home.continueWatching.play.film"))
        try await macPartyWait("enriched local Home resume") {
            requests == [.offline(itemId: "film", downloadID: "chosen")]
        }
        #expect(opened == [.item("film")])

        let missing = MacHomeFeedSnapshot(
            feed: feed(continueWatching: []),
            date: dayZero,
            strings: englishStrings,
            locale: englishLocale,
            showsRating: false,
            showsSpotlight: true,
            localContinueWatching: local,
            localLibraryItems: [:]
        )
        let missingCard = try #require(missing.continueWatching.first)
        #expect(missingCard.title == "Local File")
        #expect(!missingCard.opensDetails)
        #expect(missingCard.target == .item("film"))
        #expect(missingCard.localDownloadID == "chosen")
    }

    @Test("resume spotlight promotes the first playable item while Continue watching keeps every eligible title")
    func resumeSpotlightKeepsDedicatedRow() async throws {
        let resume = movie(
            "resume",
            year: 2021,
            overview: "  A voyage.  ",
            poster: "/poster.jpg",
            backdrop: "/backdrop.jpg",
            position: 1500,
            duration: 3600,
            rating: "PG-13",
            runtime: 120
        )
        let other = movie("other", position: 30, duration: 90)
        let response = feed(
            featured: [.movie(movie("featured", year: 2020))],
            continueWatching: [resume, other],
            upNext: [episode("next")],
            favorites: [resume, movie("favorite")],
            recentlyAdded: [
                HomeLibraryRow(
                    library: moviesLibrary,
                    recentlyAdded: [.movie(resume), .movie(movie("new"))]
                ),
            ]
        )

        let snapshot = snapshot(response)
        let spotlight = try #require(snapshot.spotlight)
        #expect(spotlight.kind == .resume)
        #expect(spotlight.id == "resume")
        #expect(spotlight.label == englishStrings.home.continueWatching)
        #expect(spotlight.title == "resume")
        #expect(spotlight.overview == "A voyage.")
        #expect(spotlight.artPath == "/backdrop.jpg")
        #expect(spotlight.duration == 3600)
        #expect(spotlight.target == .item("resume"))
        let progress = try #require(spotlight.progress)
        #expect(abs(progress - 1500.0 / 3600.0) < 0.0001)
        let metadata = try #require(spotlight.metadata)
        let runtime = try #require(MediaFormatting.runtimeText(minutes: 120, locale: englishLocale))
        let minutesLeft = try #require(englishStrings.homeMinutesLeft(minutes: 35))
        #expect(metadata.contains("2021"))
        #expect(metadata.contains("PG-13"))
        #expect(metadata.contains(runtime))
        #expect(metadata.contains(minutesLeft))

        #expect(snapshot.continueWatching.map(\.id) == ["resume", "other"])
        #expect(snapshot.continueWatching.first?.target == .item("resume"))
        #expect(snapshot.continueWatching.last?.target == .item("other"))
        #expect(snapshot.upNext.map(\.id) == ["next"])
        #expect(snapshot.featured.map(\.id) == ["featured"])
        #expect(snapshot.favorites.map(\.id) == ["resume", "favorite"])
        #expect(snapshot.favorites.map(\.target) == [.item("resume"), .item("favorite")])
        #expect(snapshot.recentlyAdded.first?.items.map(\.id) == ["resume", "new"])
        #expect(snapshot.emptyState == nil)
    }

    @Test("up next spotlight excludes only its own row")
    func nextSpotlightExcludesOnlyOwnRow() async throws {
        let nextItem = episode("next", show: "Show", season: 2, number: 3)
        let later = episode("later", show: "Show", season: 2, number: 4)
        let response = feed(
            continueWatching: [movie("finished", position: 90, duration: 90)],
            upNext: [nextItem, later],
            favorites: [nextItem],
            recentlyAdded: [
                HomeLibraryRow(
                    library: showsLibrary,
                    recentlyAdded: [tvEntry("next", title: "Next Show"), .movie(movie("new"))]
                ),
            ]
        )

        let snapshot = snapshot(response)
        let spotlight = try #require(snapshot.spotlight)
        #expect(spotlight.kind == .next)
        #expect(spotlight.id == "next")
        #expect(spotlight.label == englishStrings.home.upNext)
        #expect(spotlight.target == .item("next"))
        #expect(spotlight.progress == nil)
        #expect(spotlight.duration == nil)
        let metadata = try #require(spotlight.metadata)
        #expect(metadata.contains(englishStrings.episodeCode(season: 2, episode: 3, locale: englishLocale)))
        #expect(metadata.contains("Show"))
        #expect(snapshot.upNext.map(\.id) == ["later"])
        #expect(snapshot.continueWatching.map(\.id) == ["finished"])
        #expect(snapshot.favorites.map(\.id) == ["next"])
        #expect(snapshot.recentlyAdded.first?.items.map(\.id) == ["next", "new"])
    }

    @Test("featured rotation targets shows and movies and excludes only the Featured row")
    func featuredSpotlightRotation() async throws {
        let tv = try decodedTVEntry(
            "show-1",
            title: "Harbor",
            year: 2020,
            poster: "/show.jpg",
            backdrop: "/show-backdrop.jpg",
            rating: "TV-14",
            episodeCount: 8
        )
        let filmEntry = LibraryEntry.movie(
            movie(
                "film-1",
                year: 1999,
                poster: "/film.jpg",
                rating: "PG-13",
                runtime: 136
            )
        )
        let response = feed(
            featured: [filmEntry, tv],
            recentlyAdded: [
                HomeLibraryRow(
                    library: moviesLibrary,
                    recentlyAdded: [filmEntry, .movie(movie("keep"))]
                ),
            ]
        )

        let dayZeroSnapshot = snapshot(response, date: dayZero)
        let leadMovie = try #require(dayZeroSnapshot.spotlight)
        #expect(leadMovie.kind == .featured)
        #expect(leadMovie.id == "film-1")
        #expect(leadMovie.label == englishStrings.home.featured)
        #expect(leadMovie.target == .item("film-1"))
        #expect(leadMovie.artPath == "/film.jpg")
        #expect(leadMovie.progress == nil)
        let movieMeta = try #require(leadMovie.metadata)
        #expect(movieMeta.contains("1999"))
        #expect(movieMeta.contains("PG-13"))
        #expect(dayZeroSnapshot.featured.map(\.id) == ["show-1"])
        #expect(dayZeroSnapshot.recentlyAdded.first?.items.map(\.id) == ["film-1", "keep"])
        let showCard = try #require(dayZeroSnapshot.featured.first)
        #expect(showCard.target == .show("show-1"))
        #expect(showCard.artPath == "/show.jpg")
        let showCardMeta = try #require(showCard.subtitle)
        #expect(showCardMeta.contains("TV"))
        #expect(showCardMeta.contains("2020"))
        #expect(showCardMeta.contains("TV-14"))
        #expect(showCardMeta.contains("8 episodes"))

        let dayOneSnapshot = snapshot(response, date: dayOne)
        let leadShow = try #require(dayOneSnapshot.spotlight)
        #expect(leadShow.kind == .featured)
        #expect(leadShow.id == "show-1")
        #expect(leadShow.title == "Harbor")
        #expect(leadShow.target == .show("show-1"))
        #expect(leadShow.artPath == "/show-backdrop.jpg")
        let showMeta = try #require(leadShow.metadata)
        #expect(showMeta.contains("TV"))
        #expect(showMeta.contains("2020"))
        #expect(showMeta.contains("TV-14"))
        #expect(showMeta.contains("8 episodes"))
        #expect(dayOneSnapshot.featured.map(\.id) == ["film-1"])
        #expect(dayOneSnapshot.featured.map(\.target) == [.item("film-1")])

        let restrictedMovie = snapshot(response, date: dayZero, showsRating: false)
        #expect(restrictedMovie.spotlight?.metadata?.contains("PG-13") == false)
        let restrictedShow = snapshot(response, date: dayOne, showsRating: false)
        #expect(restrictedShow.spotlight?.metadata?.contains("TV-14") == false)
        #expect(restrictedShow.featured.first?.subtitle?.contains("TV-14") == false)
    }

    @Test("hero none keeps the spotlight selection in its own row")
    func heroNoneDoesNotPromote() async throws {
        let resume = movie("resume", position: 10, duration: 100)
        let response = feed(
            featured: [.movie(movie("film"))],
            continueWatching: [resume, movie("second", position: 5, duration: 50)],
            upNext: [episode("next")]
        )

        let hidden = snapshot(response, showsSpotlight: false)
        #expect(hidden.spotlight == nil)
        #expect(hidden.continueWatching.map(\.id) == ["resume", "second"])
        #expect(hidden.upNext.map(\.id) == ["next"])
        #expect(hidden.featured.map(\.id) == ["film"])

        let shown = snapshot(response)
        #expect(shown.spotlight?.id == "resume")
        #expect(shown.continueWatching.map(\.id) == ["resume", "second"])
    }

    @Test("video-only Home filters music rows and reports catalogued empty states")
    func videoOnlyAndEmptyStates() async throws {
        let musicOnly = feed(
            libraries: [musicLibrary],
            featured: [.music(movie("song", library: "music"))],
            continueWatching: [movie("song2", library: "music", position: 10, duration: 100)],
            upNext: [movie("song3", library: "music")],
            favorites: [movie("song4", library: "music")],
            recentlyAdded: [
                HomeLibraryRow(
                    library: musicLibrary,
                    recentlyAdded: [.music(movie("song5", library: "music"))]
                ),
            ]
        )
        let empty = snapshot(musicOnly)
        #expect(empty.spotlight == nil)
        #expect(empty.continueWatching.isEmpty)
        #expect(empty.upNext.isEmpty)
        #expect(empty.featured.isEmpty)
        #expect(empty.favorites.isEmpty)
        #expect(empty.recentlyAdded.isEmpty)
        #expect(empty.emptyState == .noLibraries)
        #expect(!empty.hasRows)

        let mixedRow = HomeLibraryRow(
            library: moviesLibrary,
            recentlyAdded: [
                .movie(movie("film")),
                .music(movie("song", library: "music")),
                .movie(movie("film2")),
            ]
        )
        let musicRow = HomeLibraryRow(
            library: musicLibrary,
            recentlyAdded: [.music(movie("song2", library: "music"))]
        )
        let mixed = feed(
            featured: [.music(movie("song", library: "music")), .movie(movie("featured"))],
            continueWatching: [
                movie("resume", position: 20, duration: 100),
                movie("song", library: "music", position: 10, duration: 100),
            ],
            upNext: [episode("next"), movie("song2", library: "music")],
            favorites: [movie("song3", library: "music"), movie("favorite")],
            recentlyAdded: [musicRow, mixedRow]
        )
        let video = snapshot(mixed)
        #expect(video.spotlight?.id == "resume")
        #expect(video.continueWatching.map(\.id) == ["resume"])
        #expect(video.upNext.map(\.id) == ["next"])
        #expect(video.featured.map(\.id) == ["featured"])
        #expect(video.favorites.map(\.id) == ["favorite"])
        #expect(video.recentlyAdded.map(\.id) == ["movies"])
        #expect(video.recentlyAdded.first?.items.map(\.id) == ["film", "film2"])
        #expect(video.emptyState == nil)

        let noLibraries = snapshot(feed(libraries: []))
        #expect(noLibraries.emptyState == .noLibraries)
        let noItems = snapshot(
            feed(libraries: [MediaLibrary(id: "movies", name: "Movies", type: "movie", itemCount: 0)])
        )
        #expect(noItems.emptyState == .noItems)
        let noMedia = snapshot(
            feed(libraries: [MediaLibrary(id: "movies", name: "Movies", type: "movie", itemCount: 3)])
        )
        #expect(noMedia.emptyState == .noPresentableMedia)

        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let state = try #require(snapshot(feed(libraries: []), locale: locale).emptyState)
            #expect(state.title(in: strings) == strings.home.emptyTitle)
            #expect(state.message(in: strings) == strings.home.emptyAskOwner)
        }
    }

    @Test("metadata hides ratings for restricted profiles and uses catalogued locale strings")
    func metadataRestrictionsAndLocalization() async throws {
        let film = movie(
            "film",
            year: 2020,
            overview: "   ",
            poster: " /poster.jpg ",
            backdrop: "   ",
            position: 60,
            duration: 180,
            rating: "PG-13",
            runtime: 100
        )
        let filmFeed = feed(continueWatching: [film])
        let allowed = try #require(snapshot(filmFeed).spotlight)
        let allowedMeta = try #require(allowed.metadata)
        let runtime = try #require(MediaFormatting.runtimeText(minutes: 100, locale: englishLocale))
        let twoMinutes = try #require(englishStrings.homeMinutesLeft(minutes: 2))
        #expect(allowedMeta.contains("2020"))
        #expect(allowedMeta.contains("PG-13"))
        #expect(allowedMeta.contains(runtime))
        #expect(allowedMeta.contains(twoMinutes))
        #expect(allowed.overview == nil)
        #expect(allowed.artPath == "/poster.jpg")

        let restricted = try #require(snapshot(filmFeed, showsRating: false).spotlight)
        let restrictedMeta = try #require(restricted.metadata)
        #expect(!restrictedMeta.contains("PG-13"))
        #expect(restrictedMeta.contains("2020"))
        #expect(restrictedMeta.contains(runtime))

        let episodeItem = episode(
            "ep",
            show: "Harbor",
            season: 1,
            number: 2,
            position: 120,
            duration: 300
        )
        let episodeFeed = feed(libraries: [showsLibrary], continueWatching: [episodeItem])
        let en = try #require(snapshot(episodeFeed).spotlight)
        let enMeta = try #require(en.metadata)
        #expect(enMeta.contains(englishStrings.episodeCode(season: 1, episode: 2, locale: englishLocale)))
        #expect(enMeta.contains("Harbor"))
        let threeMinutes = try #require(englishStrings.homeMinutesLeft(minutes: 3))
        #expect(enMeta.contains(threeMinutes))

        let arabicStrings = AppStrings.forLocale(.ar)
        let arabic = try #require(snapshot(episodeFeed, locale: .ar).spotlight)
        let arabicMeta = try #require(arabic.metadata)
        #expect(arabic.label == arabicStrings.home.continueWatching)
        #expect(arabicMeta.contains("\u{200F}"))
        #expect(arabicMeta.contains("\u{2068}"))
        #expect(arabicMeta.contains(try #require(arabicStrings.homeMinutesLeft(minutes: 3))))

        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let candidate = try #require(snapshot(episodeFeed, locale: locale).spotlight)
            let minutes = try #require(strings.homeMinutesLeft(minutes: 3))
            #expect(candidate.label == strings.home.continueWatching)
            #expect(candidate.metadata?.contains(minutes) == true)
        }

        #expect(MacHomeFormatting.percentText(0.42, locale: englishLocale).contains("42"))
        #expect(MacHomeFormatting.percentText(.nan, locale: englishLocale).contains("0"))
    }

    @Test("card data maps movies and shows to targets and preserves server order")
    func cardTargetsAndOrder() async throws {
        let favoriteMovie = movie("b", year: 2000, poster: "/b.jpg")
        let favoriteEpisode = episode("a", show: "Show", poster: "/a.jpg")
        let tv = try decodedTVEntry(
            "show-2",
            title: "Harbor",
            year: 2020,
            poster: "/show.jpg",
            rating: "TV-14",
            episodeCount: 8
        )
        let filmEntry = LibraryEntry.movie(
            movie(
                "film-2",
                year: 1999,
                poster: "/film.jpg",
                rating: "PG-13",
                runtime: 120
            )
        )
        let response = feed(
            libraries: [moviesLibrary, showsLibrary],
            featured: [filmEntry, tv],
            favorites: [favoriteMovie, favoriteEpisode],
            recentlyAdded: [
                HomeLibraryRow(
                    library: moviesLibrary,
                    recentlyAdded: [tv, filmEntry, .music(movie("song", library: "music"))]
                ),
            ]
        )

        let shown = snapshot(response, showsRating: true, showsSpotlight: false)
        #expect(shown.featured.map(\.id) == ["film-2", "show-2"])
        #expect(shown.featured.map(\.target) == [.item("film-2"), .show("show-2")])
        #expect(shown.featured.first?.artPath == "/film.jpg")
        #expect(shown.featured.first?.subtitle?.contains("PG-13") == true)
        #expect(shown.featured.last?.subtitle?.contains("8 episodes") == true)
        #expect(shown.favorites.map(\.id) == ["b", "a"])
        #expect(shown.favorites.map(\.target) == [.item("b"), .item("a")])
        #expect(shown.favorites.first?.subtitle?.contains("2000") == true)
        #expect(shown.favorites.last?.subtitle?.contains("S1 E2") == true)
        #expect(shown.recentlyAdded.first?.title == "Movies")
        #expect(shown.recentlyAdded.first?.items.map(\.id) == ["show-2", "film-2"])
        #expect(
            shown.recentlyAdded.first?.items.map(\.target)
                == [.show("show-2"), .item("film-2")]
        )
        #expect(shown.continueWatching.isEmpty)
        #expect(shown.upNext.isEmpty)

        let restricted = snapshot(response, showsRating: false, showsSpotlight: false)
        #expect(restricted.featured.first?.subtitle?.contains("PG-13") == false)
        #expect(restricted.featured.last?.subtitle?.contains("TV-14") == false)
    }

    @Test("layout metrics keep a contained column and follow hero, flat chrome, density and large type")
    func layoutMetrics() async throws {
        let standard = MacHomeLayoutMetrics(
            viewport: CGSize(width: 2000, height: 1200),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        #expect(standard.horizontalPadding == 20)
        #expect(standard.contentWidth == 1240)
        #expect(standard.showsSpotlight)
        #expect(standard.usesCinematicStage)
        #expect(!standard.stacksSpotlight)
        #expect(!standard.usesSolidChrome)
        #expect(standard.stageArtHeight >= 200 && standard.stageArtHeight <= 560)
        #expect(standard.stageInset >= 24)
        #expect(standard.targetHeight == 44)
        #expect(standard.spotlightTextMaxWidth <= standard.contentWidth)
        #expect(abs(standard.cardAspectRatio - 2.0 / 3.0) < 0.0001)
        #expect(standard.posterRendition == .poster)
        #expect(!standard.stacksTogether)
        #expect(
            MacHomeLayoutMetrics.togetherColumnWidthRange.contains(standard.togetherColumnWidth)
        )
        #expect(standard.togetherColumnWidth == 320)

        let midWide = MacHomeLayoutMetrics(
            viewport: CGSize(width: 1000, height: 900),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        #expect(midWide.contentWidth == 960)
        #expect(!midWide.stacksTogether)
        #expect(
            MacHomeLayoutMetrics.togetherColumnWidthRange.contains(midWide.togetherColumnWidth)
        )
        #expect(midWide.togetherColumnWidth < standard.togetherColumnWidth)

        let narrow = MacHomeLayoutMetrics(
            viewport: CGSize(width: 800, height: 900),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        #expect(narrow.contentWidth == 760)
        #expect(narrow.stageArtHeight < standard.stageArtHeight)
        #expect(!narrow.stacksSpotlight)
        #expect(narrow.stacksTogether)
        #expect(
            MacHomeLayoutMetrics.togetherColumnWidthRange.contains(narrow.togetherColumnWidth)
        )

        let narrowWindow = MacHomeLayoutMetrics(
            viewport: CGSize(width: 600, height: 900),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        #expect(narrowWindow.contentWidth == 560)
        #expect(narrowWindow.stacksSpotlight)
        #expect(narrowWindow.stacksTogether)

        let short = MacHomeLayoutMetrics(
            viewport: CGSize(width: 2000, height: 450),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        #expect(short.stageArtHeight < standard.stageArtHeight)

        let largeType = MacHomeLayoutMetrics(
            viewport: CGSize(width: 2000, height: 1200),
            layout: MarinerThemeLayout(),
            typeSize: .accessibility2
        )
        #expect(largeType.isAccessibilityType)
        #expect(largeType.stacksSpotlight)
        #expect(largeType.stacksTogether)
        #expect(largeType.stageArtHeight >= standard.stageArtHeight)
        #expect(largeType.cardWidth > standard.cardWidth)
        #expect(largeType.wideCardWidth > standard.wideCardWidth)
        #expect(largeType.posterRendition == .card)

        let flat = MacHomeLayoutMetrics(
            viewport: CGSize(width: 1440, height: 900),
            layout: MarinerThemeLayout(chrome: .flat),
            typeSize: .large
        )
        #expect(flat.usesSolidChrome)
        #expect(!flat.usesCinematicStage)
        #expect(flat.stageArtHeight == 0)
        #expect(flat.showsSpotlight)

        let simple = MacHomeLayoutMetrics(
            viewport: CGSize(width: 1440, height: 900),
            layout: MarinerThemeLayout(hero: .simple),
            typeSize: .large
        )
        #expect(simple.showsSpotlight)
        #expect(!simple.usesCinematicStage)

        let none = MacHomeLayoutMetrics(
            viewport: CGSize(width: 1440, height: 900),
            layout: MarinerThemeLayout(hero: .none),
            typeSize: .large
        )
        #expect(!none.showsSpotlight)
        #expect(!none.usesCinematicStage)

        let compact = MacHomeLayoutMetrics(
            viewport: CGSize(width: 1440, height: 900),
            layout: MarinerThemeLayout(
                targets: .large,
                density: .compact,
                hero: .simple,
                cards: .poster
            ),
            typeSize: .large
        )
        let comfortable = MacHomeLayoutMetrics(
            viewport: CGSize(width: 1440, height: 900),
            layout: MarinerThemeLayout(
                targets: .large,
                density: .comfortable,
                hero: .simple,
                cards: .poster
            ),
            typeSize: .large
        )
        let spacious = MacHomeLayoutMetrics(
            viewport: CGSize(width: 1440, height: 900),
            layout: MarinerThemeLayout(
                targets: .large,
                density: .spacious,
                hero: .simple,
                cards: .poster
            ),
            typeSize: .large
        )
        #expect(compact.cardWidth < comfortable.cardWidth)
        #expect(comfortable.cardWidth < spacious.cardWidth)
        #expect(compact.wideCardWidth < comfortable.wideCardWidth)
        #expect(comfortable.wideCardWidth < spacious.wideCardWidth)
        #expect(compact.sectionSpacing < comfortable.sectionSpacing)
        #expect(comfortable.sectionSpacing < spacious.sectionSpacing)
        #expect(compact.rowSpacing < comfortable.rowSpacing)
        #expect(comfortable.rowSpacing < spacious.rowSpacing)
        #expect(compact.topPadding < comfortable.topPadding)
        #expect(comfortable.topPadding < spacious.topPadding)
        #expect(compact.targetHeight == 52)

        let boxed = MacHomeLayoutMetrics(
            viewport: CGSize(width: 2000, height: 900),
            layout: MarinerThemeLayout(content: .boxed, hero: .simple),
            typeSize: .large
        )
        #expect(boxed.contentWidth == 760)
        #expect(boxed.stacksTogether)

        let landscape = MacHomeLayoutMetrics(
            viewport: CGSize(width: 1440, height: 900),
            layout: MarinerThemeLayout(hero: .simple, cards: .landscape),
            typeSize: .large
        )
        #expect(landscape.usesLandscapeCards)
        #expect(landscape.cardWidth == landscape.wideCardWidth)
        #expect(abs(landscape.cardAspectRatio - 16.0 / 9.0) < 0.0001)
        #expect(landscape.posterRendition == .card)
    }

    @Test("Home and artwork expose the shell-facing initializers with exact labels")
    func shellFacingInitializers() async throws {
        let baseURL = try #require(URL(string: "http://127.0.0.1:7797"))
        let client = MarinerClient(baseURL: baseURL)
        let user = User(
            id: "u1",
            username: "viewer",
            isAdmin: false,
            profile: UserProfile(id: "p1", displayName: "Alex", kind: "standard")
        )
        let session = SessionStore.Session(
            serverURL: baseURL,
            token: "token",
            deviceToken: nil,
            user: user,
            client: client
        )
        let store = HomeStore()
        var opened: [MacMediaTarget] = []
        let view = MacHomeView(store: store, session: session) { target in
            opened.append(target)
        }
        #expect(view.store === store)
        #expect(view.session.id == session.id)
        guard case .idle = store.state else {
            Issue.record("Constructing MacHomeView must not start a load")
            return
        }
        view.onOpen(.show("show-1"))
        view.onOpen(.item("item-1"))
        #expect(opened == [.show("show-1"), .item("item-1")])

        let artwork = MacArtwork(client: client, path: "/api/v1/items/1/images/poster")
        #expect(artwork.path == "/api/v1/items/1/images/poster")
        let placeholder = MacArtwork(client: client, path: nil)
        #expect(placeholder.path == nil)
    }

    @Test("artwork loader decodes off-main, downsamples by rendition and caches")
    func artworkLoaderDownsamplesAndCaches() async throws {
        let namespace = UUID()
        let loader = MacArtworkLoader(namespace: namespace, waitForRetry: { _ in })
        let counter = LoadCounter()
        let data = pngData(width: 1200, height: 800)
        let cardKey = MacArtworkKey(
            namespace: namespace,
            path: "/api/v1/items/1/images/backdrop",
            rendition: .card
        )
        let first = try #require(await loader.image(for: cardKey) {
            await counter.increment()
            return data
        })
        #expect(max(first.width, first.height) == 800)
        let second = try #require(await loader.image(for: cardKey) {
            Issue.record("Cached artwork should not refetch")
            return Data()
        })
        #expect(second.width == first.width)
        #expect(second.height == first.height)
        #expect(await counter.value == 1)

        let backdropKey = MacArtworkKey(
            namespace: namespace,
            path: "/api/v1/items/1/images/backdrop",
            rendition: .backdrop
        )
        let backdrop = try #require(await loader.image(for: backdropKey) {
            await counter.increment()
            return data
        })
        #expect(max(backdrop.width, backdrop.height) == 1200)
        #expect(await counter.value == 2)
    }

    @Test("artwork loads through the authenticated MarinerClient boundary")
    func artworkLoaderUsesAuthenticatedClient() async throws {
        let data = pngData(width: 12, height: 12)
        MacArtworkURLProtocol.install { _ in data }
        let baseURL = try #require(URL(string: "http://127.0.0.1:7797"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacArtworkURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let urlSession = URLSession(configuration: configuration)
        let client = MarinerClient(
            baseURL: baseURL,
            token: "secret-token",
            deviceToken: "device-token",
            session: urlSession
        )
        let path = "/api/v1/items/42/images/poster"
        let key = MacArtworkKey(namespace: client.cacheNamespace, path: path)
        let loader = MacArtworkLoader(namespace: client.cacheNamespace, waitForRetry: { _ in })
        let image = try #require(await loader.image(for: key, path: path, client: client))
        #expect(image.width == 12)
        let request = try #require(MacArtworkURLProtocol.lastRequest)
        #expect(request.url?.path == path)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")
    }

    @Test("artwork loader deduplicates in-flight requests for the same key")
    func artworkLoaderDeduplicates() async throws {
        let namespace = UUID()
        let joined = AsyncStream<Void>.makeStream()
        let loader = MacArtworkLoader(
            namespace: namespace,
            waitForRetry: { _ in },
            onWaiterCountChange: { _, count in
                if count >= 2 { joined.continuation.yield(()) }
            }
        )
        let counter = LoadCounter()
        let data = pngData(width: 8, height: 8)
        let key = MacArtworkKey(namespace: namespace, path: "/poster")
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let first = Task {
            await loader.image(for: key) {
                await counter.increment()
                started.continuation.yield(())
                for await _ in release.stream { break }
                return data
            }
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        started.continuation.finish()
        let second = Task {
            await loader.image(for: key) {
                Issue.record("Duplicate in-flight load started")
                return Data()
            }
        }
        for await _ in joined.stream.prefix(1) {}
        joined.continuation.finish()
        release.continuation.yield(())
        release.continuation.finish()
        let images = await (first.value, second.value)
        #expect(images.0 != nil)
        #expect(images.1 != nil)
        #expect(await counter.value == 1)
    }

    @Test("artwork loader retries one transient transport failure but not missing art")
    func artworkLoaderRetriesTransientOnly() async throws {
        let namespace = UUID()
        let loader = MacArtworkLoader(namespace: namespace, waitForRetry: { _ in })
        let counter = LoadCounter()
        let data = pngData(width: 4, height: 4)
        let key = MacArtworkKey(namespace: namespace, path: "/transient")
        let recovered = await loader.image(for: key) {
            await counter.increment()
            if await counter.value == 1 {
                throw MarinerError.transport("offline")
            }
            return data
        }
        #expect(recovered != nil)
        #expect(await counter.value == 2)

        let missingKey = MacArtworkKey(namespace: namespace, path: "/missing")
        let missingCounter = LoadCounter()
        let missing = await loader.image(for: missingKey) {
            await missingCounter.increment()
            throw MarinerError.server(status: 404, code: nil, message: "missing")
        }
        #expect(missing == nil)
        #expect(await missingCounter.value == 1)
        let retried = try #require(await loader.image(for: missingKey) {
            await missingCounter.increment()
            return data
        })
        #expect(retried.width == 4)
        #expect(await missingCounter.value == 2)
    }

    @Test("artwork loader rejects invalid, oversized and pixel-heavy payloads and respects the cache budget")
    func artworkLoaderLimits() async throws {
        let namespace = UUID()
        let data = pngData(width: 20, height: 20)
        let loader = MacArtworkLoader(namespace: namespace, waitForRetry: { _ in })
        let invalid = await loader.image(for: MacArtworkKey(namespace: namespace, path: "/invalid")) {
            Data("not an image".utf8)
        }
        #expect(invalid == nil)
        let empty = await loader.image(for: MacArtworkKey(namespace: namespace, path: "/empty")) {
            Data()
        }
        #expect(empty == nil)

        let payloadLimited = MacArtworkLoader(
            namespace: namespace,
            maxPayloadBytes: 8,
            waitForRetry: { _ in }
        )
        let tooBig = await payloadLimited.image(
            for: MacArtworkKey(namespace: namespace, path: "/big")
        ) {
            data
        }
        #expect(tooBig == nil)

        let pixelLimited = MacArtworkLoader(
            namespace: namespace,
            maxDecodedPixels: 100,
            waitForRetry: { _ in }
        )
        let tooManyPixels = await pixelLimited.image(
            for: MacArtworkKey(namespace: namespace, path: "/pixels")
        ) {
            data
        }
        #expect(tooManyPixels == nil)

        let budgetLoader = MacArtworkLoader(
            namespace: namespace,
            cacheCostLimit: 1,
            waitForRetry: { _ in }
        )
        let budgetCounter = LoadCounter()
        let key = MacArtworkKey(namespace: namespace, path: "/budget")
        let first = await budgetLoader.image(for: key) {
            await budgetCounter.increment()
            return data
        }
        let second = await budgetLoader.image(for: key) {
            await budgetCounter.increment()
            return data
        }
        #expect(first != nil)
        #expect(second != nil)
        #expect(await budgetCounter.value == 2)
    }

    @Test("cancelling one consumer of a shared artwork load keeps it alive for the other")
    func artworkLoaderSharedCancellation() async throws {
        let namespace = UUID()
        let data = pngData(width: 4, height: 4)
        let joined = AsyncStream<Void>.makeStream()
        let loader = MacArtworkLoader(
            namespace: namespace,
            waitForRetry: { _ in },
            onWaiterCountChange: { _, count in
                if count == 2 {
                    joined.continuation.yield(())
                }
            }
        )
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let counter = LoadCounter()
        let key = MacArtworkKey(namespace: namespace, path: "/shared")
        let first = Task {
            await loader.image(for: key) {
                await counter.increment()
                started.continuation.yield(())
                for await _ in release.stream { break }
                return data
            }
        }
        var startedIterator = started.stream.makeAsyncIterator()
        _ = await startedIterator.next()
        started.continuation.finish()
        let second = Task {
            await loader.image(for: key) {
                Issue.record("Shared load should be reused")
                return Data()
            }
        }
        var joinedIterator = joined.stream.makeAsyncIterator()
        _ = await joinedIterator.next()
        joined.continuation.finish()
        first.cancel()
        #expect(await first.value == nil)
        release.continuation.yield(())
        release.continuation.finish()
        let secondImage = await second.value
        #expect(secondImage != nil)
        #expect(await counter.value == 1)
    }

    @Test("cancelling the last artwork consumer cancels the load and resolves nil")
    func artworkLoaderCancellation() async throws {
        let namespace = UUID()
        let loader = MacArtworkLoader(namespace: namespace, waitForRetry: { _ in })
        let data = pngData(width: 4, height: 4)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let key = MacArtworkKey(namespace: namespace, path: "/cancel")
        let task = Task {
            await loader.image(for: key) {
                started.continuation.yield(())
                for await _ in release.stream { break }
                return data
            }
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        started.continuation.finish()
        task.cancel()
        let result = await task.value
        #expect(result == nil)
        release.continuation.yield(())
        release.continuation.finish()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while loader.activeLoadCount > 0, ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(loader.activeLoadCount == 0)
    }

    @Test("switching accounts clears cached artwork, cancels pending waiters and fences late work")
    func artworkLoaderAccountIsolation() async throws {
        let oldNamespace = UUID()
        let newNamespace = UUID()
        let data = pngData(width: 6, height: 6)
        let oldKey = MacArtworkKey(
            namespace: oldNamespace,
            path: "/api/v1/items/1/images/poster"
        )
        let newKey = MacArtworkKey(
            namespace: newNamespace,
            path: "/api/v1/items/1/images/poster"
        )
        let loader = MacArtworkLoader(namespace: oldNamespace, waitForRetry: { _ in })
        let counter = LoadCounter()
        let cached = try #require(await loader.image(for: oldKey) {
            await counter.increment()
            return data
        })
        #expect(cached.width == 6)
        let fromCache = try #require(await loader.image(for: oldKey) {
            Issue.record("Old namespace cache should hit")
            return Data()
        })
        #expect(fromCache.width == 6)

        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let pendingKey = MacArtworkKey(
            namespace: oldNamespace,
            path: "/api/v1/items/2/images/poster"
        )
        let pending = Task {
            await loader.image(for: pendingKey) {
                started.continuation.yield(())
                for await _ in release.stream { break }
                return data
            }
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        started.continuation.finish()

        loader.setSession(newNamespace)
        #expect(loader.activeSessionNamespace == newNamespace)
        #expect(await pending.value == nil)
        let rejected = await loader.image(
            for: MacArtworkKey(namespace: oldNamespace, path: "/late")
        ) {
            Issue.record("Previous account namespace must not start work")
            return data
        }
        #expect(rejected == nil)

        let fresh = try #require(await loader.image(for: newKey) {
            await counter.increment()
            return data
        })
        #expect(fresh.width == 6)
        #expect(await counter.value == 2)

        loader.setSession(oldNamespace)
        let reloaded = try #require(await loader.image(for: oldKey) {
            await counter.increment()
            return data
        })
        #expect(reloaded.width == 6)
        #expect(await counter.value == 3)
        release.continuation.yield(())
        release.continuation.finish()
    }

    @Test("artwork loader bounds concurrent loads and starts queued work as slots free")
    func artworkLoaderConcurrencyWindow() async throws {
        let namespace = UUID()
        let enqueued = AsyncStream<Void>.makeStream()
        let loader = MacArtworkLoader(
            namespace: namespace,
            maxConcurrentLoads: 2,
            waitForRetry: { _ in },
            onWaiterCountChange: { _, count in
                if count == 1 { enqueued.continuation.yield(()) }
            }
        )
        let data = pngData(width: 4, height: 4)
        let gate = ArtworkGate()
        let started = AsyncStream<String>.makeStream()
        let tasks = (0..<4).map { index in
            let name = "img-\(index)"
            let key = MacArtworkKey(namespace: namespace, path: "/\(name)")
            return Task {
                await loader.image(for: key) {
                    await gate.wait(name, started: started.continuation)
                    return data
                }
            }
        }
        for await _ in enqueued.stream.prefix(tasks.count) {}
        enqueued.continuation.finish()
        var iterator = started.stream.makeAsyncIterator()
        let first = try #require(await iterator.next())
        let second = try #require(await iterator.next())
        #expect(loader.activeLoadCount == 2)
        #expect(loader.queuedLoadCount == 2)
        await gate.release(first)
        let third = try #require(await iterator.next())
        #expect(loader.activeLoadCount == 2)
        #expect(loader.queuedLoadCount == 1)
        #expect(![first, second].contains(third))
        await gate.release(second)
        let fourth = try #require(await iterator.next())
        #expect(Set([first, second, third, fourth]).count == 4)
        #expect(loader.activeLoadCount == 2)
        #expect(loader.queuedLoadCount == 0)
        started.continuation.finish()
        await gate.release(third)
        await gate.release(fourth)
        for task in tasks {
            let image = await task.value
            #expect(image != nil)
        }
    }

    @Test("Home rails near the viewport activate artwork while far rails keep placeholders")
    func homeViewportVisibility() async throws {
        #expect(
            MacHomeViewport.isNearViewport(
                frame: CGRect(x: 0, y: 0, width: 400, height: 200),
                viewportHeight: 600
            )
        )
        #expect(
            MacHomeViewport.isNearViewport(
                frame: CGRect(x: 0, y: 700, width: 400, height: 200),
                viewportHeight: 600
            )
        )
        #expect(
            !MacHomeViewport.isNearViewport(
                frame: CGRect(x: 0, y: 1200, width: 400, height: 200),
                viewportHeight: 600
            )
        )
        #expect(
            !MacHomeViewport.isNearViewport(
                frame: CGRect(x: 0, y: -1200, width: 400, height: 200),
                viewportHeight: 600
            )
        )
        #expect(
            MacHomeViewport.isNearViewport(
                frame: CGRect(x: 0, y: 5000, width: 400, height: 200),
                viewportHeight: .infinity
            )
        )
        #expect(!MacHomeViewport.isNearViewport(frame: .zero, viewportHeight: 600))

        let metrics = MacHomeLayoutMetrics(
            viewport: CGSize(width: 600, height: 360),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        let root = ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<6, id: \.self) { index in
                    MacHomeRow(
                        title: "Rail \(index)",
                        items: [MacHomeRailProbeItem(id: index)],
                        metrics: metrics
                    ) { item in
                        MacHomeRailProbeLabel(index: item.id)
                    }
                }
            }
        }
        .coordinateSpace(name: MacHomeViewport.coordinateSpaceName)
        .environment(\.macHomeViewportHeight, 360)
        .environment(\.marinerLayout, MarinerThemeLayout())
        .marinerThemeContext(.marinerDark)
        .frame(width: 600, height: 360)
        let host = MacPartyHost(root: root, size: CGSize(width: 600, height: 360))
        defer { host.tearDown() }
        try await macPartyWait("first Home rail near viewport") {
            host.accessibilitySnapshot().contains("rail-0-near")
        }
        try await host.settle()
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains("rail-0-near"))
        #expect(snapshot.contains("rail-5-far"))
        #expect(snapshot.contains("Rail 5"))
    }

    @Test("stage scrim darkens the reading edge in left-to-right and right-to-left layouts")
    func stageScrimMirrorsReadingEdge() throws {
        func render(_ direction: LayoutDirection) throws -> NSBitmapImageRep {
            let view = ZStack {
                Rectangle().fill(MarinerPalette.textFoam)
                MacHomeStageScrim()
            }
            .frame(width: 200, height: 40)
            .environment(\.layoutDirection, direction)
            .environment(\.locale, englishLocale)
            .marinerThemeContext(.marinerDark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }

        let ltr = try render(.leftToRight)
        let ltrLeft = macHomeLuminance(ltr, x: 10, y: 20)
        let ltrRight = macHomeLuminance(ltr, x: 190, y: 20)
        #expect(ltrLeft + 0.05 < ltrRight)

        let rtl = try render(.rightToLeft)
        let rtlLeft = macHomeLuminance(rtl, x: 10, y: 20)
        let rtlRight = macHomeLuminance(rtl, x: 190, y: 20)
        #expect(rtlRight + 0.05 < rtlLeft)
    }

    @Test("Home skeleton hero matches the stacked cinematic stage")
    func skeletonHeroMatchesStackedStage() {
        #expect(
            MacHomeSkeletonHeroStyle.resolve(usesCinematicStage: true, stacksSpotlight: false)
                == .overlay
        )
        #expect(
            MacHomeSkeletonHeroStyle.resolve(usesCinematicStage: true, stacksSpotlight: true)
                == .stacked
        )
        #expect(
            MacHomeSkeletonHeroStyle.resolve(usesCinematicStage: false, stacksSpotlight: false)
                == .simple
        )
        #expect(
            MacHomeSkeletonHeroStyle.resolve(usesCinematicStage: false, stacksSpotlight: true)
                == .simple
        )
        let metrics = MacHomeLayoutMetrics(
            viewport: CGSize(width: 600, height: 900),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        #expect(metrics.usesCinematicStage)
        #expect(metrics.stacksSpotlight)
        #expect(
            MacHomeSkeletonHeroStyle.resolve(
                usesCinematicStage: metrics.usesCinematicStage,
                stacksSpotlight: metrics.stacksSpotlight
            ) == .stacked
        )
    }

    @Test("resume spotlight accessible label keeps the visible Resume action")
    func resumeSpotlightAccessibilityLabel() {
        let en = AppStrings.forLocale(.en)
        let ar = AppStrings.forLocale(.ar)
        let resume = HomePlayAction(hasProgress: true, local: false, serverAllowsResume: true)
        #expect(resume.label(for: "Arrival", in: en) == "\(en.home.resume), Arrival")
        #expect(resume.label(for: "الوصول", in: ar) == "\(ar.home.resume), الوصول")
        let play = HomePlayAction(hasProgress: false, local: false, serverAllowsResume: true)
        #expect(play.label(for: "Arrival", in: en) == en.playNamed("Arrival"))
        #expect(play.label(for: "Episode", in: ar) == ar.playNamed("Episode"))
    }

    @Test("remounted artwork seeds from the cached image for the active account")
    func artworkSeedsFromCache() async throws {
        let baseURL = try #require(URL(string: "http://mariner.test:7797"))
        let client = MarinerClient(baseURL: baseURL)
        let data = pngData(width: 16, height: 24)
        let path = "/api/v1/items/9/images/poster"
        let loader = MacArtworkLoader(namespace: client.cacheNamespace, waitForRetry: { _ in })
        let key = MacArtworkKey(namespace: client.cacheNamespace, path: path, rendition: .card)
        let loaded = try #require(await loader.image(for: key) { data })
        #expect(loaded.width == 16)
        let cached = try #require(loader.cachedImage(for: key))
        #expect(cached.width == 16)
        #expect(loader.cachedImage(for: MacArtworkKey(namespace: client.cacheNamespace, path: "/missing.jpg")) == nil)
        #expect(loader.cachedImage(for: MacArtworkKey(namespace: UUID(), path: path)) == nil)

        let view = MacArtwork(client: client, path: path, loader: loader)
            .frame(width: 32, height: 48)
            .background(MarinerPalette.background)
            .marinerThemeContext(.marinerDark)
        let image = try macTestRenderImage(view)
        #expect(image.width == 32)
        #expect(image.height == 48)
        let rep = NSBitmapImageRep(cgImage: image)
        let color = try #require(rep.colorAt(x: 4, y: 4)?.usingColorSpace(.deviceRGB))
        #expect(color.greenComponent > 0.4)
        #expect(color.blueComponent > 0.35)
        #expect(color.redComponent < 0.25)
    }

    @Test("artwork loader default window allows ten bounded concurrent loads")
    func artworkLoaderDefaultConcurrencyWindow() async throws {
        #expect((8...12).contains(MacArtworkLoader.defaultMaxConcurrentLoads))
        let limit = MacArtworkLoader.defaultMaxConcurrentLoads
        let namespace = UUID()
        let enqueued = AsyncStream<Void>.makeStream()
        let loader = MacArtworkLoader(
            namespace: namespace,
            waitForRetry: { _ in },
            onWaiterCountChange: { _, count in
                if count == 1 { enqueued.continuation.yield(()) }
            }
        )
        let data = pngData(width: 4, height: 4)
        let gate = ArtworkGate()
        let started = AsyncStream<String>.makeStream()
        let total = limit + 2
        let tasks = (0..<total).map { index in
            let name = "img-\(index)"
            let key = MacArtworkKey(namespace: namespace, path: "/\(name)")
            return Task {
                await loader.image(for: key) {
                    await gate.wait(name, started: started.continuation)
                    return data
                }
            }
        }
        for await _ in enqueued.stream.prefix(total) {}
        enqueued.continuation.finish()
        var iterator = started.stream.makeAsyncIterator()
        var activeNames: [String] = []
        for _ in 0..<limit {
            if let name = await iterator.next() {
                activeNames.append(name)
            }
        }
        #expect(activeNames.count == limit)
        #expect(Set(activeNames).count == limit)
        #expect(loader.activeLoadCount == limit)
        #expect(loader.queuedLoadCount == total - limit)
        for name in activeNames {
            await gate.release(name)
        }
        var queuedNames: [String] = []
        for _ in 0..<(total - limit) {
            if let name = await iterator.next() {
                queuedNames.append(name)
            }
        }
        started.continuation.finish()
        #expect(queuedNames.count == total - limit)
        #expect(Set(activeNames + queuedNames).count == total)
        for name in queuedNames {
            await gate.release(name)
        }
        for task in tasks {
            let image = await task.value
            #expect(image != nil)
        }
    }

    @Test("artwork loader decodes independent images concurrently")
    func artworkLoaderDecodesConcurrently() async throws {
        let namespace = UUID()
        let entries = AsyncStream<String>.makeStream()
        let gate = ArtworkDecodeGate(entries: entries.continuation)
        let decoder = GatedArtworkDecoder(
            gate: gate,
            inner: MacArtworkDecoder(maxSourcePixels: MacArtworkLoader.defaultMaxDecodedPixels)
        )
        let loader = MacArtworkLoader(
            namespace: namespace,
            decoder: decoder,
            waitForRetry: { _ in }
        )
        let data = pngData(width: 4, height: 4)
        let keys = [
            MacArtworkKey(namespace: namespace, path: "/decode-a"),
            MacArtworkKey(namespace: namespace, path: "/decode-b"),
        ]
        let tasks = keys.map { key in
            Task {
                await loader.image(for: key) { data }
            }
        }
        let timeout = Task {
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            entries.continuation.finish()
        }
        var received: [String] = []
        var iterator = entries.stream.makeAsyncIterator()
        while received.count < keys.count, let name = await iterator.next() {
            received.append(name)
        }
        timeout.cancel()
        entries.continuation.finish()
        guard received.count == keys.count else {
            Issue.record("Independent artwork decodes did not overlap")
            await gate.releaseAll()
            for task in tasks {
                _ = await task.value
            }
            return
        }
        #expect(await gate.peakConcurrency == 2)
        #expect(loader.activeLoadCount == 2)
        await gate.releaseAll()
        for task in tasks {
            let image = await task.value
            #expect(image != nil)
        }
    }

    @Test("artwork loader prioritizes spotlight backdrops ahead of queued rail cards")
    func artworkLoaderPrioritizesSpotlightBackdrop() async throws {
        let namespace = UUID()
        let enqueued = AsyncStream<Void>.makeStream()
        let loader = MacArtworkLoader(
            namespace: namespace,
            maxConcurrentLoads: 1,
            waitForRetry: { _ in },
            onWaiterCountChange: { _, count in
                if count == 1 { enqueued.continuation.yield(()) }
            }
        )
        let data = pngData(width: 4, height: 4)
        let gate = ArtworkGate()
        let started = AsyncStream<String>.makeStream()
        let busyKey = MacArtworkKey(namespace: namespace, path: "/busy")
        let busy = Task {
            await loader.image(for: busyKey) {
                await gate.wait("/busy", started: started.continuation)
                return data
            }
        }
        var startedIterator = started.stream.makeAsyncIterator()
        #expect(await startedIterator.next() == "/busy")
        #expect(loader.activeLoadCount == 1)

        let queuedCardKey = MacArtworkKey(
            namespace: namespace,
            path: "/queued-card",
            rendition: .card
        )
        let queuedBackdropKey = MacArtworkKey(
            namespace: namespace,
            path: "/queued-backdrop",
            rendition: .backdrop
        )
        let queuedCard = Task {
            await loader.image(for: queuedCardKey) {
                await gate.wait("/queued-card", started: started.continuation)
                return data
            }
        }
        let queuedBackdrop = Task {
            await loader.image(for: queuedBackdropKey) {
                await gate.wait("/queued-backdrop", started: started.continuation)
                return data
            }
        }
        for await _ in enqueued.stream.prefix(3) {}
        enqueued.continuation.finish()
        #expect(loader.activeLoadCount == 1)
        #expect(loader.queuedLoadCount == 2)
        await gate.release("/busy")
        #expect(await startedIterator.next() == "/queued-backdrop")
        #expect(loader.queuedLoadCount == 1)
        await gate.release("/queued-backdrop")
        #expect(await startedIterator.next() == "/queued-card")
        await gate.release("/queued-card")
        started.continuation.finish()
        let images = await (busy.value, queuedCard.value, queuedBackdrop.value)
        #expect(images.0 != nil)
        #expect(images.1 != nil)
        #expect(images.2 != nil)
    }

    @Test("artwork renditions cap thumbnail, poster, card and backdrop decoding")
    func artworkRenditionCeilings() async throws {
        #expect(MacArtworkRendition.thumbnail.maxPixel == 192)
        #expect(MacArtworkRendition.poster.maxPixel == 560)
        #expect(MacArtworkRendition.card.maxPixel == 800)
        #expect(MacArtworkRendition.backdrop.maxPixel == 1920)

        let namespace = UUID()
        let loader = MacArtworkLoader(namespace: namespace, waitForRetry: { _ in })
        let data = pngData(width: 1200, height: 1800)
        let thumbnailKey = MacArtworkKey(
            namespace: namespace,
            path: "/rendition/poster",
            rendition: .thumbnail
        )
        let thumbnail = try #require(await loader.image(for: thumbnailKey) { data })
        #expect(max(thumbnail.width, thumbnail.height) == 192)
        let posterKey = MacArtworkKey(
            namespace: namespace,
            path: "/rendition/poster",
            rendition: .poster
        )
        let poster = try #require(await loader.image(for: posterKey) { data })
        #expect(max(poster.width, poster.height) == 560)
    }

    @Test("Home snapshot exposes its spotlight selection for the Together composition")
    func snapshotExposesSpotlightSelection() {
        let resume = movie("resume", position: 30, duration: 300)
        let resumeFeed = feed(
            continueWatching: [resume, movie("other", position: 10, duration: 100)],
            upNext: [episode("next")]
        )
        let resumeSnapshot = snapshot(resumeFeed, date: dayOne)
        #expect(resumeSnapshot.selection == .resume(resume))
        #expect(resumeSnapshot.selection == resumeFeed.videoFeed.spotlight(at: dayOne))
        #expect(resumeSnapshot.spotlight?.id == "resume")
        let hidden = snapshot(resumeFeed, date: dayOne, showsSpotlight: false)
        #expect(hidden.spotlight == nil)
        #expect(hidden.selection == resumeFeed.videoFeed.spotlight(at: dayOne))

        let featuredFeed = feed(featured: [
            .movie(movie("film-a")),
            .movie(movie("film-b")),
        ])
        let dayZeroSnapshot = snapshot(featuredFeed, date: dayZero)
        let dayOneSnapshot = snapshot(featuredFeed, date: dayOne)
        #expect(dayZeroSnapshot.selection == featuredFeed.videoFeed.spotlight(at: dayZero))
        #expect(dayOneSnapshot.selection == featuredFeed.videoFeed.spotlight(at: dayOne))
        #expect(dayZeroSnapshot.selection != dayOneSnapshot.selection)
    }

    @Test("artwork layer renders fit letterboxing and fill cropping upright")
    func artworkLayerContentModes() async throws {
        let data = try macHomeAsymmetricImageData()
        let client = MarinerClient(baseURL: try #require(URL(string: "http://mariner.test:7797")))
        let loader = MacArtworkLoader(namespace: client.cacheNamespace, waitForRetry: { _ in })
        let path = "/synthetic/asymmetric.png"
        let key = MacArtworkKey(namespace: client.cacheNamespace, path: path, rendition: .card)
        let loaded = try #require(await loader.image(for: key) { data })
        #expect(loaded.width == 160)
        #expect(loaded.height == 90)

        func render(_ mode: MacArtworkContentMode) throws -> NSBitmapImageRep {
            let view = MacArtwork(client: client, path: path, contentMode: mode, loader: loader)
                .frame(width: 200, height: 200)
                .background(MarinerPalette.background)
                .marinerThemeContext(.marinerDark)
            return NSBitmapImageRep(cgImage: try macTestRenderImage(view))
        }

        func color(
            _ rep: NSBitmapImageRep,
            _ x: Int,
            _ y: Int
        ) throws -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
            let color = try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
            return (color.redComponent, color.greenComponent, color.blueComponent)
        }

        let fit = try render(.fit)
        let fitLeft = try color(fit, 12, 100)
        #expect(fitLeft.red > 0.7 && fitLeft.green < 0.35 && fitLeft.blue < 0.35)
        let fitCenter = try color(fit, 100, 100)
        #expect(fitCenter.green > 0.6 && fitCenter.red < 0.4 && fitCenter.blue < 0.5)
        let fitRight = try color(fit, 188, 100)
        #expect(fitRight.blue > 0.6 && fitRight.red < 0.4 && fitRight.green < 0.5)
        let fitTop = try color(fit, 100, 8)
        #expect(fitTop.green < 0.4 && fitTop.red < 0.4)
        let fitBottom = try color(fit, 100, 192)
        #expect(fitBottom.green < 0.4 && fitBottom.red < 0.4)

        let fill = try render(.fill)
        let fillCenter = try color(fill, 100, 100)
        #expect(fillCenter.green > 0.6 && fillCenter.red < 0.4 && fillCenter.blue < 0.5)
        let fillTop = try color(fill, 100, 8)
        #expect(fillTop.green > 0.6 && fillTop.red < 0.4 && fillTop.blue < 0.5)
        let fillBottom = try color(fill, 100, 192)
        #expect(fillBottom.red > 0.7 && fillBottom.green > 0.7 && fillBottom.blue < 0.4)
    }

    @Test("Port Light placeholder keeps readable contrast in dark and light themes")
    func placeholderContrast() throws {
        let light = ThemeSnapshot(
            id: "mariner-light",
            name: "Mariner Light",
            colorScheme: "light",
            layout: ThemeLayout(),
            capabilities: ThemeCapabilities(),
            tokens: ThemeSnapshot.lightTokens
        )
        let themes = [("dark", ThemeSnapshot.marinerDark), ("light", light)]
        for (name, theme) in themes {
            let view = MacArtworkPlaceholder()
                .frame(width: 120, height: 120)
                .marinerThemeContext(theme)
            let rendered = try macTestRenderImage(view)
            let rep = NSBitmapImageRep(cgImage: rendered)
            var minimum = Double.greatestFiniteMagnitude
            var maximum = 0.0
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                        continue
                    }
                    let luminance = macHomeRelativeLuminance(
                        red: color.redComponent,
                        green: color.greenComponent,
                        blue: color.blueComponent
                    )
                    minimum = min(minimum, luminance)
                    maximum = max(maximum, luminance)
                }
            }
            let contrast = (maximum + 0.05) / (minimum + 0.05)
            #expect(contrast >= 4.5, "\(name) placeholder contrast \(contrast)")
        }
    }

    @Test("changing artwork path releases the previous decoded image")
    func artworkPathChangeReleasesPreviousImage() async throws {
        let data = pngData(width: 16, height: 24)
        let stub = MacPartyStubSession { request in
            if request.url?.path.hasPrefix("/api/v1/items/") == true {
                return .init(headers: ["Content-Type": "image/png"], body: data)
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let (_, session) = try macPartyMakeSession(stub: stub)
        let probe = MacHomeArtworkProbe()
        let loader = MacArtworkLoader(
            namespace: session.client.cacheNamespace,
            cacheCostLimit: 1,
            decoder: MacHomeProbeDecoder(
                probe: probe,
                inner: MacArtworkDecoder(
                    maxSourcePixels: MacArtworkLoader.defaultMaxDecodedPixels
                )
            ),
            waitForRetry: { _ in }
        )
        let model = MacHomeArtworkPathModel(
            client: session.client,
            path: "/api/v1/items/first/images/poster"
        )
        let host = MacPartyHost(
            root: MacHomeArtworkPathView(loader: loader, model: model),
            size: CGSize(width: 80, height: 120)
        )
        defer { host.tearDown() }
        try await macPartyWait("first artwork decoded", timeout: .seconds(5)) {
            probe.decodeCount >= 1
                && loader.activeLoadCount == 0
                && loader.queuedLoadCount == 0
        }
        try await host.settle()
        #expect(probe.liveImageCount == 1)

        model.path = "/api/v1/items/second/images/poster"
        try await macPartyWait("second artwork decoded", timeout: .seconds(5)) {
            probe.decodeCount >= 2
                && loader.activeLoadCount == 0
                && loader.queuedLoadCount == 0
        }
        try await host.settle()
        try await macPartyWait("previous artwork image released", timeout: .seconds(2)) {
            probe.liveImageCount <= 1
        }
        #expect(probe.liveImageCount == 1)

        model.path = nil
        try await macPartyWait("cleared artwork image released", timeout: .seconds(2)) {
            probe.liveImageCount == 0
        }
        let decodesAfterClear = probe.decodeCount
        try await Task.sleep(for: .milliseconds(180))
        #expect(probe.decodeCount == decodesAfterClear)
        #expect(probe.liveImageCount == 0)

        model.path = "   "
        try await Task.sleep(for: .milliseconds(120))
        #expect(probe.decodeCount == decodesAfterClear)
        #expect(probe.liveImageCount == 0)

        model.path = "/api/v1/items/third/images/poster"
        try await macPartyWait("restored artwork decoded", timeout: .seconds(5)) {
            probe.decodeCount == decodesAfterClear + 1
                && loader.activeLoadCount == 0
                && loader.queuedLoadCount == 0
        }
        try await host.settle()
        try await macPartyWait("restored artwork image available", timeout: .seconds(2)) {
            probe.liveImageCount == 1
        }
        try await Task.sleep(for: .milliseconds(180))
        #expect(probe.decodeCount == decodesAfterClear + 1)
        #expect(probe.liveImageCount == 1)

        let nextClient = MarinerClient(
            baseURL: try #require(URL(string: macPartyBaseURLString)),
            token: "second-token",
            deviceToken: nil,
            session: stub.session
        )
        loader.setSession(nextClient.cacheNamespace)
        model.client = nextClient
        model.path = "/api/v1/items/first/images/poster"
        try await macPartyWait("account artwork decoded", timeout: .seconds(5)) {
            probe.decodeCount == decodesAfterClear + 2
                && loader.activeLoadCount == 0
                && loader.queuedLoadCount == 0
        }
        try await host.settle()
        try await macPartyWait("previous account artwork image released", timeout: .seconds(2)) {
            probe.liveImageCount == 1
        }
        #expect(probe.liveImageCount == 1)
    }
}

@MainActor
@Observable
private final class MacHomeArtworkPathModel {
    var client: MarinerClient
    var path: String?

    init(client: MarinerClient, path: String?) {
        self.client = client
        self.path = path
    }
}

private struct MacHomeArtworkPathView: View {
    let loader: MacArtworkLoader
    @Bindable var model: MacHomeArtworkPathModel

    var body: some View {
        MacArtwork(client: model.client, path: model.path, loader: loader)
            .frame(width: 80, height: 120)
    }
}

private final class MacHomeArtworkProbe: @unchecked Sendable {
    private struct WeakImage {
        weak var value: CGImage?
    }

    private let lock = NSLock()
    private var decoded = 0
    private var images: [WeakImage] = []

    func record(_ image: CGImage?) {
        lock.withLock {
            decoded += 1
            if let image { images.append(WeakImage(value: image)) }
        }
    }

    var decodeCount: Int { lock.withLock { decoded } }
    var liveImageCount: Int { lock.withLock { images.filter { $0.value != nil }.count } }
}

private struct MacHomeProbeDecoder: MacArtworkDecoding {
    let probe: MacHomeArtworkProbe
    let inner: MacArtworkDecoder

    func decode(_ data: Data, rendition: MacArtworkRendition) async -> MacDecodedArtwork? {
        let result = await inner.decode(data, rendition: rendition)
        probe.record(result?.image)
        return result
    }
}

private func macHomeAsymmetricImageData() throws -> Data {
    let width = 160
    let height = 90
    let context = try #require(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    context.setFillColor(CGColor(red: 0.1, green: 0.8, blue: 0.2, alpha: 1))
    context.fill(bounds)
    context.setFillColor(CGColor(red: 0.95, green: 0.1, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 20, height: height))
    context.setFillColor(CGColor(red: 0.1, green: 0.2, blue: 0.95, alpha: 1))
    context.fill(CGRect(x: width - 20, y: 0, width: 20, height: height))
    context.setFillColor(CGColor(red: 0.95, green: 0.9, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 20, y: 0, width: width - 40, height: 10))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
        data,
        "public.png" as CFString,
        1,
        nil
    ))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}
