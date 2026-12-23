import Foundation
import Testing
@testable import MarinerKit

private func summary(
    id: String,
    itemId: String = "m1",
    itemTitle: String = "Arrival",
    posterUrl: String = "/poster.jpg",
    state: String = "live",
    seatCount: Int = 1,
    createdByName: String = "Nour"
) -> PartySummary {
    PartySummary(
        id: id,
        itemId: itemId,
        itemTitle: itemTitle,
        posterUrl: posterUrl,
        state: state,
        seatCount: seatCount,
        createdByName: createdByName,
        createdByAvatarKey: nil
    )
}

private func videoItem(
    _ id: String,
    title: String? = nil,
    libraryId: String = "movies",
    posterUrl: String? = "/poster.jpg",
    albumId: String? = nil,
    seasonId: String? = nil,
    episode: Int? = nil,
    season: Int? = nil,
    missingSince: Int? = nil
) -> MediaItem {
    MediaItem(
        id: id,
        libraryId: libraryId,
        title: title ?? id,
        posterUrl: posterUrl,
        episodeNumber: episode,
        seasonNumber: season,
        seasonId: seasonId,
        albumId: albumId,
        missingSince: missingSince
    )
}

private func partySeat(_ id: String, connected: Bool) -> PartySeat {
    PartySeat(
        userId: id,
        displayName: id,
        ready: false,
        connected: connected,
        avatarKey: nil
    )
}

private func partyDetail(
    id: String = "p-new",
    itemId: String = "m1",
    itemTitle: String = "Arrival",
    state: String = "live",
    seats: [PartySeat] = [partySeat("u1", connected: true)],
    createdByName: String = "Ada"
) -> PartyDetail {
    PartyDetail(
        id: id,
        itemId: itemId,
        itemTitle: itemTitle,
        posterUrl: "/poster.jpg",
        state: state,
        createdBy: PartyMember(userId: "u1", displayName: createdByName, avatarKey: nil),
        seats: seats,
        durationSeconds: 6960,
        recentChat: [],
        transport: nil
    )
}

private let summaryListJSON = #"[{"id":"p2","item_id":"m1","item_title":"Arrival","poster_url":"/poster.jpg","state":"lobby","seat_count":2,"created_by_name":"Nour","created_by_avatar_key":null},{"id":"p1","item_id":"m2","item_title":"Other","poster_url":"/other.jpg","state":"live","seat_count":1,"created_by_name":"Ada","created_by_avatar_key":null}]"#

private let liveOnlyJSON = #"[{"id":"p1","item_id":"m1","item_title":"Arrival","poster_url":"/poster.jpg","state":"live","seat_count":1,"created_by_name":"Nour","created_by_avatar_key":null}]"#

@Suite("Home together selection")
struct HomeTogetherSelectionTests {
    @Test("selects the first live room, then the first lobby room")
    func activeRoomOrder() {
        let lobby = summary(id: "lobby", state: "lobby")
        let liveFirst = summary(id: "live-first", state: "live")
        let liveSecond = summary(id: "live-second", state: "live")
        #expect(PartyDiscoverySelection.activeRoom(in: []) == nil)
        #expect(PartyDiscoverySelection.activeRoom(in: [lobby, liveFirst, liveSecond])?.id == "live-first")
        #expect(PartyDiscoverySelection.activeRoom(in: [summary(id: "queued", state: "queued"), lobby])?.id == "lobby")
        #expect(PartyDiscoverySelection.activeRoom(in: [summary(id: "", state: "live")]) == nil)
        #expect(PartyDiscoverySelection.activeRoom(in: [summary(id: "ending", state: "ended")]) == nil)
    }

