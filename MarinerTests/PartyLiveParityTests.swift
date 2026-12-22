import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import Mariner

@Suite("Party live playback controls")
@MainActor
struct PartyLiveControlsTests {
    private let client = MarinerClient(baseURL: URL(string: "http://mariner.test:7797")!, token: "test")
    private let noopModifiers = EventModifiers()

    @Test("volume and mute stay local, clamp to 0...100 and apply to the player")
    func localVolumeAndMute() {
        let model = PartyLivePlayerModel(partyId: "p1", client: client)
        defer { model.tearDown() }

        #expect(model.volumePercent == 70)
        #expect(!model.isMuted)
        #expect(abs(model.avPlayer.volume - 0.7) < 0.001)

        model.setVolumePercent(40)
        #expect(model.volumePercent == 40)
        #expect(abs(model.avPlayer.volume - 0.4) < 0.001)

        model.toggleMute()
        #expect(model.isMuted)
        #expect(model.effectiveVolumePercent == 0)
        #expect(model.avPlayer.volume == 0)
        model.toggleMute()
        #expect(!model.isMuted)
        #expect(model.volumePercent == 40)
        #expect(abs(model.avPlayer.volume - 0.4) < 0.001)

        model.adjustVolume(by: PlayerKeyboardMap.volumeStepPercent)
        #expect(!model.isMuted)
        #expect(model.volumePercent == 45)
        #expect(abs(model.avPlayer.volume - 0.45) < 0.001)

        model.setVolumePercent(150)
        #expect(model.volumePercent == 100)
        #expect(model.avPlayer.volume == 1)
        model.setVolumePercent(-20)
        #expect(model.volumePercent == 0)
        #expect(model.avPlayer.volume == 0)
    }

    @Test("shared keyboard map covers transport, local audio, skip, PiP, fullscreen and close")
    func keyboardMap() {
        #expect(PlayerKeyboardMap.shortcut(for: .space, characters: " ", modifiers: noopModifiers) == .togglePlayback)
        #expect(PlayerKeyboardMap.shortcut(for: .leftArrow, characters: "", modifiers: noopModifiers) == .seekBackward(seconds: 10))
        #expect(PlayerKeyboardMap.shortcut(for: .rightArrow, characters: "", modifiers: noopModifiers) == .seekForward(seconds: 10))
        #expect(PlayerKeyboardMap.shortcut(for: .upArrow, characters: "", modifiers: noopModifiers) == .volumeUp)
        #expect(PlayerKeyboardMap.shortcut(for: .downArrow, characters: "", modifiers: noopModifiers) == .volumeDown)
        #expect(PlayerKeyboardMap.shortcut(for: KeyEquivalent("k"), characters: "k", modifiers: noopModifiers) == .togglePlayback)
        #expect(PlayerKeyboardMap.shortcut(for: KeyEquivalent("K"), characters: "K", modifiers: [.shift]) == .togglePlayback)
        #expect(PlayerKeyboardMap.shortcut(for: KeyEquivalent("m"), characters: "m", modifiers: noopModifiers) == .toggleMute)
        #expect(PlayerKeyboardMap.shortcut(for: KeyEquivalent("s"), characters: "s", modifiers: noopModifiers) == .skipMarker)
        #expect(PlayerKeyboardMap.shortcut(for: KeyEquivalent("p"), characters: "p", modifiers: noopModifiers) == .togglePictureInPicture)
        #expect(PlayerKeyboardMap.shortcut(for: KeyEquivalent("f"), characters: "f", modifiers: noopModifiers) == .toggleFullScreen)
        #expect(PlayerKeyboardMap.shortcut(for: .escape, characters: "", modifiers: noopModifiers) == .close)
        #expect(PlayerKeyboardMap.shortcut(for: KeyEquivalent("k"), characters: "k", modifiers: [.command]) == nil)
        #expect(PlayerKeyboardMap.shortcut(for: KeyEquivalent("m"), characters: "m", modifiers: [.option]) == nil)
        #expect(PlayerKeyboardMap.shortcut(for: .space, characters: " ", modifiers: [.control]) == nil)
        #expect(PlayerKeyboardMap.shortcut(for: KeyEquivalent("x"), characters: "x", modifiers: noopModifiers) == nil)
    }

