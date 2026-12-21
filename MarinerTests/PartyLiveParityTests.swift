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

        model.adjustVolume(by: PartyPlayerKeyboardMap.volumeStepPercent)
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

    @Test("keyboard map covers party transport, local audio, skip and PiP only")
    func keyboardMap() {
        #expect(PartyPlayerKeyboardMap.shortcut(for: .space, characters: " ", modifiers: noopModifiers) == .togglePlayback)
        #expect(PartyPlayerKeyboardMap.shortcut(for: .leftArrow, characters: "", modifiers: noopModifiers) == .seekBackward(seconds: 10))
        #expect(PartyPlayerKeyboardMap.shortcut(for: .rightArrow, characters: "", modifiers: noopModifiers) == .seekForward(seconds: 10))
        #expect(PartyPlayerKeyboardMap.shortcut(for: .upArrow, characters: "", modifiers: noopModifiers) == .volumeUp)
        #expect(PartyPlayerKeyboardMap.shortcut(for: .downArrow, characters: "", modifiers: noopModifiers) == .volumeDown)
        #expect(PartyPlayerKeyboardMap.shortcut(for: KeyEquivalent("k"), characters: "k", modifiers: noopModifiers) == .togglePlayback)
        #expect(PartyPlayerKeyboardMap.shortcut(for: KeyEquivalent("K"), characters: "K", modifiers: [.shift]) == .togglePlayback)
        #expect(PartyPlayerKeyboardMap.shortcut(for: KeyEquivalent("m"), characters: "m", modifiers: noopModifiers) == .toggleMute)
        #expect(PartyPlayerKeyboardMap.shortcut(for: KeyEquivalent("s"), characters: "s", modifiers: noopModifiers) == .skipMarker)
        #expect(PartyPlayerKeyboardMap.shortcut(for: KeyEquivalent("p"), characters: "p", modifiers: noopModifiers) == .togglePictureInPicture)
        #expect(PartyPlayerKeyboardMap.shortcut(for: KeyEquivalent("f"), characters: "f", modifiers: noopModifiers) == nil)
        #expect(PartyPlayerKeyboardMap.shortcut(for: .escape, characters: "", modifiers: noopModifiers) == nil)
        #expect(PartyPlayerKeyboardMap.shortcut(for: KeyEquivalent("k"), characters: "k", modifiers: [.command]) == nil)
        #expect(PartyPlayerKeyboardMap.shortcut(for: KeyEquivalent("m"), characters: "m", modifiers: [.option]) == nil)
        #expect(PartyPlayerKeyboardMap.shortcut(for: .space, characters: " ", modifiers: [.control]) == nil)
        #expect(PartyPlayerKeyboardMap.shortcut(for: KeyEquivalent("x"), characters: "x", modifiers: noopModifiers) == nil)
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