    @Test("matches item detail rooms by exact item id and supported state")
    func exactItemParty() {
        let longer = summary(id: "p-longer", itemId: "m10", state: "live")
        let exactLobby = summary(id: "p-lobby", itemId: "m1", state: "lobby")
        #expect(PartyDiscoverySelection.party(forItem: "m1", in: [longer, exactLobby])?.id == "p-lobby")
        #expect(PartyDiscoverySelection.party(forItem: "m", in: [longer, exactLobby]) == nil)
        #expect(PartyDiscoverySelection.party(forItem: "", in: [exactLobby]) == nil)
        #expect(PartyDiscoverySelection.party(
            forItem: "m1",
            in: [summary(id: "p-ended", itemId: "m1", state: "ended")]
        ) == nil)
        #expect(PartyDiscoverySelection.party(
            forItem: "m1",
            in: [summary(id: "", itemId: "m1", state: "live")]
        ) == nil)
    }

    @Test("requires spotlight layout, full navigation and a successful party list")
    func spotlightGuards() {
        let movie = videoItem("m1", title: "Film", posterUrl: " /poster.jpg ")
        let selection = HomeSpotlight.resume(movie)
        let live = summary(id: "p-live", itemId: "m2", state: "live")
        #expect(HomeTogether.spotlight(
            selection: selection,
            parties: [live],
            partiesAvailable: false,
            showsSpotlight: true,
            fullNavigation: true
        ) == .hidden)
        #expect(HomeTogether.spotlight(
            selection: selection,
            parties: [],
            partiesAvailable: true,
            showsSpotlight: false,
            fullNavigation: true
        ) == .hidden)
        #expect(HomeTogether.spotlight(
            selection: selection,
            parties: [],
            partiesAvailable: true,
            showsSpotlight: true,
            fullNavigation: false
        ) == .hidden)
        #expect(HomeTogether.spotlight(
            selection: selection,
            parties: [],
            partiesAvailable: true,
            showsSpotlight: true,
            fullNavigation: true
        ) == .invite(itemId: "m1", title: "Film", posterUrl: "/poster.jpg"))
    }

    @Test("a room wins over the spotlight invitation")
    func roomWins() {
        let movie = videoItem("m1", title: "Film")
        let lobby = summary(id: "p-lobby", itemId: "m1", state: "lobby")
        let live = summary(id: "p-live", itemId: "m2", state: "live")
        let presentation = HomeTogether.spotlight(
            selection: .resume(movie),
            parties: [lobby, live],
            partiesAvailable: true,
            showsSpotlight: true,
            fullNavigation: true
        )
        #expect(presentation == .room(live))
    }

    @Test("offers starts for playable video movies and episodes only")
    func startEligibility() {
        let resume = HomeSpotlight.resume(videoItem("movie", title: "Movie"))
        #expect(HomeTogether.startItem(from: resume)?.id == "movie")

        let next = HomeSpotlight.next(videoItem("episode", libraryId: "tv", seasonId: "season"))
        #expect(HomeTogether.startItem(from: next)?.id == "episode")

        let featuredMovie = HomeSpotlight.featured(.movie(videoItem("featured", title: "Featured")))
        #expect(HomeTogether.startItem(from: featuredMovie)?.id == "featured")

        let show = Show(id: "show", libraryId: "tv", title: "Show")
        #expect(HomeTogether.startItem(from: .featured(.tv(show: show, seasons: []))) == nil)
        #expect(HomeTogether.startItem(from: .featured(.music(videoItem("song", libraryId: "music", albumId: "album")))) == nil)
        #expect(HomeTogether.startItem(from: .resume(videoItem("missing", missingSince: 10))) == nil)
        #expect(HomeTogether.startItem(from: .resume(videoItem("track", libraryId: "music", albumId: "album"))) == nil)
        #expect(HomeTogether.startItem(from: .empty) == nil)

        let hidden = HomeTogether.spotlight(
            selection: .featured(.tv(show: show, seasons: [])),
            parties: nil,
            partiesAvailable: true,
            showsSpotlight: true,
            fullNavigation: true
        )
        #expect(hidden == .hidden)

        let untrimmed = HomeTogether.spotlight(
            selection: .resume(videoItem("none", posterUrl: "   ")),
            parties: [],
            partiesAvailable: true,
            showsSpotlight: true,
            fullNavigation: true
        )
        #expect(untrimmed == .invite(itemId: "none", title: "none", posterUrl: nil))
    }
}

@Suite("Watch together localization")
struct WatchTogetherLocalizationTests {
    @Test("new strings interpolate and stay non-empty across all six locales")
    func localizedStrings() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(!strings.home.watchTogether.isEmpty)
            #expect(!strings.home.roomInvitation.isEmpty)
            #expect(!strings.home.openRoom.isEmpty)
            #expect(!strings.detail.sourceUnavailable.isEmpty)
            #expect(strings.homeRoomHost("Ada", 5).contains("Ada"))
            #expect(strings.homeRoomHost("Ada", 5).contains("5"))
            #expect(strings.homeRoomHost("Ada", 1) != strings.homeRoomHost("Ada", 2))
            #expect(strings.partyJoinWatching(3).contains("3"))
        }
    }
}