    @Test("party chrome labels and volume symbols stay localized")
    func chromeText() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(!PlayerChromeText.volumeLabel(strings).isEmpty)
            #expect(!PlayerChromeText.muteLabel(isMuted: false, strings: strings).isEmpty)
            #expect(!PlayerChromeText.muteLabel(isMuted: true, strings: strings).isEmpty)
            #expect(PlayerChromeText.volumeValue(strings, percent: 70).contains("70"))
            #expect(PlayerChromeText.volumeValue(strings, percent: 150).contains("100"))
            #expect(PlayerChromeText.volumeValue(strings, percent: -5).contains("0"))
        }
        #expect(PlayerChromeText.volumeSymbolName(percent: 70) == "speaker.wave.2.fill")
        #expect(PlayerChromeText.volumeSymbolName(percent: 40) == "speaker.wave.1.fill")
        #expect(PlayerChromeText.volumeSymbolName(percent: 90) == "speaker.wave.3.fill")
        #expect(PlayerChromeText.volumeSymbolName(percent: 70, isMuted: true) == "speaker.slash.fill")
        #expect(PlayerChromeText.volumeSymbolName(percent: 0) == "speaker.slash.fill")
    }

    @Test("party subtitle presentation badges and labels match the solo rules")
    func subtitleTrackPresentation() {
        let track = SubtitleTrack(
            id: "t1",
            mediaItemId: "m1",
            format: "srt",
            source: "embedded",
            servable: true,
            burnable: false,
            forced: true,
            hearingImpaired: true,
            language: "eng",
            title: "English"
        )
        let strings = AppStrings.english
        let badges = PlayerSubtitleTrackPresentation.badges(for: track, strings: strings)
        #expect(badges == [strings.player.subtitleForced, strings.player.subtitleSdh])
        #expect(PlayerSubtitleTrackPresentation.detail(for: track) == "ENG")
        #expect(
            PlayerSubtitleTrackPresentation.accessibilityLabel(
                title: track.label,
                detail: "ENG",
                badges: badges
            ) == "English, ENG, \(strings.player.subtitleForced), \(strings.player.subtitleSdh)"
        )
        let untitled = SubtitleTrack(
            id: "t2",
            mediaItemId: "m1",
            format: "srt",
            source: "embedded",
            servable: true,
            language: "eng"
        )
        #expect(PlayerSubtitleTrackPresentation.detail(for: untitled) == nil)
    }

    @Test("lobby live entry stays on cold live arrivals and enters once on a live transition")
    func lobbyLiveEntryGuard() {
        var coldLive = PartyLobbyLiveEntry()
        let coldLiveFirst = coldLive.evaluate(partyId: "p1", isMember: true, isLive: true)
        let coldLiveSecond = coldLive.evaluate(partyId: "p1", isMember: true, isLive: true)
        #expect(!coldLiveFirst)
        #expect(!coldLiveSecond)

        var lobby = PartyLobbyLiveEntry()
        let lobbyArrival = lobby.evaluate(partyId: "p1", isMember: true, isLive: false)
        let entered = lobby.evaluate(partyId: "p1", isMember: true, isLive: true)
        let enteredAgain = lobby.evaluate(partyId: "p1", isMember: true, isLive: true)
        #expect(!lobbyArrival)
        #expect(entered)
        #expect(!enteredAgain)

        var liveJoin = PartyLobbyLiveEntry()
        let joinArrival = liveJoin.evaluate(partyId: "p1", isMember: false, isLive: true)
        let joinedLive = liveJoin.evaluate(partyId: "p1", isMember: true, isLive: true)
        let joinedAgain = liveJoin.evaluate(partyId: "p1", isMember: true, isLive: true)
        #expect(!joinArrival)
        #expect(joinedLive)
        #expect(!joinedAgain)

        var nonMemberLobby = PartyLobbyLiveEntry()
        let nonMemberArrival = nonMemberLobby.evaluate(partyId: "p1", isMember: false, isLive: false)
        let stillNonMember = nonMemberLobby.evaluate(partyId: "p1", isMember: false, isLive: true)
        let stillNonMemberAgain = nonMemberLobby.evaluate(partyId: "p1", isMember: false, isLive: true)
        #expect(!nonMemberArrival)
        #expect(!stillNonMember)
        #expect(!stillNonMemberAgain)
    }
}

