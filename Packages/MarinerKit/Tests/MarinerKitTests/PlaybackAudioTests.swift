import Foundation
import Testing
@testable import MarinerKit

@Suite("Solo direct-file audio track selection")
@MainActor
struct PlaybackAudioTests {
    private let directURL = URL(string: "http://mariner.test/direct/m1")!

    private func audioOption(
        _ id: String,
        name: String,
        language: String,
        isDefault: Bool = false
    ) -> PlaybackAudioOption {
        PlaybackAudioOption(
            id: id,
            displayName: name,
            languageCode: language,
            languageTag: language,
            isDefault: isDefault
        )
    }

    private func selection(
        selected: String? = "en",
        options: [PlaybackAudioOption]? = nil
    ) -> PlaybackAudioSelection {
        let resolved = options ?? [
            audioOption("en", name: "English Stereo", language: "en", isDefault: true),
            audioOption("fr", name: "French Stereo", language: "fr"),
        ]
        return PlaybackAudioSelection(options: resolved, selectedOptionID: selected)
    }

    private func makeEngine(
        supportsAudio: Bool = true
    ) -> (PlaybackEngine, FakePlaybackPlayer, FakePlaybackService) {
        let player = FakePlaybackPlayer()
        player.supportsAudioTrackSelection = supportsAudio
        let service = FakePlaybackService()
        service.streamURLResult = directURL
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: "client-audio"
        )
        return (engine, player, service)
    }

    private func startDirect(
        _ engine: PlaybackEngine,
        itemId: String
    ) async throws {
        await engine.prepareForLoad(itemId: itemId)
        try await engine.startDirect(
            itemId: itemId,
            resume: 0,
            knownDuration: 600,
            volume: nil
        )
    }

    private func hlsSession(id: String) -> HlsSession {
        HlsSession(
            sessionId: id,
            masterPlaylistUrl: "/api/v1/hls/\(id)/master.m3u8",
            activeTiers: ["720p"],
            durationSeconds: 600,
            startSeconds: 0
        )
    }

    @Test("direct playback loads and applies the effective native audio option")
    func directAudioSelection() async throws {
        let (engine, player, _) = makeEngine()
        player.audioOptionsResult = selection()
        var audioChanges = 0
        engine.onAudioSelectionChanged = { audioChanges += 1 }

        try await startDirect(engine, itemId: "m1")
        #expect(!engine.supportsAudioTrackSelection)
        #expect(engine.audioOptions.isEmpty)
        #expect(engine.selectedAudioOptionID == nil)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        #expect(player.audioLoadRequests == 1)
        #expect(engine.supportsAudioTrackSelection)
        #expect(engine.audioOptions.map(\.id) == ["en", "fr"])
        #expect(engine.selectedAudioOptionID == "en")
        #expect(engine.selectedAudioLanguage == "en")
        #expect(audioChanges == 1)

        let state = engine.audioState
        #expect(engine.selectAudioOption("fr", state: state))
        #expect(engine.selectedAudioOptionID == "fr")
        #expect(engine.selectedAudioLanguage == "fr")
        #expect(player.audioSelectRequests == ["fr"])
        #expect(audioChanges == 2)

        #expect(!engine.selectAudioOption("missing", state: engine.audioState))
        #expect(player.audioSelectRequests == ["fr"])
    }

    @Test("offline local playback loads native options without server requests or progress")
    func offlineAudioSelection() async throws {
        let localURL = URL(fileURLWithPath: "/tmp/mariner-offline-audio.m4v")
        let player = FakePlaybackPlayer()
        player.supportsAudioTrackSelection = true
        player.assetDuration = 120
        player.audioOptionsResult = selection(selected: "en")
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: true,
            clientSessionId: "client-offline-audio"
        )

        await engine.prepareForLoad(itemId: "offline-audio")
        await engine.startOffline(url: localURL, volume: nil)
        #expect(!engine.supportsAudioTrackSelection)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        #expect(engine.sourceKind == .offline)
        #expect(engine.supportsAudioTrackSelection)
        #expect(engine.audioOptions.map(\.id) == ["en", "fr"])
        #expect(engine.selectedAudioLanguage == "en")
        #expect(player.installed.map(\.url) == [localURL])
        #expect(player.installed.last?.headers.isEmpty == true)
        #expect(service.mediaRequestURLs.isEmpty)
        #expect(service.savedStates.isEmpty)

        let state = engine.audioState
        #expect(engine.selectAudioOption("fr", state: state))
        await engine.handle(.timeMoved(10))
        #expect(engine.selectedAudioLanguage == "fr")
        #expect(service.mediaRequestURLs.isEmpty)
        #expect(service.savedStates.isEmpty)
    }

    @Test("HLS and party sources never load or apply native audio selection")
    func excludesAdaptiveAndPartySources() async throws {
        let (engine, player, service) = makeEngine()
        player.audioOptionsResult = selection()
        service.startResults = [.success(hlsSession(id: "hls-audio"))]

        await engine.prepareForLoad(itemId: "hls-audio")
        try await engine.startHls(
            itemId: "hls-audio",
            resume: 0,
            knownDuration: 600,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        #expect(engine.sourceKind == .hls)
        #expect(player.audioLoadRequests == 0)
        #expect(!engine.supportsAudioTrackSelection)
        #expect(engine.audioOptions.isEmpty)
        #expect(engine.selectedAudioLanguage == nil)
        #expect(!engine.selectAudioOption("fr"))
        #expect(player.audioSelectRequests.isEmpty)

        await engine.prepareForLoad(itemId: "party-audio")
        try await engine.attachParty(
            session: fakePartySession(id: "party-audio"),
            transport: fakePartyTransport(playing: true, positionSeconds: 60),
            duration: 600,
            volume: nil
        )
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        #expect(engine.sourceKind == .party)
        #expect(player.audioLoadRequests == 0)
        #expect(!engine.supportsAudioTrackSelection)
        #expect(engine.audioOptions.isEmpty)
        #expect(engine.selectedAudioLanguage == nil)
        #expect(!engine.selectAudioOption("fr"))
        #expect(player.audioSelectRequests.isEmpty)
    }

    @Test("a single audible option hides controls but keeps its reliable language")
    func singleOptionHidesControls() async throws {
        let (engine, player, _) = makeEngine()
        let onlyEnglish = [audioOption("en", name: "English", language: "en", isDefault: true)]
        player.audioOptionsResult = selection(selected: "en", options: onlyEnglish)

        try await startDirect(engine, itemId: "single")
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        #expect(engine.audioOptions.count == 1)
        #expect(!engine.supportsAudioTrackSelection)
        #expect(engine.selectedAudioLanguage == "en")
        #expect(!engine.selectAudioOption("en"))
        #expect(player.audioSelectRequests.isEmpty)

        let missingSelection = PlaybackAudioSelection(
            options: onlyEnglish,
            selectedOptionID: "missing"
        )
        #expect(missingSelection.selectedOptionID == nil)
        #expect(missingSelection.selectedLanguageCode == nil)
    }

    @Test("an unsupported player conformer receives no audio selection calls")
    func unsupportedConformer() async throws {
        let (engine, player, _) = makeEngine(supportsAudio: false)
        player.audioOptionsResult = selection()

        try await startDirect(engine, itemId: "unsupported")
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        #expect(player.audioLoadRequests == 0)
        #expect(!engine.supportsAudioTrackSelection)
        #expect(engine.audioOptions.isEmpty)
        #expect(!engine.selectAudioOption("fr"))
        #expect(player.audioSelectRequests.isEmpty)
    }

    @Test("late audio group load is ignored after replacement, teardown and item change")
    func lateAudioGroupLoads() async throws {
        let (engine, player, _) = makeEngine()
        player.audioOptionsResult = selection()
        let firstGate = PlaybackSuspension()
        player.audioLoadSuspension = firstGate

        try await startDirect(engine, itemId: "m1")
        let firstReady = Task {
            await engine.handle(.itemStatus(.readyToPlay, message: nil))
        }
        await firstGate.waitUntilSuspended()
        #expect(engine.audioOptions.isEmpty)
        #expect(!engine.supportsAudioTrackSelection)

        player.audioLoadSuspension = nil
        try await startDirect(engine, itemId: "m2")
        firstGate.resume()
        await firstReady.value

        #expect(engine.audioState.itemID == "m2")
        #expect(engine.audioOptions.isEmpty)
        #expect(engine.selectedAudioOptionID == nil)
        #expect(!engine.supportsAudioTrackSelection)

        let secondGate = PlaybackSuspension()
        player.audioLoadSuspension = secondGate
        let tornReady = Task {
            await engine.handle(.itemStatus(.readyToPlay, message: nil))
        }
        await secondGate.waitUntilSuspended()
        #expect(player.audioLoadRequests == 2)
        _ = engine.tearDown()
        secondGate.resume()
        await tornReady.value

        #expect(engine.audioOptions.isEmpty)
        #expect(engine.selectedAudioOptionID == nil)
        #expect(!engine.supportsAudioTrackSelection)
    }

    @Test("menu actions captured for a previous item or late load are rejected")
    func staleAudioMenuActions() async throws {
        let (engine, player, _) = makeEngine()
        player.audioOptionsResult = selection()

        try await startDirect(engine, itemId: "m1")
        let beforeReady = engine.audioState
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        let readyState = engine.audioState
        #expect(beforeReady != readyState)
        #expect(!engine.selectAudioOption("fr", state: beforeReady))
        #expect(player.audioSelectRequests.isEmpty)

        #expect(engine.selectAudioOption("fr", state: readyState))
        #expect(engine.selectedAudioOptionID == "fr")
        let firstItemState = engine.audioState

        player.audioOptionsResult = selection(
            selected: "de",
            options: [
                audioOption("de", name: "German", language: "de", isDefault: true),
                audioOption("es", name: "Spanish", language: "es"),
            ]
        )
        try await startDirect(engine, itemId: "m2")
        #expect(engine.audioOptions.isEmpty)
        #expect(engine.selectedAudioOptionID == nil)
        #expect(!engine.supportsAudioTrackSelection)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(engine.audioOptions.map(\.id) == ["de", "es"])
        #expect(engine.selectedAudioOptionID == "de")
        #expect(engine.selectedAudioLanguage == "de")

        let newState = engine.audioState
        #expect(!engine.selectAudioOption("fr", state: firstItemState))
        #expect(player.audioSelectRequests == ["fr"])
        #expect(engine.selectAudioOption("es", state: newState))
        #expect(engine.selectedAudioOptionID == "es")
        #expect(engine.selectedAudioLanguage == "es")
        #expect(player.audioSelectRequests == ["fr", "es"])
    }

    @Test("a requested option that AVFoundation does not make effective is rejected")
    func notAppliedOutcome() async throws {
        let (engine, player, _) = makeEngine()
        let snapshot = selection(selected: "en")
        player.audioOptionsResult = snapshot
        try await startDirect(engine, itemId: "not-applied")
        await engine.handle(.itemStatus(.readyToPlay, message: nil))

        let unchanged = PlaybackAudioSelection(
            options: snapshot.options,
            selectedOptionID: "en"
        )
        player.audioSelectionOutcomes = [
            .notApplied(unchanged),
            .unavailable,
        ]
        let state = engine.audioState
        #expect(!engine.selectAudioOption("fr", state: state))
        #expect(engine.selectedAudioOptionID == "en")
        #expect(engine.selectedAudioLanguage == "en")
        #expect(player.audioSelectRequests == ["fr"])

        #expect(!engine.selectAudioOption("fr", state: state))
        #expect(engine.selectedAudioOptionID == "en")
        #expect(player.audioSelectRequests == ["fr", "fr"])
    }

    @Test("localized option presentation includes language and metadata in six locales")
    func localizedAudioPresentation() throws {
        let option = PlaybackAudioOption(
            id: "option",
            displayName: "Stereo",
            languageCode: "en",
            languageTag: "en-US",
            isAudioDescription: true,
            isOriginal: true,
            isDefault: true
        )
        for locale in AppLocale.allCases {
            let presentation = MediaFormatting.audioOptionPresentation(
                option,
                locale: locale.foundationLocale
            )
            let strings = AppStrings.forLocale(locale)
            let language = try #require(option.localizedLanguageName(locale: locale.foundationLocale))
            #expect(presentation.title == "Stereo")
            #expect(presentation.detail == language)
            #expect(presentation.badges == [
                strings.player.audioDescription,
                strings.player.audioOriginal,
                strings.player.audioDefault,
            ])
            #expect(presentation.accessibilityLabel.contains("Stereo"))
            #expect(presentation.accessibilityLabel.contains(language))
            #expect(presentation.accessibilityLabel.contains(strings.player.audioDescription))
            #expect(presentation.accessibilityLabel.contains(strings.player.audioOriginal))
            #expect(presentation.accessibilityLabel.contains(strings.player.audioDefault))
        }

        let untitled = PlaybackAudioOption(id: "untitled", displayName: "  ")
        let fallback = MediaFormatting.audioOptionPresentation(
            untitled,
            locale: AppLocale.en.foundationLocale
        )
        #expect(fallback.title == AppStrings.english.player.audio)
        #expect(fallback.detail == nil)
        #expect(fallback.badges.isEmpty)
        #expect(fallback.accessibilityLabel == AppStrings.english.player.audio)
    }
}