@Suite("Item action eligibility")
struct ItemActionEligibilityTests {
    @Test("a playable movie offers play, download, collection and watch together")
    func movieEligibility() {
        let item = videoItem("movie")
        let eligibility = ItemActionEligibility(item: item, libraryType: "movie")
        #expect(eligibility.canPlay)
        #expect(eligibility.canDownload)
        #expect(eligibility.canAddToCollection)
        #expect(eligibility.canTogether)
        #expect(!eligibility.isMissing)
        #expect(!eligibility.isMusic)
        #expect(!eligibility.isEpisode)
        #expect(!eligibility.playsOfflineCopyOnly)
    }

    @Test("episodes keep video actions but have no collection membership")
    func episodeEligibility() {
        let episode = videoItem(
            "episode",
            libraryId: "tv",
            seasonId: "season",
            episode: 2,
            season: 1
        )
        let eligibility = ItemActionEligibility(item: episode, libraryType: "tv")
        #expect(eligibility.isEpisode)
        #expect(!eligibility.canAddToCollection)
        #expect(eligibility.canPlay)
        #expect(eligibility.canDownload)
        #expect(eligibility.canTogether)
    }

    @Test("music can play and join collections but never starts rooms or downloads")
    func musicEligibility() {
        let track = videoItem("track", libraryId: "music", albumId: "album")
        let known = ItemActionEligibility(item: track, libraryType: "music")
        #expect(known.isMusic)
        #expect(known.canPlay)
        #expect(known.canAddToCollection)
        #expect(!known.canDownload)
        #expect(!known.canTogether)

        let typedLibrary = ItemActionEligibility(
            item: videoItem("track-2", libraryId: "music"),
            libraryType: "music"
        )
        #expect(typedLibrary.isMusic)
        #expect(!typedLibrary.canDownload)
        #expect(!typedLibrary.canTogether)

        let albumFallback = ItemActionEligibility(item: track, libraryType: nil)
        #expect(albumFallback.isMusic)
        #expect(!albumFallback.canDownload)
        #expect(!albumFallback.canTogether)
    }

    @Test("missing sources allow only verified local copies and keep collection")
    func missingSourceEligibility() {
        let missing = videoItem("missing", missingSince: 1700000000)
        let remote = ItemActionEligibility(item: missing, libraryType: "movie")
        #expect(remote.isMissing)
        #expect(!remote.canPlay)
        #expect(!remote.playsOfflineCopyOnly)
        #expect(!remote.canDownload)
        #expect(!remote.canTogether)
        #expect(remote.canAddToCollection)

        let local = ItemActionEligibility(item: missing, libraryType: "movie", hasLocalCopy: true)
        #expect(local.isMissing)
        #expect(local.canPlay)
        #expect(local.playsOfflineCopyOnly)
        #expect(!local.canDownload)
        #expect(!local.canTogether)
        #expect(local.canAddToCollection)
    }

    @Test("unknown library types fall back to item shape while other libraries stay closed")
    func unknownLibraryTypes() {
        let unknown = ItemActionEligibility(item: videoItem("unknown", libraryId: "loose"), libraryType: nil)
        #expect(unknown.canPlay)
        #expect(unknown.canDownload)
        #expect(unknown.canTogether)

        let other = ItemActionEligibility(item: videoItem("other", libraryId: "loose"), libraryType: "other")
        #expect(other.canPlay)
        #expect(!other.canDownload)
        #expect(!other.canTogether)
    }
}