@Suite("iOS viewer parity copy and navigation")
@MainActor
struct ViewerParityCopyTests {
    private let client = MarinerClient(baseURL: URL(string: "http://mariner.test:7797")!, token: "test")

    @Test("new detail and home copy is present in every locale")
    func localizedCopy() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let genre = strings.openGenre("Drama")
            #expect(genre.contains("Drama"), "\(locale.rawValue)")
            #expect(genre != strings.detail.openGenreFormat, "\(locale.rawValue)")
            #expect(strings.detail.backToSeasonFormat.contains("%d"), "\(locale.rawValue)")
            #expect(strings.backToSeason(2).contains("2"), "\(locale.rawValue)")
            #expect(!strings.detail.backToSeason.isEmpty, "\(locale.rawValue)")
            #expect(!strings.home.moreToDiscover.isEmpty, "\(locale.rawValue)")
            #expect(strings.home.moreToDiscover != strings.home.featured, "\(locale.rawValue)")
            #expect(!strings.party.personalSubtitlesNote.isEmpty, "\(locale.rawValue)")
        }
    }

    @Test("featured rail heading uses More to discover only when a featured entry is promoted")
    func featuredRailCopy() {
        let english = AppStrings.english
        #expect(HomeRailCopy.featuredTitle(hasPromotedFeatured: false, strings: english) == english.home.featured)
        #expect(HomeRailCopy.featuredTitle(hasPromotedFeatured: true, strings: english) == "More to discover")
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(
                HomeRailCopy.featuredTitle(hasPromotedFeatured: true, strings: strings)
                    == strings.home.moreToDiscover
            )
            #expect(
                HomeRailCopy.featuredTitle(hasPromotedFeatured: false, strings: strings)
                    == strings.home.featured
            )
        }
    }

    @Test("party controls, chapters, subtitle overlay and genre chips render in English and Arabic")
    func renderedPartyAndDetailComponents() throws {
        let chapters = [
            MediaMarker(id: "c1", kind: "chapter", startSeconds: 0, title: "Opening"),
            MediaMarker(id: "c2", kind: "chapter", startSeconds: 300),
        ]
        let skipMarker = MediaMarker(id: "i1", kind: "intro", startSeconds: 5, endSeconds: 40)
        let controls = VStack(alignment: .leading, spacing: 12) {
            PlayerVolumeControlView(
                volumePercent: 60,
                isMuted: false,
                fill: MarinerPalette.surfaceContainer,
                onSetVolume: { _ in },
                onToggleMute: {}
            )
            PlayerChaptersSectionView(chapters: chapters, activeIndex: 1) { _ in }
            SkipMarkerPillView(marker: skipMarker, fill: MarinerPalette.overlayScrim, bottomPadding: 8) {}
                .frame(height: 80)
            SubtitleOverlayView(
                text: "This is a subtitle cue",
                style: SubtitleStyle(size: .large, color: .yellow, background: .solid, position: .low)
            )
            .frame(width: 320, height: 180)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)

        let english = try #require(
            RenderHarness.renderLocalized(controls, locale: .en, width: 390, height: 620)
        )
        #expect(english.hasVisibleContent)
        let arabic = try #require(
            RenderHarness.renderLocalized(controls, locale: .ar, width: 390, height: 620)
        )
        #expect(arabic.hasVisibleContent)
        #expect(english.sha256 != arabic.sha256)
    }

    @Test("episode back link, linked genre chips and wide Home cards render")
    func renderedDetailAndHomeParity() throws {
        let genres = [
            GenreSummary(id: "g1", name: "Drama", key: "drama"),
            GenreSummary(id: "g2", name: "Science Fiction", key: "science_fiction"),
        ]
        let detail = VStack(alignment: .leading, spacing: 12) {
            DetailHeroView(
                title: "Pilot",
                eyebrow: "Far Orbit",
                metadata: ["2024"],
                overview: "An episode overview.",
                backLinkTitle: AppStrings.english.backToSeason(2),
                backLinkDestination: .season("s2"),
                client: client
            )
            GenreChipRow(genres: genres)
        }
        .background(MarinerPalette.background)
        let english = try #require(
            RenderHarness.renderLocalized(detail, locale: .en, width: 390, height: 620)
        )
        #expect(english.hasVisibleContent)
        let arabic = try #require(
            RenderHarness.renderLocalized(detail, locale: .ar, width: 390, height: 620)
        )
        #expect(arabic.hasVisibleContent)
        #expect(english.sha256 != arabic.sha256)

        let playable = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            year: 2016,
            overview: "A linguist meets visitors.",
            positionSeconds: 600,
            durationSeconds: 6_900,
            favorited: false
        )
        let missing = MediaItem(
            id: "m2",
            libraryId: "movies",
            title: "Missing Source",
            year: 2020,
            missingSince: 1_700_000_000,
            favorited: false
        )
        let cards = HStack(alignment: .top, spacing: 12) {
            HomeWideCard(item: playable, client: client)
            HomeWideCard(item: missing, client: client)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)
        let cardsEnglish = try #require(
            RenderHarness.renderLocalized(cards, locale: .en, width: 500, height: 260)
        )
        #expect(cardsEnglish.hasVisibleContent)
        let cardsArabic = try #require(
            RenderHarness.renderLocalized(cards, locale: .ar, width: 500, height: 260)
        )
        #expect(cardsArabic.hasVisibleContent)
        #expect(cardsEnglish.sha256 != cardsArabic.sha256)
    }
}

private struct PartyHeartbeatStubResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data

    init(
        status: Int = 200,
        headers: [String: String] = ["Content-Type": "application/json"],
        json: String = "{}"
    ) {
        self.status = status
        self.headers = headers
        self.body = Data(json.utf8)
    }

    init(status: Int, text: String) {
        self.status = status
        self.headers = ["Content-Type": "text/event-stream"]
        self.body = Data(text.utf8)
    }
}

private final class PartyHeartbeatStubRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> PartyHeartbeatStubResponse

    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(_ handler: @escaping Handler, for token: String) {
        lock.withLock { handlers[token] = handler }
    }

    func handler(for token: String?) -> Handler? {
        guard let token else { return nil }
        return lock.withLock { handlers[token] }
    }

    func unregister(_ token: String) {
        lock.withLock { handlers[token] = nil }
    }
}

private final class PartyHeartbeatStubURLProtocol: URLProtocol {
    static let tokenHeader = "X-Mariner-Party-Heartbeat-Stub"
    fileprivate static let registry = PartyHeartbeatStubRegistry()

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: Self.tokenHeader),
              let handler = Self.registry.handler(for: token)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let stub = try handler(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: stub.status,
                      httpVersion: "HTTP/1.1",
                      headerFields: stub.headers
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty {
                client?.urlProtocol(self, didLoad: stub.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class PartyHeartbeatHandlerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: PartyHeartbeatStubRegistry.Handler

    init(_ handler: @escaping PartyHeartbeatStubRegistry.Handler) {
        self.handler = handler
    }

    func call(_ request: URLRequest) throws -> PartyHeartbeatStubResponse {
        let current = lock.withLock { handler }
        return try current(request)
    }
}

private final class PartyHeartbeatStubSession: @unchecked Sendable {
    let session: URLSession
    private let token: String
    private let box: PartyHeartbeatHandlerBox

    init(handler: @escaping PartyHeartbeatStubRegistry.Handler) {
        let token = UUID().uuidString
        self.token = token
        let box = PartyHeartbeatHandlerBox(handler)
        self.box = box
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PartyHeartbeatStubURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [
            PartyHeartbeatStubURLProtocol.tokenHeader: token,
        ]
        session = URLSession(configuration: configuration)
        PartyHeartbeatStubURLProtocol.registry.register({ try box.call($0) }, for: token)
    }

    func invalidate() {
        PartyHeartbeatStubURLProtocol.registry.unregister(token)
        session.invalidateAndCancel()
    }

    deinit {
        PartyHeartbeatStubURLProtocol.registry.unregister(token)
    }
}

private struct PartyHeartbeatRecordedRequest: Sendable {
    let method: String
    let path: String
    let body: Data

    init(_ request: URLRequest) {
        method = request.httpMethod ?? "GET"
        path = request.url?.path ?? ""
        if let body = request.httpBody {
            self.body = body
            return
        }
        guard let stream = request.httpBodyStream else {
            body = Data()
            return
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        body = data
    }

    var jsonObject: [String: Any]? {
        try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    }
}

private final class PartyHeartbeatRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [PartyHeartbeatRecordedRequest] = []

    var requests: [PartyHeartbeatRecordedRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        let recorded = PartyHeartbeatRecordedRequest(request)
        lock.withLock { storage.append(recorded) }
    }

    func controls() -> [PartyHeartbeatRecordedRequest] {
        requests.filter {
            $0.method == "POST" && $0.path == "/api/v1/parties/p1/control"
        }
    }
}

private func partyHeartbeatDetailJSON(playing: Bool, positionSeconds: Double) -> String {
    #"{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/poster.jpg","state":"live","created_by":{"user_id":"u1","display_name":"Ada","avatar_key":null},"seats":[{"user_id":"u1","display_name":"Ada","ready":true,"connected":true,"avatar_key":null}],"duration_seconds":600,"recent_chat":[],"transport":{"playing":\#(playing),"position_seconds":\#(positionSeconds),"paused_by":null,"session":{"session_id":"s1","session_start_seconds":0,"tier_names":["720p"],"subtitle_track_id":null}}}"#
}

private func partyHeartbeatDecodedTransport(
    playing: Bool,
    positionSeconds: Double
) throws -> PartyTransport {
    let json = #"{"playing":\#(playing),"position_seconds":\#(positionSeconds),"paused_by":null,"session":{"session_id":"s1","session_start_seconds":0,"tier_names":["720p"],"subtitle_track_id":null}}"#
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(PartyTransport.self, from: Data(json.utf8))
}

@Suite("iOS party live heartbeat guards")
@MainActor
struct PartyLiveHeartbeatGuardTests {
    private func makeModel(
        initialPlaying: Bool,
        initialPosition: Double
    ) async throws -> (
        stub: PartyHeartbeatStubSession,
        player: MiniPlayerFakePlayer,
        model: PartyLivePlayerModel,
        log: PartyHeartbeatRequestLog
    ) {
        let log = PartyHeartbeatRequestLog()
        let detail = partyHeartbeatDetailJSON(
            playing: initialPlaying,
            positionSeconds: initialPosition
        )
        let stub = PartyHeartbeatStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            switch (method, path) {
            case ("GET", "/api/v1/parties/p1"):
                return PartyHeartbeatStubResponse(json: detail)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return PartyHeartbeatStubResponse(json: "[]")
            case ("GET", "/api/v1/parties/p1/events"):
                return PartyHeartbeatStubResponse(status: 200, text: "")
            case ("POST", "/api/v1/parties/p1/control"):
                return PartyHeartbeatStubResponse(status: 204, json: "")
            default:
                return PartyHeartbeatStubResponse(
                    status: 404,
                    json: #"{"code":"not_found","message":"missing"}"#
                )
            }
        }
        let baseURL = try #require(URL(string: "http://mariner.test:7797"))
        let client = MarinerClient(
            baseURL: baseURL,
            token: "party-token",
            deviceToken: "party-device",
            session: stub.session
        )
        let player = MiniPlayerFakePlayer()
        let service = MiniPlayerFakeService()
        let model = PartyLivePlayerModel(
            partyId: "p1",
            client: client,
            enginePlayer: player,
            serviceOverride: service,
            systemIntegration: nil
        )
        await model.load(viewerId: "u1")
        return (stub, player, model, log)
    }

    @Test("iOS completion heartbeat stays clamped and replay seeks through the room without pausing")
    func completionHeartbeatGuard() async throws {
        let (stub, player, model, log) = try await makeModel(
            initialPlaying: true,
            initialPosition: 0
        )
        defer {
            model.tearDown()
            stub.invalidate()
        }

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(599.5))
        await model.engine.handle(.reachedEnd)
        #expect(model.position == 600)
        #expect(model.engine.hasReachedEnd)
        #expect(!model.isPlaying)
        #expect(!model.isSynced)
        let playCallsAtEnd = player.playCalls
        let seekCountAtEnd = player.seekCalls.count
        player.currentTimeSeconds = 600

        model.sync(try partyHeartbeatDecodedTransport(playing: true, positionSeconds: 603))
        #expect(model.position <= model.duration)
        #expect(model.position == 600)
        #expect(!model.isPlaying)
        #expect(model.engine.hasReachedEnd)
        #expect(!model.isSynced)
        #expect(player.playCalls == playCallsAtEnd)
        #expect(player.seekCalls.count == seekCountAtEnd)
        #expect(log.controls().isEmpty)

        await model.togglePlayback()
        let controls = log.controls()
        #expect(controls.count == 1)
        #expect(controls.last?.jsonObject?["action"] as? String == "seek")
        #expect((controls.last?.jsonObject?["position"] as? NSNumber)?.doubleValue == 0)
        #expect(controls.allSatisfy { $0.jsonObject?["action"] as? String != "pause" })

        model.sync(try partyHeartbeatDecodedTransport(playing: true, positionSeconds: 0))
        #expect(await MiniPlayerTestSupport.waitUntil(timeout: .seconds(1)) {
            player.seekCalls.last == 0
        })
        #expect(model.position == 0)
        #expect(!model.engine.hasReachedEnd)
        #expect(model.isPlaying)
        #expect(player.playCalls == playCallsAtEnd + 1)
        #expect(player.seekCalls.last == 0)
        #expect(model.isSynced)
    }

    @Test("iOS declined interruption heartbeat stays paused and Resume plays locally without room pause")
    func declinedInterruptionModelGuard() async throws {
        let (stub, player, model, log) = try await makeModel(
            initialPlaying: true,
            initialPosition: 10
        )
        defer {
            model.tearDown()
            stub.invalidate()
        }

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(10))
        #expect(model.isSynced)
        let playCallsBeforeInterruption = player.playCalls
        let seekCountBeforeInterruption = player.seekCalls.count

        model.engine.beginInterruption()
        await model.engine.handle(.timeControl(.paused))
        model.engine.endInterruption(shouldResume: false)
        #expect(model.engine.hasLocalPlaybackHold)
        #expect(!model.isPlaying)
        #expect(!model.isSynced)

        model.sync(try partyHeartbeatDecodedTransport(playing: true, positionSeconds: 12))
        #expect(model.position == 12)
        #expect(!model.isPlaying)
        #expect(model.engine.hasLocalPlaybackHold)
        #expect(!model.isSynced)
        #expect(player.playCalls == playCallsBeforeInterruption)
        #expect(player.seekCalls.count == seekCountBeforeInterruption)
        #expect(log.controls().isEmpty)

        await model.togglePlayback()
        #expect(log.controls().isEmpty)
        #expect(!model.engine.hasLocalPlaybackHold)
        #expect(model.isPlaying)
        #expect(model.isSynced)
        #expect(model.position == 12)
        #expect(player.playCalls == playCallsBeforeInterruption + 1)
        #expect(player.seekCalls.last == 12)
    }

    @Test("live teardown stops locally before one asynchronous leave request")
    func localTeardownBeforeSingleLeave() async throws {
        let (stub, _, model, log) = try await makeModel(
            initialPlaying: true,
            initialPosition: 10
        )
        defer {
            model.tearDown()
            stub.invalidate()
        }
        #expect(!model.engine.isTornDown)
        #expect(!model.leftParty)

        let leave = try #require(model.beginLeaveAndTearDown())
        #expect(model.engine.isTornDown)
        #expect(model.leftParty)
        #expect(model.beginLeaveAndTearDown() == nil)
        #expect(model.beginLeaveAfterTearDown() == nil)

        await leave.value
        let leaveRequests = log.requests.filter {
            $0.method == "POST" && $0.path == "/api/v1/parties/p1/leave"
        }
        #expect(leaveRequests.count == 1)
    }
}