@Suite("Party discovery gating")
struct PartyDiscoveryPolicyTests {
    @Test("Home polling stops when inactive, off-tab, behind a sheet or expired")
    func homePollingGates() {
        func polling(
            visible: Bool = true,
            tab: Int = 0,
            active: Bool = true,
            fullNavigation: Bool = true,
            spotlight: Bool = true,
            expired: Bool = false,
            sheet: Bool = false
        ) -> Bool {
            PartyDiscoveryPolicy.homePolling(
                isVisible: visible,
                selectedTab: tab,
                sceneActive: active,
                fullNavigation: fullNavigation,
                showsSpotlight: spotlight,
                authExpired: expired,
                sheetPresented: sheet
            )
        }
        #expect(polling())
        #expect(!polling(visible: false))
        #expect(!polling(tab: 1))
        #expect(!polling(active: false))
        #expect(!polling(fullNavigation: false))
        #expect(!polling(spotlight: false))
        #expect(!polling(expired: true))
        #expect(!polling(sheet: true))
        #expect(!PartyDiscoveryPolicy.homePolling(
            isVisible: true,
            selectedTab: 0,
            sceneActive: true,
            fullNavigation: true,
            showsSpotlight: true,
            authExpired: false,
            sheetPresented: false,
            layoutReady: false
        ))
    }

    @Test("Home pull refreshes require full navigation, spotlight and live auth")
    func homeEligibleGates() {
        #expect(PartyDiscoveryPolicy.homeEligible(
            fullNavigation: true,
            showsSpotlight: true,
            authExpired: false
        ))
        #expect(!PartyDiscoveryPolicy.homeEligible(
            fullNavigation: false,
            showsSpotlight: true,
            authExpired: false
        ))
        #expect(!PartyDiscoveryPolicy.homeEligible(
            fullNavigation: true,
            showsSpotlight: false,
            authExpired: false
        ))
        #expect(!PartyDiscoveryPolicy.homeEligible(
            fullNavigation: true,
            showsSpotlight: true,
            authExpired: true
        ))
        #expect(!PartyDiscoveryPolicy.homeEligible(
            fullNavigation: true,
            showsSpotlight: true,
            authExpired: false,
            layoutReady: false
        ))
    }

    @Test("shell discovery requires full navigation, live auth and settled layout")
    func shellEligibleGates() {
        #expect(PartyDiscoveryPolicy.shellEligible(
            fullNavigation: true,
            authExpired: false,
            layoutReady: true
        ))
        #expect(!PartyDiscoveryPolicy.shellEligible(
            fullNavigation: false,
            authExpired: false,
            layoutReady: true
        ))
        #expect(!PartyDiscoveryPolicy.shellEligible(
            fullNavigation: true,
            authExpired: true,
            layoutReady: true
        ))
        #expect(!PartyDiscoveryPolicy.shellEligible(
            fullNavigation: true,
            authExpired: false,
            layoutReady: false
        ))
    }

    @Test("Home monitor owns full-navigation Home foreground refresh; shell owns other eligible cases")
    func shellForegroundOwnership() {
        #expect(!PartyDiscoveryPolicy.shellOwnsForegroundRefresh(
            fullNavigation: true,
            showsSpotlight: true,
            selectedTab: 0
        ))
        #expect(PartyDiscoveryPolicy.shellOwnsForegroundRefresh(
            fullNavigation: true,
            showsSpotlight: true,
            selectedTab: 3
        ))
        #expect(PartyDiscoveryPolicy.shellOwnsForegroundRefresh(
            fullNavigation: true,
            showsSpotlight: false,
            selectedTab: 0
        ))
        #expect(!PartyDiscoveryPolicy.shellOwnsForegroundRefresh(
            fullNavigation: false,
            showsSpotlight: false,
            selectedTab: 3
        ))
    }

    @Test("Detail discovery needs full navigation, live auth and an eligible item")
    func detailEligibleGates() {
        #expect(PartyDiscoveryPolicy.itemDetailEligible(
            fullNavigation: true,
            authExpired: false,
            canTogether: true
        ))
        #expect(!PartyDiscoveryPolicy.itemDetailEligible(
            fullNavigation: false,
            authExpired: false,
            canTogether: true
        ))
        #expect(!PartyDiscoveryPolicy.itemDetailEligible(
            fullNavigation: true,
            authExpired: true,
            canTogether: true
        ))
        #expect(!PartyDiscoveryPolicy.itemDetailEligible(
            fullNavigation: true,
            authExpired: false,
            canTogether: false
        ))
        #expect(!PartyDiscoveryPolicy.itemDetailEligible(
            fullNavigation: true,
            authExpired: false,
            canTogether: true,
            layoutReady: false
        ))
    }
}

@Suite("Party discovery store", .timeLimit(.minutes(1)))
@MainActor
struct PartyDiscoveryStoreTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession, token: String = "token") -> MarinerClient {
        MarinerClient(baseURL: baseURL, token: token, session: stub.session)
    }

    @Test("refresh publishes visible rooms and selects live before lobby")
    func refreshAndSelect() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: summaryListJSON)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)
        #expect(!store.hasLoaded && !store.isAvailable && store.activeRoom == nil)
        await store.refresh(client: mariner)
        #expect(store.hasLoaded && store.isAvailable && !store.isRefreshing)
        #expect(store.errorMessage == nil && !store.authExpired)
        #expect(store.summaries.count == 2)
        #expect(store.activeRoom?.id == "p1")
        #expect(store.party(forItem: "m1")?.id == "p2")
        #expect(store.party(forItem: "m") == nil)
        #expect(log.requests.count == 1)
        #expect(log.requests.first?.url?.path == "/api/v1/parties")
        #expect(log.requests.first?.httpMethod == "GET")
    }

    @Test("hides stale snapshots after failures and recovers from errors and expired auth")
    func errorsAndAuth() async {
        let stub = StubSession { _ in .init(json: liveOnlyJSON) }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)
        await store.refresh(client: mariner)
        #expect(store.activeRoom?.id == "p1")

        stub.setHandler { _ in
            .init(status: 503, json: #"{"code":"unavailable","message":"temporarily unavailable"}"#)
        }
        await store.refresh(client: mariner)
        #expect(!store.isAvailable)
        #expect(store.errorMessage == AppLanguage.strings.errors.serviceUnavailable)
        #expect(!store.authExpired)
        #expect(store.activeRoom == nil)
        #expect(store.party(forItem: "m1") == nil)
        #expect(store.summaries.count == 1)

        stub.setHandler { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        await store.refresh(client: mariner)
        #expect(store.authExpired)
        #expect(!store.isAvailable)
        #expect(store.activeRoom == nil)

        stub.setHandler { _ in .init(json: "[]") }
        await store.refresh(client: mariner)
        #expect(!store.authExpired)
        #expect(store.isAvailable)
        #expect(store.errorMessage == nil)
        #expect(store.summaries.isEmpty)
        #expect(store.activeRoom == nil)
    }

    @Test("coalesces overlapping refresh callers into one request")
    func coalescesRefreshes() async {
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return barrier.hold(.init(json: liveOnlyJSON))
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)

        let first = Task { await store.refresh(client: mariner) }
        await barrier.waitForRequest()
        let started = AsyncStream<Void>.makeStream()
        let second = Task {
            started.continuation.finish()
            await store.refresh(client: mariner)
        }
        for await _ in started.stream {}
        #expect(log.requests.count == 1)
        #expect(store.isRefreshing)

        barrier.release()
        await first.value
        await second.value
        #expect(log.requests.count == 1)
        #expect(store.activeRoom?.id == "p1")
        #expect(!store.isRefreshing)
    }

    @Test("cancelling one caller keeps the shared refresh for the remaining caller")
    func cancellationKeepsSharedWork() async {
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return barrier.hold(.init(json: liveOnlyJSON))
        }
        defer {
            barrier.release()
            stub.invalidate()
        }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)

        let first = Task { await store.refresh(client: mariner) }
        await barrier.waitForRequest()
        let started = AsyncStream<Void>.makeStream()
        let second = Task {
            started.continuation.finish()
            await store.refresh(client: mariner)
        }
        for await _ in started.stream {}
        first.cancel()
        await first.value
        #expect(log.requests.count == 1)
        #expect(store.isRefreshing)

        barrier.release()
        await second.value
        #expect(log.requests.count == 1)
        #expect(store.activeRoom?.id == "p1")
        #expect(!store.isRefreshing)
    }

    @Test("cancelling the final caller cancels the shared request and allows a retry")
    func finalCancellationCancelsSharedWork() async {
        let barrier = ResponseBarrier()
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return barrier.hold(.init(json: liveOnlyJSON))
        }
        defer {
            barrier.release()
            stub.invalidate()
        }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)

        let task = Task { await store.refresh(client: mariner) }
        await barrier.waitForRequest()
        task.cancel()
        await task.value
        #expect(!store.isRefreshing)
        #expect(store.activeRoom == nil)

        barrier.release()
        stub.setHandler { request in
            log.append(request)
            return .init(json: liveOnlyJSON)
        }
        await store.refresh(client: mariner)
        #expect(store.activeRoom?.id == "p1")
        #expect(!store.isRefreshing)
    }

    @Test("apply keeps the returned room truthful and supersedes a stale refresh")
    func applySupersedesStaleRefresh() async {
        let oldList = #"[{"id":"p-old","item_id":"m1","item_title":"Old","poster_url":"/old.jpg","state":"lobby","seat_count":1,"created_by_name":"Nour","created_by_avatar_key":null},{"id":"p-other","item_id":"m2","item_title":"Other","poster_url":"/other.jpg","state":"lobby","seat_count":1,"created_by_name":"Nour","created_by_avatar_key":null}]"#
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in barrier.hold(.init(json: oldList)) }
        defer {
            barrier.release()
            stub.invalidate()
        }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(client: mariner)

        let stale = Task { await store.refresh(client: mariner) }
        await barrier.waitForRequest()
        store.apply(
            partyDetail(
                id: "p-new",
                itemId: "m1",
                state: "live",
                seats: [partySeat("u1", connected: true), partySeat("u2", connected: false)],
                createdByName: "Ada"
            ),
            client: mariner
        )
        #expect(store.isAvailable && !store.isRefreshing)
        #expect(store.activeRoom?.id == "p-new")
        #expect(store.activeRoom?.seatCount == 1)
        #expect(store.activeRoom?.createdByName == "Ada")
        #expect(store.party(forItem: "m1")?.id == "p-new")
        #expect(store.summaries.count == 1)

        barrier.release()
        await stale.value
        #expect(store.activeRoom?.id == "p-new")
        #expect(store.summaries.count == 1)
        #expect(!store.isRefreshing)

        stub.setHandler { _ in .init(json: summaryListJSON) }
        await store.refresh(client: mariner)
        #expect(store.summaries.count == 2)
        #expect(store.activeRoom?.id == "p1")
    }

    @Test("rebinding fences old refreshes, applies and binds from the retired account")
    func accountIsolation() async {
        let oldBarrier = ResponseBarrier()
        let oldLog = RequestLog()
        let oldStub = StubSession { request in
            oldLog.append(request)
            return oldBarrier.hold(.init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#))
        }
        let newStub = StubSession { _ in .init(json: summaryListJSON) }
        defer {
            oldBarrier.release()
            oldStub.invalidate()
            newStub.invalidate()
        }
        let oldClient = client(oldStub, token: "old")
        let newClient = client(newStub, token: "new")
        let store = PartyDiscoveryStore(client: oldClient)

        let oldTask = Task { await store.refresh(client: oldClient) }
        await oldBarrier.waitForRequest()
        store.bind(to: newClient)
        await oldTask.value
        #expect(!store.isRefreshing)
        await store.refresh(client: newClient)
        #expect(store.activeRoom?.id == "p1")
        #expect(!store.authExpired)

        let beforeApply = store.summaries
        store.apply(partyDetail(id: "p-old", itemId: "m1"), client: oldClient)
        #expect(store.summaries == beforeApply)
        #expect(store.activeRoom?.id == "p1")

        let oldRequestCount = oldLog.requests.count
        await store.refresh(client: oldClient)
        #expect(oldLog.requests.count == oldRequestCount)
        #expect(store.activeRoom?.id == "p1")

        store.bind(to: oldClient)
        await store.refresh(client: newClient)
        #expect(store.activeRoom?.id == "p1")

        oldBarrier.release()
        #expect(store.summaries.map(\.id) == ["p2", "p1"])
        #expect(!store.authExpired)
    }

    @Test("newer auth expiry survives apply and an older client cannot clear it")
    func expiryFencing() async {
        let oldStub = StubSession { _ in .init(json: liveOnlyJSON) }
        let newStub = StubSession { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer {
            oldStub.invalidate()
            newStub.invalidate()
        }
        let oldClient = client(oldStub, token: "old")
        let newClient = client(newStub, token: "new")
        let store = PartyDiscoveryStore(client: oldClient)
        store.bind(to: newClient)
        await store.refresh(client: newClient)
        #expect(store.authExpired)

        store.apply(partyDetail(id: "p-new", itemId: "m1"), client: newClient)
        #expect(store.authExpired)
        store.apply(partyDetail(id: "p-old", itemId: "m2"), client: oldClient)
        #expect(store.authExpired)
        await store.refresh(client: oldClient)
        #expect(store.authExpired)
        #expect(store.activeRoom == nil)
    }

    @Test("monitor records the active and idle intervals")
    func monitorIntervals() async {
        let activeStub = StubSession { _ in .init(json: liveOnlyJSON) }
        let activeLog = RequestLog()
        activeStub.setHandler { request in
            activeLog.append(request)
            return .init(json: liveOnlyJSON)
        }
        defer { activeStub.invalidate() }
        let activeClient = client(activeStub)
        var activeDelays: [Duration] = []
        let activeStore = PartyDiscoveryStore(sleep: { delay in
            activeDelays.append(delay)
            throw CancellationError()
        })
        activeStore.bind(to: activeClient)
        await activeStore.monitor(client: activeClient)
        #expect(activeDelays == [PartyDiscoveryStore.activePollInterval])
        #expect(activeLog.requests.count == 1)

        let idleStub = StubSession { _ in .init(json: "[]") }
        defer { idleStub.invalidate() }
        let idleClient = client(idleStub)
        var idleDelays: [Duration] = []
        let idleStore = PartyDiscoveryStore(sleep: { delay in
            idleDelays.append(delay)
            throw CancellationError()
        })
        idleStore.bind(to: idleClient)
        await idleStore.monitor(client: idleClient)
        #expect(idleDelays == [PartyDiscoveryStore.idlePollInterval])
    }

    @Test("monitor stops on auth expiry without scheduling another poll")
    func monitorStopsOnAuthExpiry() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(status: 401, json: #"{"code":"unauthorized","message":"expired"}"#)
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        var sleepCount = 0
        let store = PartyDiscoveryStore(sleep: { _ in sleepCount += 1 })
        store.bind(to: mariner)
        await store.monitor(client: mariner)
        #expect(store.authExpired)
        #expect(log.requests.count == 1)
        #expect(sleepCount == 0)
    }

    @Test("cancelling monitor stops polling before the next refresh")
    func monitorCancellation() async {
        let log = RequestLog()
        let entered = AsyncStream<Void>.makeStream()
        let stub = StubSession { request in
            log.append(request)
            return .init(json: "[]")
        }
        defer { stub.invalidate() }
        let mariner = client(stub)
        let store = PartyDiscoveryStore(sleep: { _ in
            entered.continuation.finish()
            try await Task.sleep(for: .seconds(60))
        })
        store.bind(to: mariner)
        let task = Task { await store.monitor(client: mariner) }
        for await _ in entered.stream {}
        #expect(log.requests.count == 1)
        task.cancel()
        await task.value
        #expect(task.isCancelled)
        #expect(log.requests.count == 1)
    }

    @Test("rebinding fences an old monitor before its next poll")
    func rebindFencesMonitor() async {
        let oldLog = RequestLog()
        let oldStub = StubSession { request in
            oldLog.append(request)
            return .init(json: liveOnlyJSON)
        }
        let newStub = StubSession { _ in .init(json: summaryListJSON) }
        defer {
            oldStub.invalidate()
            newStub.invalidate()
        }
        let sleeping = AsyncStream<Void>.makeStream()
        let wake = AsyncStream<Void>.makeStream()
        let oldClient = client(oldStub, token: "old")
        let newClient = client(newStub, token: "new")
        let store = PartyDiscoveryStore(sleep: { _ in
            sleeping.continuation.finish()
            for await _ in wake.stream {}
        })
        store.bind(to: oldClient)
        let oldMonitor = Task { await store.monitor(client: oldClient) }
        for await _ in sleeping.stream {}
        store.bind(to: newClient)
        wake.continuation.finish()
        await oldMonitor.value
        await store.monitor(client: oldClient)
        #expect(oldLog.requests.count == 1)
        #expect(store.activeRoom == nil)

        await store.refresh(client: newClient)
        #expect(store.activeRoom?.id == "p1")
    }
}
