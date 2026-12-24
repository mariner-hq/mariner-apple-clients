import Foundation
import Testing
@testable import MarinerKit

@MainActor
private final class FakeSubtitleSource: SubtitleFetching {
    var subtitlesResult: Result<[SubtitleTrack], Error> = .success([])
    var subtitlesResults: [Result<[SubtitleTrack], Error>] = []
    var subtitlesSuspension: PlaybackSuspension?
    var subtitlesSuspensionsByCall: [Int: PlaybackSuspension] = [:]
    var vttByTrack: [String: String] = [:]
    var vttErrors: [String: Error] = [:]
    var vttSuspensions: [String: PlaybackSuspension] = [:]
    var subtitlesRequests: [String] = []
    var vttRequests: [String] = []

    func subtitles(itemId: String) async throws -> [SubtitleTrack] {
        subtitlesRequests.append(itemId)
        let callIndex = subtitlesRequests.count - 1
        let result: Result<[SubtitleTrack], Error>
        if !subtitlesResults.isEmpty {
            result = subtitlesResults.removeFirst()
        } else {
            result = subtitlesResult
        }
        if let suspension = subtitlesSuspensionsByCall[callIndex] {
            await suspension.suspend()
        } else {
            await subtitlesSuspension?.suspend()
        }
        return try result.get()
    }

    func subtitleVTT(itemId: String, trackId: String) async throws -> String {
        vttRequests.append(trackId)
        await vttSuspensions[trackId]?.suspend()
        if let error = vttErrors[trackId] { throw error }
        return vttByTrack[trackId] ?? ""
    }
}

private func subtitleTrack(
    id: String,
    language: String? = "en",
    format: String = "vtt",
    servable: Bool = true,
    forced: Bool = false,
    isDefault: Bool = false,
    hearingImpaired: Bool = false,
    burnable: Bool = false,
    title: String? = nil
) -> SubtitleTrack {
    SubtitleTrack(
        id: id,
        mediaItemId: "m1",
        format: format,
        source: "embedded",
        servable: servable,
        burnable: burnable,
        forced: forced,
        isDefault: isDefault,
        hearingImpaired: hearingImpaired,
        language: language,
        title: title,
        trackIndex: nil
    )
}

private func vtt(_ cues: [(start: String, end: String, text: String)]) -> String {
    var lines = ["WEBVTT", ""]
    for cue in cues {
        lines.append("\(cue.start) --> \(cue.end)")
        lines.append(cue.text)
        lines.append("")
    }
    return lines.joined(separator: "\n")
}

@MainActor
final class DeferredSubtitleTextProcessor: SubtitleTextProcessing {
    var parseGates: [PlaybackSuspension?] = []
    var previewGates: [PlaybackSuspension?] = []
    var parseError: Error?
    var previewError: Error?
    var honorsCancellation = true
    private(set) var parseCalls: [String] = []
    private(set) var previewCalls: [String] = []
    private var parseGateIndex = 0
    private var previewGateIndex = 0

    func parseWebVTT(_ text: String) async throws -> [VttCue] {
        parseCalls.append(text)
        if parseGateIndex < parseGates.count {
            let gate = parseGates[parseGateIndex]
            parseGateIndex += 1
            if let gate { await gate.suspend() }
        }
        if honorsCancellation {
            try Task.checkCancellation()
        }
        if let parseError { throw parseError }
        return WebVTT.parse(text)
    }

    func previewText(_ vtt: String) async throws -> String {
        previewCalls.append(vtt)
        if previewGateIndex < previewGates.count {
            let gate = previewGates[previewGateIndex]
            previewGateIndex += 1
            if let gate { await gate.suspend() }
        }
        if honorsCancellation {
            try Task.checkCancellation()
        }
        if let previewError { throw previewError }
        return SubtitlePreviewText.readable(vtt)
    }
}

@Suite("Subtitle selection")
struct SubtitleSelectionTests {
    @Test("off returns no automatic track while a forced track still shows when off")
    func forcedAndOff() {
        let forced = subtitleTrack(id: "forced", language: "fr", forced: true)
        let plain = subtitleTrack(id: "plain", language: "en", isDefault: true)
        let preference = SubtitleSelectionPreference(mode: .off, preferredLanguage: "en")
        #expect(SubtitleSelection.selectTrack(from: [forced, plain], preference: preference) == nil)
        #expect(
            SubtitleSelection.effectiveTrack(selectedID: nil, in: [forced, plain])?.id == "forced"
        )
        #expect(
            SubtitleSelection.effectiveTrack(selectedID: "plain", in: [forced, plain])?.id == "plain"
        )
        #expect(
            SubtitleSelection.effectiveTrack(
                selectedID: "missing",
                in: [forced, plain]
            ) == nil
        )
        let image = subtitleTrack(
            id: "image",
            format: "hdmv_pgs_subtitle",
            servable: false,
            forced: true,
            burnable: true
        )
        #expect(SubtitleSelection.effectiveTrack(selectedID: "image", in: [image, plain]) == nil)
        #expect(SubtitleSelection.effectiveTrack(selectedID: nil, in: [image]) == nil)
        #expect(
            SubtitleSelection.effectiveTrack(
                selectedID: nil,
                in: [image, forced, plain]
            )?.id == "forced"
        )
    }

    @Test("preferred language wins, uses exact codes and optional forced priority")
    func languagePriority() {
        let en = subtitleTrack(id: "en", language: "en")
        let frDefault = subtitleTrack(id: "fr", language: "fr", isDefault: true)
        #expect(
            SubtitleSelection.selectTrack(
                from: [en, frDefault],
                preference: SubtitleSelectionPreference(preferredLanguage: "en")
            )?.id == "en"
        )
        #expect(
            SubtitleSelection.selectTrack(
                from: [en, frDefault],
                preference: SubtitleSelectionPreference(preferredLanguage: "de")
            )?.id == "fr"
        )
        #expect(
            SubtitleSelection.selectTrack(
                from: [subtitleTrack(id: "eng", language: "eng"), frDefault],
                preference: SubtitleSelectionPreference(preferredLanguage: "en")
            )?.id == "fr"
        )
        let noLanguage = subtitleTrack(id: "none", language: nil, isDefault: true)
        #expect(
            SubtitleSelection.selectTrack(
                from: [noLanguage],
                preference: SubtitleSelectionPreference(preferredLanguage: "en")
            )?.id == "none"
        )

        let enPlain = subtitleTrack(id: "en-plain", language: "en")
        let enForced = subtitleTrack(id: "en-forced", language: "en", forced: true)
        #expect(
            SubtitleSelection.selectTrack(
                from: [enPlain, enForced],
                preference: SubtitleSelectionPreference(preferredLanguage: "en", preferForced: true)
            )?.id == "en-forced"
        )
        let frForced = subtitleTrack(id: "fr-forced", language: "fr", forced: true)
        #expect(
            SubtitleSelection.selectTrack(
                from: [frDefault, frForced],
                preference: SubtitleSelectionPreference(preferredLanguage: "de", preferForced: true)
            )?.id == "fr-forced"
        )
        #expect(
            SubtitleSelection.selectTrack(
                from: [frDefault, frForced],
                preference: SubtitleSelectionPreference(preferredLanguage: "de")
            )?.id == "fr"
        )
    }

    @Test("empty preferences fall back to the container default and ignore non-servable tracks")
    func defaultAndServable() {
        let defaultTrack = subtitleTrack(id: "default", language: "fr", isDefault: true)
        #expect(
            SubtitleSelection.selectTrack(
                from: [subtitleTrack(id: "plain"), defaultTrack],
                preference: SubtitleSelectionPreference()
            )?.id == "default"
        )
        #expect(
            SubtitleSelection.selectTrack(
                from: [subtitleTrack(id: "plain")],
                preference: SubtitleSelectionPreference()
            ) == nil
        )
        let pgs = subtitleTrack(
            id: "pgs",
            format: "hdmv_pgs_subtitle",
            servable: false,
            isDefault: true,
            burnable: true
        )
        #expect(
            SubtitleSelection.selectTrack(
                from: [pgs],
                preference: SubtitleSelectionPreference()
            ) == nil
        )
        #expect(
            SubtitleSelection.selectTrack(
                from: [pgs, defaultTrack],
                preference: SubtitleSelectionPreference()
            )?.id == "default"
        )
    }

    @Test("foreign_audio requires subtitles only when preferred language differs from audio")
    func foreignAudio() {
        let en = subtitleTrack(id: "en", language: "en")
        let defaultTrack = subtitleTrack(id: "default", language: "fr", isDefault: true)
        let tracks = [en, defaultTrack]

        let equalAudio = SubtitleSelectionPreference(
            mode: .foreignAudio,
            preferredLanguage: "en",
            audioLanguage: "en"
        )
        #expect(SubtitleSelection.selectTrack(from: tracks, preference: equalAudio)?.id == "default")

        let foreignAudio = SubtitleSelectionPreference(
            mode: .foreignAudio,
            preferredLanguage: "en",
            audioLanguage: "ja"
        )
        #expect(SubtitleSelection.selectTrack(from: tracks, preference: foreignAudio)?.id == "en")

        let emptyPreference = SubtitleSelectionPreference(
            mode: .foreignAudio,
            preferredLanguage: "",
            audioLanguage: "ja"
        )
        #expect(SubtitleSelection.selectTrack(from: tracks, preference: emptyPreference)?.id == "default")
        #expect(
            SubtitleSelection.selectTrack(
                from: [en],
                preference: emptyPreference
            ) == nil
        )

        let unknownAudio = SubtitleSelectionPreference(
            mode: .foreignAudio,
            preferredLanguage: "en",
            audioLanguage: nil
        )
        #expect(SubtitleSelection.selectTrack(from: tracks, preference: unknownAudio)?.id == "en")

        let always = SubtitleSelectionPreference(
            mode: .always,
            preferredLanguage: "en",
            audioLanguage: "en"
        )
        #expect(SubtitleSelection.selectTrack(from: tracks, preference: always)?.id == "en")
    }

    @Test("profile preferences map to selection inputs with an always fallback")
    func preferenceMapping() {
        let settings = PlaybackPreferences(
            subtitleDefaultMode: "foreign_audio",
            preferredSubtitleLanguage: "fr",
            preferForced: true
        )
        let preference = SubtitleSelectionPreference(settings: settings, audioLanguage: "eng")
        #expect(preference.mode == .foreignAudio)
        #expect(preference.preferredLanguage == "fr")
        #expect(preference.preferForced)
        #expect(preference.audioLanguage == "eng")

        for (raw, expected) in [
            ("off", SubtitlePreferenceMode.off),
            ("always", .always),
            ("foreign_audio", .foreignAudio),
            ("unknown", .always),
            ("", .always),
        ] {
            #expect(SubtitlePreferenceMode(settingsValue: raw) == expected)
        }
    }

    @Test("technical info decodes additive audio tracks and primary audio language")
    func technicalAudioLanguage() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
        {
          "probe_state": "ok",
          "probe_attempts": 0,
          "audio_tracks": [
            {"track_index": 1, "codec": "aac", "language": "ENG", "channels": 2},
            {"track_index": 2, "codec": "ac3", "language": "fre", "channels": 6}
          ],
          "subtitle_tracks": [],
          "summary": {"container": "mkv", "audio_codec": "aac", "created_at": 1, "updated_at": 2}
        }
        """
        let info = try decoder.decode(TechnicalInfo.self, from: Data(json.utf8))
        #expect(info.audioTracks.count == 2)
        #expect(info.audioTracks[0].id == 1)
        #expect(info.audioTracks[0].language == "ENG")
        #expect(info.primaryAudioLanguage == "eng")

        let legacy = try decoder.decode(
            TechnicalInfo.self,
            from: Data(#"{"probe_state":"pending","summary":null}"#.utf8)
        )
        #expect(legacy.audioTracks.isEmpty)
        #expect(legacy.primaryAudioLanguage == nil)

        let unknown = try decoder.decode(
            TechnicalInfo.self,
            from: Data(#"{"probe_state":"ok","audio_tracks":[{"track_index":1,"language":null}]}"#.utf8)
        )
        #expect(unknown.primaryAudioLanguage == nil)

        let blank = try decoder.decode(
            TechnicalInfo.self,
            from: Data(#"{"probe_state":"ok","audio_tracks":[{"track_index":1,"language":"  "}]}"#.utf8)
        )
        #expect(blank.primaryAudioLanguage == nil)
    }

    @Test("web language normalization only lowercases primary audio and matches exact codes")
    func webLanguageNormalization() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let info = try decoder.decode(
            TechnicalInfo.self,
            from: Data(#"{"probe_state":"ok","audio_tracks":[{"track_index":1,"language":"ENG"}]}"#.utf8)
        )
        // WebUI lowercases audio_tracks[0].language and does not convert ISO
        // 639-2 to 639-1. Track language matching is exact.
        #expect(info.primaryAudioLanguage == "eng")
        let en = subtitleTrack(id: "en", language: "en", isDefault: true)
        let eng = subtitleTrack(id: "eng", language: "eng")
        let foreign = SubtitleSelectionPreference(
            mode: .foreignAudio,
            preferredLanguage: "en",
            audioLanguage: info.primaryAudioLanguage
        )
        #expect(SubtitleSelection.selectTrack(from: [eng, en], preference: foreign)?.id == "en")
        let sameCode = SubtitleSelectionPreference(
            mode: .foreignAudio,
            preferredLanguage: "eng",
            audioLanguage: info.primaryAudioLanguage
        )
        #expect(SubtitleSelection.selectTrack(from: [eng, en], preference: sameCode)?.id == "en")
    }

    @Test("subtitle kinds separate text, image-only and unsupported formats")
    func trackKinds() {
        #expect(subtitleTrack(id: "text").subtitleKind == .text)
        #expect(
            subtitleTrack(
                id: "pgs",
                format: "hdmv_pgs_subtitle",
                servable: false,
                burnable: true
            ).subtitleKind == .image
        )
        #expect(
            subtitleTrack(
                id: "pgs-external",
                format: "HDMV_PGS_SUBTITLE",
                servable: false,
                burnable: false
            ).subtitleKind == .image
        )
        #expect(
            subtitleTrack(
                id: "dvd",
                format: "dvd_subtitle",
                servable: false,
                burnable: false
            ).subtitleKind == .image
        )
        #expect(
            subtitleTrack(
                id: "dvb",
                format: "dvb_subtitle",
                servable: false,
                burnable: false
            ).subtitleKind == .unsupported
        )
        #expect(
            subtitleTrack(
                id: "unknown",
                format: "unknown",
                servable: false,
                burnable: false
            ).subtitleKind == .unsupported
        )
    }
}

@Suite("Subtitle sync and style")
struct SubtitleTimingTests {
    @Test("sync offset clamps, steps and ignores non-finite values")
    func syncOffsetMath() {
        #expect(SubtitleTiming.offsetRange == -30...30)
        #expect(SubtitleTiming.step == 0.5)
        #expect(SubtitleTiming.clamp(0.5) == 0.5)
        #expect(SubtitleTiming.clamp(99) == 30)
        #expect(SubtitleTiming.clamp(-99) == -30)
        #expect(SubtitleTiming.clamp(.nan) == 0)
        #expect(SubtitleTiming.clamp(.infinity) == 0)
        #expect(SubtitleTiming.adjusted(29.5, by: 0.5) == 30)
        #expect(SubtitleTiming.adjusted(-29.5, by: -0.5) == -30)
        #expect(SubtitleTiming.adjusted(2, by: .nan) == 2)
        #expect(SubtitleTiming.adjusted(.nan, by: 1) == 1)
    }

    @Test("positive sync offsets show cues earlier and negative offsets later")
    func cueOffsetTiming() {
        let cues = [
            VttCue(start: 10, end: 12, text: "Hello"),
            VttCue(start: 20, end: 22, text: "Second"),
        ]
        #expect(SubtitleTiming.activeText(in: cues, at: 9.6, offset: 0) == nil)
        #expect(SubtitleTiming.activeText(in: cues, at: 9.6, offset: 0.5) == "Hello")
        #expect(SubtitleTiming.activeText(in: cues, at: 12.4, offset: 0) == nil)
        #expect(SubtitleTiming.activeText(in: cues, at: 12.4, offset: -0.5) == "Hello")
        #expect(SubtitleTiming.activeText(in: cues, at: 21, offset: 0) == "Second")
        #expect(SubtitleTiming.activeText(in: cues, at: .nan, offset: 0) == nil)
        #expect(SubtitleTiming.activeText(in: cues, at: 10, offset: .infinity) == nil)
        #expect(WebVTT.activeText(in: cues, at: 10.5) == "Hello")
    }

    @Test("subtitle style defaults mirror the WebUI options")
    func styleDefaults() {
        let style = SubtitleStyle.standard
        #expect(style.size == .medium)
        #expect(style.color == .light)
        #expect(style.background == .translucent)
        #expect(style.position == .low)
        #expect(SubtitleStyle.Size.allCases.map(\.rawValue) == ["sm", "md", "lg"])
        #expect(SubtitleStyle.Background.allCases.map(\.rawValue) == ["translucent", "solid", "none"])
        #expect(SubtitleStyle.Position.allCases.map(\.rawValue) == ["low", "high"])
        #expect(SubtitleStyle.Color.allCases.map(\.rawValue) == ["white", "yellow"])
        #expect(SubtitleStyle() == style)
        #expect(SubtitleStyle(background: .none) != style)
    }

    @Test("subtitle backing respects solid, none and Reduce Transparency")
    func subtitleBackingResolution() {
        #expect(SubtitleStyle.Background.translucent.backing(reduceTransparency: false) == .translucent)
        #expect(SubtitleStyle.Background.translucent.backing(reduceTransparency: true) == .opaque)
        #expect(SubtitleStyle.Background.solid.backing(reduceTransparency: false) == .opaque)
        #expect(SubtitleStyle.Background.solid.backing(reduceTransparency: true) == .opaque)
        #expect(SubtitleStyle.Background.none.backing(reduceTransparency: false) == nil)
        #expect(SubtitleStyle.Background.none.backing(reduceTransparency: true) == nil)
    }

    @Test("overlay geometry keeps large text inside video bounds")
    func overlayGeometryBounds() {
        let portraitLow = SubtitleOverlayGeometry(
            containerWidth: 393,
            containerHeight: 760,
            position: .low,
            preferredLowClearance: 140
        )
        #expect(portraitLow.bottomInset == 140)
        #expect(portraitLow.availableTextHeight == 760 - 140 - 12)
        #expect(portraitLow.maxTextWidth == 345)

        let portraitHigh = SubtitleOverlayGeometry(
            containerWidth: 393,
            containerHeight: 760,
            position: .high,
            preferredLowClearance: 140
        )
        #expect(portraitHigh.bottomInset == 228)
        #expect(portraitHigh.availableTextHeight == 760 - 228 - 12)

        let landscape = SubtitleOverlayGeometry(
            containerWidth: 852,
            containerHeight: 360,
            position: .high,
            preferredLowClearance: 336
        )
        #expect(abs(landscape.bottomInset - 126) < 0.001)
        #expect(landscape.bottomInset <= 360 * 0.35 + 0.001)
        #expect(abs(landscape.availableTextHeight - (360 - 126 - 12)) < 0.001)
        #expect(landscape.availableTextHeight > 0)
        #expect(landscape.maxTextWidth == 560)

        let tiny = SubtitleOverlayGeometry(
            containerWidth: 120,
            containerHeight: 80,
            position: .low,
            preferredLowClearance: 140,
            horizontalMargin: 24,
            topMargin: 12
        )
        #expect(tiny.bottomInset == 20)
        #expect(tiny.availableTextHeight == 48)
        #expect(tiny.maxTextWidth == 72)

        let invalid = SubtitleOverlayGeometry(
            containerWidth: .infinity,
            containerHeight: .nan,
            position: .low,
            preferredLowClearance: .infinity
        )
        #expect(invalid.bottomInset == 0)
        #expect(invalid.availableTextHeight == 0)
        #expect(invalid.maxTextWidth == 0)
    }

    @Test("subtitle offset labels localize signs, decimals and units in six locales")
    func offsetLabelsLocalized() throws {
        let expected: [AppLocale: (Double) -> String] = [
            .en: { $0 == 0 ? "0.0s" : ($0 > 0 ? "+0.5s" : "−1.0s") },
            .fr: { $0 == 0 ? "0,0 s" : ($0 > 0 ? "+0,5 s" : "−1,0 s") },
            .de: { $0 == 0 ? "0,0s" : ($0 > 0 ? "+0,5s" : "−1,0s") },
            .ar: { $0 == 0 ? "0.0 ث" : ($0 > 0 ? "+0.5 ث" : "−1.0 ث") },
            .es: { $0 == 0 ? "0,0 s" : ($0 > 0 ? "+0,5 s" : "−1,0 s") },
            .pt: { $0 == 0 ? "0,0s" : ($0 > 0 ? "+0,5s" : "−1,0s") },
        ]
        for locale in AppLocale.allCases {
            let format = try #require(expected[locale])
            let foundation = locale.foundationLocale
            #expect(MediaFormatting.subtitleOffsetText(0, locale: foundation) == format(0))
            #expect(MediaFormatting.subtitleOffsetText(0.5, locale: foundation) == format(0.5))
            #expect(MediaFormatting.subtitleOffsetText(-1, locale: foundation) == format(-1))
            #expect(
                MediaFormatting.subtitleOffsetText(999, locale: foundation)
                    == MediaFormatting.subtitleOffsetText(30, locale: foundation)
            )
            let strings = AppStrings.forLocale(locale)
            #expect(strings.subtitleSyncHint("+0.5s").contains("+0.5s"))
        }
        #expect(AppStrings.english.player.subtitleOffsetFormat == "%@s")
        #expect(AppStrings.french.player.subtitleOffsetFormat == "%@ s")
        #expect(AppStrings.arabic.player.subtitleOffsetFormat == "%@ ث")
    }
}

@Suite("Player subtitle session")
@MainActor
struct PlayerSubtitleSessionTests {
    private let vttTrack = subtitleTrack(id: "en", language: "en", isDefault: true)

    @Test("auto-selects the preferred language and loads its WebVTT")
    func autoSelectionLoadsCues() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let fr = subtitleTrack(id: "fr", language: "fr", isDefault: true)
        source.subtitlesResult = .success([fr, vttTrack])
        source.vttByTrack["en"] = vtt([("00:01.000", "00:03.000", "Hello")])
        session.reset(itemID: "m1")

        let outcome = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(preferredLanguage: "en")
        )
        #expect(outcome == .loaded)
        #expect(session.tracks.map(\.id) == ["fr", "en"])
        #expect(session.selectedSubtitleId == "en")
        #expect(session.effectiveSubtitleTrack?.id == "en")
        #expect(source.vttRequests == ["en"])
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Hello")
        session.updatePosition(3)
        #expect(session.activeSubtitleText == nil)
    }

    @Test("forced tracks stay visible while off and selecting Off keeps the forced track")
    func forcedWhileOff() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let forced = subtitleTrack(id: "forced", language: "fr", forced: true)
        let defaultTrack = subtitleTrack(id: "default", language: "en", isDefault: true)
        source.subtitlesResult = .success([defaultTrack, forced])
        source.vttByTrack["default"] = vtt([("00:01.000", "00:05.000", "Default")])
        source.vttByTrack["forced"] = vtt([("00:01.000", "00:05.000", "Forced")])
        session.reset(itemID: "m1")

        let offLoad = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off, preferredLanguage: "en")
        )
        #expect(offLoad == .loaded)
        #expect(session.selectedSubtitleId == nil)
        #expect(session.effectiveSubtitleTrack?.id == "forced")
        #expect(session.showsForcedTrackWhileOff)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Forced")

        let selected = await session.selectSubtitle("default", using: source)
        #expect(selected == .loaded)
        #expect(session.selectedSubtitleId == "default")
        #expect(!session.showsForcedTrackWhileOff)
        #expect(session.activeSubtitleText == "Default")

        let offAgain = await session.selectSubtitle(nil, using: source)
        #expect(offAgain == .loaded)
        #expect(session.selectedSubtitleId == nil)
        #expect(session.showsForcedTrackWhileOff)
        #expect(session.activeSubtitleText == "Forced")
    }

    @Test("foreign_audio uses the primary technical audio language")
    func foreignAudioUsesAudioLanguage() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let en = subtitleTrack(id: "en", language: "en")
        let defaultTrack = subtitleTrack(id: "default", language: "fr", isDefault: true)
        source.subtitlesResult = .success([en, defaultTrack])
        source.vttByTrack["en"] = vtt([("00:01.000", "00:02.000", "English")])
        source.vttByTrack["default"] = vtt([("00:01.000", "00:02.000", "Default")])
        session.reset(itemID: "m1")

        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(
                mode: .foreignAudio,
                preferredLanguage: "en",
                audioLanguage: "ja"
            )
        )
        #expect(session.selectedSubtitleId == "en")

        session.reset(itemID: "m1")
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(
                mode: .foreignAudio,
                preferredLanguage: "en",
                audioLanguage: "en"
            )
        )
        #expect(session.selectedSubtitleId == "default")
    }

    @Test("unknown or non-servable selections are ignored without changing cues")
    func rejectsInvalidSelection() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let pgs = subtitleTrack(
            id: "pgs",
            format: "hdmv_pgs_subtitle",
            servable: false,
            burnable: true
        )
        source.subtitlesResult = .success([vttTrack, pgs])
        source.vttByTrack["en"] = vtt([("00:01.000", "00:04.000", "Keep")])
        session.reset(itemID: "m1")
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Keep")
        let before = source.vttRequests

        let nonServable = await session.selectSubtitle("pgs", using: source)
        let unknown = await session.selectSubtitle("missing", using: source)
        #expect(nonServable == .stale)
        #expect(unknown == .stale)
        #expect(session.selectedSubtitleId == "en")
        #expect(session.activeSubtitleText == "Keep")
        #expect(source.vttRequests == before)
    }

    @Test("manual Off before tracks arrive suppresses the default auto-select")
    func manualChoiceBeforeTracks() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        source.subtitlesResult = .success([vttTrack])
        source.vttByTrack["en"] = vtt([("00:01.000", "00:02.000", "Late")])
        session.reset(itemID: "m1")
        _ = await session.selectSubtitle(nil, using: source)
        #expect(session.selectedSubtitleId == nil)

        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(preferredLanguage: "en")
        )
        #expect(session.selectedSubtitleId == nil)
        #expect(session.effectiveSubtitleTrack == nil)
        #expect(source.vttRequests.isEmpty)
        session.updatePosition(1.5)
        #expect(session.activeSubtitleText == nil)
    }

    @Test("stale track-list responses do not mutate a replacement item or expire the session")
    func staleTrackList() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        var unauthorizedCount = 0
        session.onUnauthorized = { unauthorizedCount += 1 }
        session.reset(itemID: "m1")
        let suspension = PlaybackSuspension()
        source.subtitlesSuspension = suspension
        source.subtitlesResult = .success([vttTrack])

        let oldTask = Task {
            await session.loadTracks(
                itemId: "m1",
                using: source,
                preference: SubtitleSelectionPreference()
            )
        }
        await suspension.waitUntilSuspended()
        session.reset(itemID: "m2")
        suspension.resume()
        let oldOutcome = await oldTask.value
        #expect(oldOutcome == .stale)
        #expect(session.tracks.isEmpty)
        #expect(session.selectedSubtitleId == nil)
        #expect(source.vttRequests.isEmpty)
        #expect(unauthorizedCount == 0)

        let staleAuth = PlaybackSuspension()
        source.subtitlesSuspension = staleAuth
        source.subtitlesResult = .failure(MarinerError.unauthorized)
        let unauthorizedTask = Task {
            await session.loadTracks(
                itemId: "m2",
                using: source,
                preference: SubtitleSelectionPreference()
            )
        }
        await staleAuth.waitUntilSuspended()
        session.reset(itemID: "m3")
        staleAuth.resume()
        let authOutcome = await unauthorizedTask.value
        #expect(authOutcome == .stale)
        #expect(unauthorizedCount == 0)
    }

    @Test("stale subtitle fetches cannot overwrite a newer selection or trigger 401")
    func staleSubtitleFetch() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        var unauthorizedCount = 0
        session.onUnauthorized = { unauthorizedCount += 1 }
        let a = subtitleTrack(id: "a", language: "en")
        let b = subtitleTrack(id: "b", language: "fr")
        let c = subtitleTrack(id: "c", language: "de")
        source.subtitlesResult = .success([a, b, c])
        source.vttByTrack["b"] = vtt([("00:01.000", "00:05.000", "New")])
        source.vttByTrack["c"] = vtt([("00:01.000", "00:05.000", "Current")])
        session.reset(itemID: "m1")
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        )
        #expect(session.selectedSubtitleId == nil)

        let oldSuspension = PlaybackSuspension()
        source.vttSuspensions["a"] = oldSuspension
        source.vttErrors["a"] = MarinerError.unauthorized
        let oldTask = Task { await session.selectSubtitle("a", using: source) }
        await oldSuspension.waitUntilSuspended()
        let newOutcome = await session.selectSubtitle("b", using: source)
        #expect(newOutcome == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "New")

        oldSuspension.resume()
        let oldOutcome = await oldTask.value
        #expect(oldOutcome == .stale)
        #expect(unauthorizedCount == 0)
        #expect(session.selectedSubtitleId == "b")
        #expect(session.activeSubtitleText == "New")

        let currentOutcome = await session.selectSubtitle("c", using: source)
        #expect(currentOutcome == .loaded)
        #expect(session.activeSubtitleText == "Current")

        let unauthorizedSuspension = PlaybackSuspension()
        source.vttSuspensions["c"] = unauthorizedSuspension
        source.vttErrors["c"] = MarinerError.unauthorized
        let authTask = Task { await session.selectSubtitle("c", using: source) }
        await unauthorizedSuspension.waitUntilSuspended()
        session.reset(itemID: "m2")
        unauthorizedSuspension.resume()
        let authOutcome = await authTask.value
        #expect(authOutcome == .stale)
        #expect(unauthorizedCount == 0)
    }

    @Test("current unauthorized track list and subtitle fetches notify once and clear cues")
    func currentUnauthorized() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        var unauthorizedCount = 0
        session.onUnauthorized = { unauthorizedCount += 1 }
        session.reset(itemID: "m1")
        source.subtitlesResult = .failure(MarinerError.unauthorized)
        let listOutcome = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(listOutcome == .unauthorized)
        #expect(unauthorizedCount == 1)
        #expect(session.tracks.isEmpty)

        source.subtitlesResult = .success([vttTrack])
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        )
        source.vttErrors["en"] = MarinerError.unauthorized
        let selectOutcome = await session.selectSubtitle("en", using: source)
        #expect(selectOutcome == .unauthorized)
        #expect(unauthorizedCount == 2)
        #expect(session.selectedSubtitleId == "en")
        #expect(session.activeSubtitleText == nil)
    }

    @Test("non-unauthorized subtitle fetch failures stay optional and clear cues")
    func subtitleFailure() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        var unauthorizedCount = 0
        session.onUnauthorized = { unauthorizedCount += 1 }
        session.reset(itemID: "m1")
        source.subtitlesResult = .failure(MarinerError.invalidResponse)
        let listOutcome = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(listOutcome == .failed)
        #expect(session.tracks.isEmpty)

        source.subtitlesResult = .success([vttTrack])
        source.vttByTrack["en"] = vtt([("00:01.000", "00:03.000", "Hello")])
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Hello")
        source.vttErrors["en"] = MarinerError.invalidResponse
        let failOutcome = await session.selectSubtitle("en", using: source)
        #expect(failOutcome == .failed)
        #expect(session.activeSubtitleText == nil)
        #expect(unauthorizedCount == 0)
    }

    @Test("sync offset and style stay session-only while offset resets on a new item")
    func syncAndStyleLifecycle() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        source.subtitlesResult = .success([vttTrack])
        source.vttByTrack["en"] = vtt([("00:10.000", "00:12.000", "Ten")])
        session.reset(itemID: "m1")
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        session.updatePosition(9.6)
        #expect(session.activeSubtitleText == nil)
        session.adjustSyncOffset(by: 0.5)
        #expect(session.syncOffset == 0.5)
        #expect(session.activeSubtitleText == "Ten")
        session.setSyncOffset(999)
        #expect(session.syncOffset == 30)
        session.adjustSyncOffset(by: -100)
        #expect(session.syncOffset == -30)
        session.setSyncOffset(.nan)
        #expect(session.syncOffset == 0)
        session.setSyncOffset(1)
        #expect(session.syncOffset == 1)
        session.updatePosition(.nan)
        session.updatePosition(-5)
        #expect(session.activeSubtitleText == nil)

        let style = SubtitleStyle(size: .large, color: .yellow, background: .none, position: .high)
        session.setStyle(style)
        #expect(session.style == style)
        session.setStyle(style)
        #expect(session.style == style)

        session.reset(itemID: "m2")
        #expect(session.syncOffset == 0)
        #expect(session.style == style)
        #expect(session.tracks.isEmpty)
        #expect(session.selectedSubtitleId == nil)
        #expect(session.activeSubtitleText == nil)
    }

    @Test("sidecar cues stay aligned to content time across HLS restarts and seeks")
    func hlsSidecarTiming() async throws {
        let player = FakePlaybackPlayer()
        let service = FakePlaybackService()
        let engine = PlaybackEngine(
            player: player,
            service: service,
            recordsProgress: false,
            clientSessionId: "client-subtitle"
        )
        let session = PlayerSubtitleSession()
        engine.onPresentationChanged = { [weak session] in
            session?.updatePosition(engine.position)
        }
        let first = HlsSession(
            sessionId: "hls-1",
            masterPlaylistUrl: "/api/v1/hls/hls-1/master.m3u8",
            durationSeconds: 600,
            startSeconds: 60
        )
        let second = HlsSession(
            sessionId: "hls-2",
            masterPlaylistUrl: "/api/v1/hls/hls-2/master.m3u8",
            durationSeconds: 600,
            startSeconds: 19.5
        )
        service.startResults = [.success(first), .success(second)]
        let source = FakeSubtitleSource()
        source.subtitlesResult = .success([vttTrack])
        source.vttByTrack["en"] = vtt([
            ("00:20.000", "00:30.000", "At twenty"),
            ("00:02:00.000", "00:02:10.000", "At two minutes"),
        ])

        await engine.prepareForLoad(itemId: "m1")
        session.reset(itemID: "m1")
        let loadOutcome = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(loadOutcome == .loaded)
        session.adjustSyncOffset(by: 1)

        try await engine.startHls(itemId: "m1", resume: 60, knownDuration: 600, volume: nil)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeControl(.playing))
        await engine.handle(.timeMoved(64))
        #expect(engine.position == 124)
        #expect(session.activeSubtitleText == "At two minutes")

        await engine.seek(toContentSeconds: 19.5)
        #expect(engine.position == 19.5)
        #expect(session.activeSubtitleText == "At twenty")
        #expect(service.startCalls.count == 2)
        #expect(service.startCalls.last?.startSeconds == 19.5)
        #expect(engine.currentSessionId == "hls-2")
        #expect(engine.windowStart == 19.5)
        #expect(session.syncOffset == 1)

        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        await engine.handle(.timeMoved(2))
        #expect(engine.position == 21.5)
        #expect(session.activeSubtitleText == "At twenty")
        await engine.handle(.timeMoved(10))
        #expect(engine.position == 29.5)
        #expect(session.activeSubtitleText == nil)
        #expect(session.selectedSubtitleId == "en")
    }

    @Test("overlapping same-item discovery keeps only the newest tracks")
    func overlappingDiscoveryLatestWins() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let old = subtitleTrack(id: "old", language: "en", isDefault: true)
        let new = subtitleTrack(id: "new", language: "fr", isDefault: true)
        source.subtitlesResults = [.success([old]), .success([new])]
        let oldSuspension = PlaybackSuspension()
        source.subtitlesSuspensionsByCall[0] = oldSuspension
        source.vttByTrack["old"] = vtt([("00:01.000", "00:03.000", "Old")])
        source.vttByTrack["new"] = vtt([("00:01.000", "00:03.000", "New")])
        session.reset(itemID: "m1")

        let oldTask = Task {
            await session.loadTracks(
                itemId: "m1",
                using: source,
                preference: SubtitleSelectionPreference()
            )
        }
        await oldSuspension.waitUntilSuspended()
        #expect(session.discoveryState == .loading)
        #expect(session.cueLoadState == .idle)

        let newOutcome = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(newOutcome == .loaded)
        #expect(session.discoveryState == .loaded)
        #expect(session.tracks.map(\.id) == ["new"])
        #expect(session.selectedSubtitleId == "new")
        #expect(session.cueLoadState == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "New")

        oldSuspension.resume()
        let oldOutcome = await oldTask.value
        #expect(oldOutcome == .stale)
        #expect(session.tracks.map(\.id) == ["new"])
        #expect(session.selectedSubtitleId == "new")
        #expect(session.discoveryState == .loaded)
        #expect(session.cueLoadState == .loaded)
        #expect(source.vttRequests == ["new"])
    }

    @Test("stale 401 from an overlapping same-item discovery is ignored")
    func overlappingDiscoveryStale401() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let new = subtitleTrack(id: "new", language: "en", isDefault: true)
        source.subtitlesResults = [
            .failure(MarinerError.unauthorized),
            .success([new]),
        ]
        let oldSuspension = PlaybackSuspension()
        source.subtitlesSuspensionsByCall[0] = oldSuspension
        source.vttByTrack["new"] = vtt([("00:01.000", "00:03.000", "New")])
        var unauthorizedCount = 0
        session.onUnauthorized = { unauthorizedCount += 1 }
        session.reset(itemID: "m1")

        let oldTask = Task {
            await session.loadTracks(
                itemId: "m1",
                using: source,
                preference: SubtitleSelectionPreference()
            )
        }
        await oldSuspension.waitUntilSuspended()
        let newOutcome = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(newOutcome == .loaded)
        #expect(session.discoveryState == .loaded)
        #expect(session.tracks.map(\.id) == ["new"])

        oldSuspension.resume()
        let oldOutcome = await oldTask.value
        #expect(oldOutcome == .stale)
        #expect(unauthorizedCount == 0)
        #expect(session.discoveryState == .loaded)
        #expect(session.tracks.map(\.id) == ["new"])
        #expect(session.selectedSubtitleId == "new")
    }

    @Test("stale 401 from an overlapping same-item cue fetch is ignored")
    func overlappingDiscoveryStaleCue401() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let old = subtitleTrack(id: "old", language: "en", isDefault: true)
        let new = subtitleTrack(id: "new", language: "fr", isDefault: true)
        source.subtitlesResults = [.success([old]), .success([new])]
        let oldCueSuspension = PlaybackSuspension()
        source.vttSuspensions["old"] = oldCueSuspension
        source.vttErrors["old"] = MarinerError.unauthorized
        source.vttByTrack["new"] = vtt([("00:01.000", "00:03.000", "New")])
        var unauthorizedCount = 0
        session.onUnauthorized = { unauthorizedCount += 1 }
        session.reset(itemID: "m1")

        let oldTask = Task {
            await session.loadTracks(
                itemId: "m1",
                using: source,
                preference: SubtitleSelectionPreference()
            )
        }
        await oldCueSuspension.waitUntilSuspended()
        #expect(session.tracks.map(\.id) == ["old"])
        #expect(session.cueLoadState == .loading)

        let newOutcome = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(newOutcome == .loaded)
        #expect(session.tracks.map(\.id) == ["new"])
        #expect(session.selectedSubtitleId == "new")
        #expect(session.cueLoadState == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "New")

        oldCueSuspension.resume()
        let oldOutcome = await oldTask.value
        #expect(oldOutcome == .stale)
        #expect(unauthorizedCount == 0)
        #expect(session.tracks.map(\.id) == ["new"])
        #expect(session.selectedSubtitleId == "new")
        #expect(session.cueLoadState == .loaded)
        #expect(session.activeSubtitleText == "New")
    }

    @Test("A removed manual track falls back to the current profile preference")
    func removedManualTrack() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        session.reset(itemID: "m1")
        await session.selectSubtitle("removed", using: source)
        source.subtitlesResult = .success([subtitleTrack(id: "en", isDefault: true)])
        _ = await session.loadTracks(itemId: "m1", using: source, preference: .init())
        #expect(session.selectedSubtitleId == "en")
        #expect(source.vttRequests == ["en"])
    }

    @Test("Cancellation with a noncooperative source leaves discovery retryable")
    func cancelledDiscovery() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let discovery = PlaybackSuspension()
        source.subtitlesSuspension = discovery
        session.reset(itemID: "m1")
        let task = Task {
            await session.loadTracks(itemId: "m1", using: source, preference: .init())
        }
        await discovery.waitUntilSuspended()
        task.cancel()
        discovery.resume()
        #expect(await task.value == .stale)
        #expect(session.discoveryState == .failed)
        source.subtitlesSuspension = nil
        #expect(await session.retry(using: source, preference: .init()) == .loaded)
        #expect(session.discoveryState == .loaded)
    }

    @Test("manual track selection during discovery wins over automatic selection")
    func manualTrackSelectionDuringDiscovery() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let en = subtitleTrack(id: "en", language: "en", isDefault: true)
        let fr = subtitleTrack(id: "fr", language: "fr")
        source.subtitlesResult = .success([en, fr])
        let discovery = PlaybackSuspension()
        source.subtitlesSuspension = discovery
        source.vttByTrack["en"] = vtt([("00:01.000", "00:03.000", "English")])
        source.vttByTrack["fr"] = vtt([("00:01.000", "00:03.000", "French")])
        session.reset(itemID: "m1")

        let task = Task {
            await session.loadTracks(
                itemId: "m1",
                using: source,
                preference: SubtitleSelectionPreference(preferredLanguage: "en")
            )
        }
        await discovery.waitUntilSuspended()
        #expect(session.discoveryState == .loading)

        let choice = await session.selectSubtitle("fr", using: source)
        #expect(choice == .loaded)
        #expect(session.selectedSubtitleId == "fr")
        #expect(session.discoveryState == .loading)
        discovery.resume()
        let outcome = await task.value
        #expect(outcome == .loaded)
        #expect(session.selectedSubtitleId == "fr")
        #expect(session.effectiveSubtitleTrack?.id == "fr")
        #expect(session.cueLoadState == .loaded)
        #expect(source.vttRequests == ["fr"])
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "French")
    }

    @Test("Off chosen during discovery suppresses auto-select and keeps forced fallback")
    func offDuringDiscovery() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let defaultTrack = subtitleTrack(id: "default", language: "en", isDefault: true)
        let forced = subtitleTrack(id: "forced", language: "fr", forced: true)
        source.subtitlesResult = .success([defaultTrack, forced])
        let discovery = PlaybackSuspension()
        source.subtitlesSuspension = discovery
        source.vttByTrack["default"] = vtt([("00:01.000", "00:03.000", "Default")])
        source.vttByTrack["forced"] = vtt([("00:01.000", "00:03.000", "Forced")])
        session.reset(itemID: "m1")

        let task = Task {
            await session.loadTracks(
                itemId: "m1",
                using: source,
                preference: SubtitleSelectionPreference(preferredLanguage: "en")
            )
        }
        await discovery.waitUntilSuspended()
        let choice = await session.selectSubtitle(nil, using: source)
        #expect(choice == .loaded)
        #expect(session.selectedSubtitleId == nil)
        discovery.resume()
        let outcome = await task.value
        #expect(outcome == .loaded)
        #expect(session.selectedSubtitleId == nil)
        #expect(session.effectiveSubtitleTrack?.id == "forced")
        #expect(session.cueLoadState == .loaded)
        #expect(session.showsForcedTrackWhileOff)
        #expect(source.vttRequests == ["forced"])
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Forced")
    }

    @Test("same-track selection retries a failed cue load")
    func sameTrackRetry() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        source.subtitlesResult = .success([vttTrack])
        source.vttErrors["en"] = MarinerError.invalidResponse
        session.reset(itemID: "m1")
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(session.discoveryState == .loaded)
        #expect(session.cueLoadState == .failed)
        #expect(session.activeSubtitleText == nil)

        source.vttErrors["en"] = nil
        source.vttByTrack["en"] = vtt([("00:01.000", "00:03.000", "Retried")])
        let outcome = await session.selectSubtitle("en", using: source)
        #expect(outcome == .loaded)
        #expect(session.selectedSubtitleId == "en")
        #expect(session.cueLoadState == .loaded)
        #expect(source.vttRequests == ["en", "en"])
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Retried")
    }

    @Test("discovery and cue states distinguish loading, failure, empty and retry")
    func loadingFailedEmptyAndRetry() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        var unauthorizedCount = 0
        session.onUnauthorized = { unauthorizedCount += 1 }
        session.reset(itemID: "m1")
        #expect(session.discoveryState == .idle)
        #expect(session.cueLoadState == .idle)

        source.subtitlesResult = .failure(MarinerError.invalidResponse)
        let failed = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(failed == .failed)
        #expect(session.discoveryState == .failed)
        #expect(session.tracks.isEmpty)

        source.subtitlesResult = .success([vttTrack])
        source.vttByTrack["en"] = vtt([("00:01.000", "00:03.000", "Recovered")])
        let retried = await session.retry(
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(retried == .loaded)
        #expect(session.discoveryState == .loaded)
        #expect(session.cueLoadState == .loaded)
        #expect(session.selectedSubtitleId == "en")
        #expect(unauthorizedCount == 0)

        source.vttErrors["en"] = MarinerError.invalidResponse
        let cueFailed = await session.selectSubtitle("en", using: source)
        #expect(cueFailed == .failed)
        #expect(session.discoveryState == .loaded)
        #expect(session.cueLoadState == .failed)
        #expect(session.activeSubtitleText == nil)

        source.vttErrors["en"] = nil
        let cueRetried = await session.retry(
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(cueRetried == .loaded)
        #expect(session.cueLoadState == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Recovered")

        session.reset(itemID: "m2")
        source.subtitlesResult = .success([])
        let empty = await session.loadTracks(
            itemId: "m2",
            using: source,
            preference: SubtitleSelectionPreference()
        )
        #expect(empty == .loaded)
        #expect(session.discoveryState == .loaded)
        #expect(session.tracks.isEmpty)
        #expect(session.cueLoadState == .idle)
    }

    @Test("discovery and cue loading states publish before completion")
    func loadingStates() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        source.subtitlesResult = .success([vttTrack])
        let discovery = PlaybackSuspension()
        source.subtitlesSuspension = discovery
        session.reset(itemID: "m1")
        let task = Task {
            await session.loadTracks(
                itemId: "m1",
                using: source,
                preference: SubtitleSelectionPreference()
            )
        }
        await discovery.waitUntilSuspended()
        #expect(session.discoveryState == .loading)
        discovery.resume()
        #expect(await task.value == .loaded)
        #expect(session.discoveryState == .loaded)

        let cueSuspension = PlaybackSuspension()
        source.subtitlesSuspension = nil
        source.vttSuspensions["en"] = cueSuspension
        source.vttByTrack["en"] = vtt([("00:01.000", "00:03.000", "Loaded later")])
        let selection = Task { await session.selectSubtitle("en", using: source) }
        await cueSuspension.waitUntilSuspended()
        #expect(session.cueLoadState == .loading)
        #expect(session.activeSubtitleText == nil)
        cueSuspension.resume()
        let outcome = await selection.value
        #expect(outcome == .loaded)
        #expect(session.cueLoadState == .loaded)
    }

    @Test("forced fallback does not claim visibility until its cues load")
    func forcedFallbackRequiresLoadedCues() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let forced = subtitleTrack(id: "forced", language: "fr", forced: true)
        let defaultTrack = subtitleTrack(id: "default", language: "en", isDefault: true)
        source.subtitlesResult = .success([defaultTrack, forced])
        source.vttErrors["forced"] = MarinerError.invalidResponse
        session.reset(itemID: "m1")

        let outcome = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        )
        #expect(outcome == .loaded)
        #expect(session.selectedSubtitleId == nil)
        #expect(session.effectiveSubtitleTrack?.id == "forced")
        #expect(session.cueLoadState == .failed)
        #expect(!session.showsForcedTrackWhileOff)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == nil)

        source.vttErrors["forced"] = nil
        source.vttByTrack["forced"] = vtt([("00:01.000", "00:03.000", "Forced again")])
        let retried = await session.retry(
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        )
        #expect(retried == .loaded)
        #expect(session.cueLoadState == .loaded)
        #expect(session.showsForcedTrackWhileOff)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Forced again")
    }

    @Test("foreign_audio realigns to active direct audio language without overriding manual choice")
    func foreignAudioFollowsActiveAudioLanguage() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let en = subtitleTrack(id: "en", language: "en")
        let frDefault = subtitleTrack(id: "fr", language: "fr", isDefault: true)
        source.subtitlesResult = .success([en, frDefault])
        source.vttByTrack["en"] = vtt([("00:01.000", "00:03.000", "English")])
        source.vttByTrack["fr"] = vtt([("00:01.000", "00:03.000", "Français")])
        session.reset(itemID: "m1")

        let initial = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(
                mode: .foreignAudio,
                preferredLanguage: "en",
                audioLanguage: "ja"
            )
        )
        #expect(initial == .loaded)
        #expect(session.selectedSubtitleId == "en")
        #expect(source.vttRequests == ["en"])
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "English")

        let aligned = await session.updatePreference(
            SubtitleSelectionPreference(
                mode: .foreignAudio,
                preferredLanguage: "en",
                audioLanguage: "en"
            ),
            using: source
        )
        #expect(aligned == .loaded)
        #expect(session.selectedSubtitleId == "fr")
        #expect(session.cueLoadState == .loaded)
        #expect(source.vttRequests == ["en", "fr"])
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Français")

        let manual = await session.selectSubtitle("en", using: source)
        #expect(manual == .loaded)
        #expect(session.selectedSubtitleId == "en")
        let manualStillWins = await session.updatePreference(
            SubtitleSelectionPreference(
                mode: .foreignAudio,
                preferredLanguage: "en",
                audioLanguage: "ja"
            ),
            using: source
        )
        #expect(manualStillWins == .loaded)
        #expect(session.selectedSubtitleId == "en")
        #expect(session.cueLoadState == .loaded)
        #expect(source.vttRequests == ["en", "fr", "en"])
    }

    @Test("an audio language change during discovery applies when tracks arrive")
    func audioLanguageChangeDuringDiscovery() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let en = subtitleTrack(id: "en", language: "en")
        let frDefault = subtitleTrack(id: "fr", language: "fr", isDefault: true)
        source.subtitlesResult = .success([en, frDefault])
        source.vttByTrack["fr"] = vtt([("00:01.000", "00:03.000", "Français")])
        let discovery = PlaybackSuspension()
        source.subtitlesSuspension = discovery
        session.reset(itemID: "m1")

        let loading = Task {
            await session.loadTracks(
                itemId: "m1",
                using: source,
                preference: SubtitleSelectionPreference(
                    mode: .foreignAudio,
                    preferredLanguage: "en",
                    audioLanguage: "ja"
                )
            )
        }
        await discovery.waitUntilSuspended()
        let updated = await session.updatePreference(
            SubtitleSelectionPreference(
                mode: .foreignAudio,
                preferredLanguage: "en",
                audioLanguage: "en"
            ),
            using: source
        )
        #expect(updated == .loaded)
        #expect(session.discoveryState == .loading)

        discovery.resume()
        let outcome = await loading.value
        #expect(outcome == .loaded)
        #expect(session.selectedSubtitleId == "fr")
        #expect(source.vttRequests == ["fr"])
    }

    @Test("manual subtitle selection wins over a late automatic cue response")
    func manualSelectionWinsOverLatePreferenceUpdate() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let en = subtitleTrack(id: "en", language: "en")
        let frDefault = subtitleTrack(id: "fr", language: "fr", isDefault: true)
        source.subtitlesResult = .success([en, frDefault])
        source.vttByTrack["en"] = vtt([("00:01.000", "00:03.000", "English")])
        source.vttByTrack["fr"] = vtt([("00:01.000", "00:03.000", "Français")])
        session.reset(itemID: "m1")
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(
                mode: .foreignAudio,
                preferredLanguage: "en",
                audioLanguage: "ja"
            )
        )
        #expect(session.selectedSubtitleId == "en")

        let frSuspension = PlaybackSuspension()
        source.vttSuspensions["fr"] = frSuspension
        let automatic = Task {
            await session.updatePreference(
                SubtitleSelectionPreference(
                    mode: .foreignAudio,
                    preferredLanguage: "en",
                    audioLanguage: "en"
                ),
                using: source
            )
        }
        await frSuspension.waitUntilSuspended()
        #expect(session.selectedSubtitleId == "fr")
        #expect(session.cueLoadState == .loading)

        let manual = await session.selectSubtitle("en", using: source)
        #expect(manual == .loaded)
        #expect(session.selectedSubtitleId == "en")
        #expect(session.cueLoadState == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "English")

        frSuspension.resume()
        let outcome = await automatic.value
        #expect(outcome == .stale)
        #expect(session.selectedSubtitleId == "en")
        #expect(session.cueLoadState == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "English")
    }

    @Test("rapid automatic preference updates keep only the latest effective language")
    func rapidPreferenceUpdatesLatestWins() async {
        let session = PlayerSubtitleSession()
        let source = FakeSubtitleSource()
        let en = subtitleTrack(id: "en", language: "en", isDefault: true)
        let fr = subtitleTrack(id: "fr", language: "fr")
        let de = subtitleTrack(id: "de", language: "de")
        source.subtitlesResult = .success([en, fr, de])
        source.vttByTrack["en"] = vtt([("00:01.000", "00:03.000", "English")])
        source.vttByTrack["fr"] = vtt([("00:01.000", "00:03.000", "Français")])
        source.vttByTrack["de"] = vtt([("00:01.000", "00:03.000", "Deutsch")])
        session.reset(itemID: "m1")
        _ = await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(
                mode: .always,
                preferredLanguage: "en"
            )
        )
        #expect(session.selectedSubtitleId == "en")

        let frSuspension = PlaybackSuspension()
        source.vttSuspensions["fr"] = frSuspension
        let first = Task {
            await session.updatePreference(
                SubtitleSelectionPreference(
                    mode: .always,
                    preferredLanguage: "fr"
                ),
                using: source
            )
        }
        await frSuspension.waitUntilSuspended()
        #expect(session.selectedSubtitleId == "fr")

        let second = await session.updatePreference(
            SubtitleSelectionPreference(
                mode: .always,
                preferredLanguage: "de"
            ),
            using: source
        )
        #expect(second == .loaded)
        #expect(session.selectedSubtitleId == "de")
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Deutsch")

        frSuspension.resume()
        let firstOutcome = await first.value
        #expect(firstOutcome == .stale)
        #expect(session.selectedSubtitleId == "de")
        #expect(session.cueLoadState == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Deutsch")
    }

    @Test("stale parse completion cannot clear a newer selection loading state")
    func staleParseKeepsNewerLoading() async {
        let source = FakeSubtitleSource()
        let a = subtitleTrack(id: "a", language: "en")
        let b = subtitleTrack(id: "b", language: "fr")
        source.subtitlesResult = .success([a, b])
        source.vttByTrack["a"] = vtt([("00:01.000", "00:03.000", "Old A")])
        source.vttByTrack["b"] = vtt([("00:01.000", "00:03.000", "New B")])
        let processor = DeferredSubtitleTextProcessor()
        let oldGate = PlaybackSuspension()
        let newGate = PlaybackSuspension()
        processor.parseGates = [oldGate, newGate]
        let session = PlayerSubtitleSession(textProcessor: processor)
        session.reset(itemID: "m1")
        #expect(await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        ) == .loaded)

        let oldTask = Task { await session.selectSubtitle("a", using: source) }
        await oldGate.waitUntilSuspended()
        #expect(session.selectedSubtitleId == "a")
        #expect(session.cueLoadState == .loading)
        #expect(session.activeSubtitleText == nil)

        let newTask = Task { await session.selectSubtitle("b", using: source) }
        await newGate.waitUntilSuspended()
        #expect(session.selectedSubtitleId == "b")
        #expect(session.cueLoadState == .loading)
        #expect(session.activeSubtitleText == nil)

        oldGate.resume()
        #expect(await oldTask.value == .stale)
        #expect(session.selectedSubtitleId == "b")
        #expect(session.cueLoadState == .loading)
        #expect(session.activeSubtitleText == nil)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == nil)

        newGate.resume()
        #expect(await newTask.value == .loaded)
        #expect(session.cueLoadState == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "New B")
        #expect(processor.parseCalls.count == 2)
    }

    @Test("stale parse completion cannot clear a newer cue failure or replacement item")
    func staleParseKeepsNewerFailureAndItem() async {
        let source = FakeSubtitleSource()
        let a = subtitleTrack(id: "a", language: "en")
        let b = subtitleTrack(id: "b", language: "fr")
        let c = subtitleTrack(id: "c", language: "de", isDefault: true)
        source.subtitlesResult = .success([a, b])
        source.vttByTrack["a"] = vtt([("00:01.000", "00:03.000", "Old A")])
        source.vttErrors["b"] = MarinerError.invalidResponse
        let processor = DeferredSubtitleTextProcessor()
        let oldGate = PlaybackSuspension()
        processor.parseGates = [oldGate]
        let session = PlayerSubtitleSession(textProcessor: processor)
        session.reset(itemID: "m1")
        #expect(await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        ) == .loaded)

        let oldTask = Task { await session.selectSubtitle("a", using: source) }
        await oldGate.waitUntilSuspended()
        let failed = await session.selectSubtitle("b", using: source)
        #expect(failed == .failed)
        #expect(session.selectedSubtitleId == "b")
        #expect(session.cueLoadState == .failed)
        #expect(session.activeSubtitleText == nil)

        oldGate.resume()
        #expect(await oldTask.value == .stale)
        #expect(session.selectedSubtitleId == "b")
        #expect(session.cueLoadState == .failed)
        #expect(session.activeSubtitleText == nil)

        let secondGate = PlaybackSuspension()
        processor.parseGates.append(secondGate)
        source.vttErrors["b"] = nil
        source.vttByTrack["b"] = vtt([("00:01.000", "00:03.000", "New B")])
        let oldItemTask = Task { await session.selectSubtitle("b", using: source) }
        await secondGate.waitUntilSuspended()
        source.subtitlesResult = .success([c])
        source.vttByTrack["c"] = vtt([("00:01.000", "00:03.000", "Item C")])
        session.reset(itemID: "m2")
        #expect(await session.loadTracks(
            itemId: "m2",
            using: source,
            preference: SubtitleSelectionPreference()
        ) == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Item C")

        secondGate.resume()
        #expect(await oldItemTask.value == .stale)
        #expect(session.tracks.map(\.id) == ["c"])
        #expect(session.selectedSubtitleId == "c")
        #expect(session.cueLoadState == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Item C")
    }

    @Test("Off during parse ignores the old track and keeps forced fallback loading coherent")
    func offDuringParseKeepsForcedLoading() async {
        let source = FakeSubtitleSource()
        let defaultTrack = subtitleTrack(id: "default", language: "en", isDefault: true)
        let forced = subtitleTrack(id: "forced", language: "fr", forced: true)
        let a = subtitleTrack(id: "a", language: "de")
        source.subtitlesResult = .success([defaultTrack, forced, a])
        source.vttByTrack["default"] = vtt([("00:01.000", "00:03.000", "Default")])
        source.vttByTrack["forced"] = vtt([("00:01.000", "00:03.000", "Forced")])
        source.vttByTrack["a"] = vtt([("00:01.000", "00:03.000", "Old A")])
        let processor = DeferredSubtitleTextProcessor()
        let oldGate = PlaybackSuspension()
        let forcedGate = PlaybackSuspension()
        processor.parseGates = [nil, oldGate, forcedGate]
        let session = PlayerSubtitleSession(textProcessor: processor)
        session.reset(itemID: "m1")
        #expect(await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        ) == .loaded)
        #expect(session.effectiveSubtitleTrack?.id == "forced")
        #expect(session.cueLoadState == .loaded)

        let oldTask = Task { await session.selectSubtitle("a", using: source) }
        await oldGate.waitUntilSuspended()
        #expect(session.selectedSubtitleId == "a")
        #expect(session.cueLoadState == .loading)
        #expect(session.activeSubtitleText == nil)

        let offTask = Task { await session.selectSubtitle(nil, using: source) }
        await forcedGate.waitUntilSuspended()
        #expect(session.selectedSubtitleId == nil)
        #expect(session.effectiveSubtitleTrack?.id == "forced")
        #expect(session.cueLoadState == .loading)
        #expect(session.activeSubtitleText == nil)

        oldGate.resume()
        #expect(await oldTask.value == .stale)
        #expect(session.selectedSubtitleId == nil)
        #expect(session.effectiveSubtitleTrack?.id == "forced")
        #expect(session.cueLoadState == .loading)
        #expect(session.activeSubtitleText == nil)

        forcedGate.resume()
        #expect(await offTask.value == .loaded)
        #expect(session.cueLoadState == .loaded)
        #expect(session.showsForcedTrackWhileOff)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Forced")
    }

    @Test("Off without a forced track stays idle when an old parse completes")
    func offDuringParseLeavesIdle() async {
        let source = FakeSubtitleSource()
        let a = subtitleTrack(id: "a", language: "en")
        source.subtitlesResult = .success([a])
        source.vttByTrack["a"] = vtt([("00:01.000", "00:03.000", "Old A")])
        let processor = DeferredSubtitleTextProcessor()
        let oldGate = PlaybackSuspension()
        processor.parseGates = [oldGate]
        let session = PlayerSubtitleSession(textProcessor: processor)
        session.reset(itemID: "m1")
        #expect(await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        ) == .loaded)
        let oldTask = Task { await session.selectSubtitle("a", using: source) }
        await oldGate.waitUntilSuspended()
        #expect(await session.selectSubtitle(nil, using: source) == .loaded)
        #expect(session.cueLoadState == .idle)

        oldGate.resume()
        #expect(await oldTask.value == .stale)
        #expect(session.selectedSubtitleId == nil)
        #expect(session.effectiveSubtitleTrack == nil)
        #expect(session.cueLoadState == .idle)
        #expect(session.activeSubtitleText == nil)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == nil)
    }

    @Test("cancelling a blocked parse fails the cue load retryably without publishing cues")
    func cancelledParseRetryable() async {
        let source = FakeSubtitleSource()
        let a = subtitleTrack(id: "a", language: "en")
        source.subtitlesResult = .success([a])
        source.vttByTrack["a"] = vtt([("00:01.000", "00:03.000", "Retried")])
        let processor = DeferredSubtitleTextProcessor()
        let gate = PlaybackSuspension()
        processor.parseGates = [gate]
        let session = PlayerSubtitleSession(textProcessor: processor)
        session.reset(itemID: "m1")
        #expect(await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        ) == .loaded)
        let task = Task { await session.selectSubtitle("a", using: source) }
        await gate.waitUntilSuspended()
        task.cancel()
        gate.resume()
        #expect(await task.value == .stale)
        #expect(session.selectedSubtitleId == "a")
        #expect(session.cueLoadState == .failed)
        #expect(session.activeSubtitleText == nil)

        #expect(await session.retry(
            using: source,
            preference: SubtitleSelectionPreference()
        ) == .loaded)
        #expect(session.cueLoadState == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "Retried")
    }

    @Test("track removal during parse keeps newer tracks and idle cue state")
    func trackRemovalDuringParseKeepsNewerTracks() async {
        let source = FakeSubtitleSource()
        let a = subtitleTrack(id: "a", language: "en")
        let b = subtitleTrack(id: "b", language: "fr")
        source.subtitlesResult = .success([a, b])
        source.vttByTrack["a"] = vtt([("00:01.000", "00:03.000", "Old A")])
        source.vttByTrack["b"] = vtt([("00:01.000", "00:03.000", "New B")])
        let processor = DeferredSubtitleTextProcessor()
        let oldGate = PlaybackSuspension()
        processor.parseGates = [oldGate]
        let session = PlayerSubtitleSession(textProcessor: processor)
        session.reset(itemID: "m1")
        #expect(await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        ) == .loaded)
        let oldTask = Task { await session.selectSubtitle("a", using: source) }
        await oldGate.waitUntilSuspended()

        source.subtitlesResult = .success([b])
        #expect(await session.refreshTracks() == .loaded)
        #expect(session.tracks.map(\.id) == ["b"])
        #expect(session.selectedSubtitleId == nil)
        #expect(session.cueLoadState == .idle)

        oldGate.resume()
        #expect(await oldTask.value == .stale)
        #expect(session.tracks.map(\.id) == ["b"])
        #expect(session.selectedSubtitleId == nil)
        #expect(session.cueLoadState == .idle)
        #expect(session.activeSubtitleText == nil)
    }

    @Test("cancelled stale parse keeps a newer selection loading")
    func cancelledParseKeepsNewerLoading() async {
        let source = FakeSubtitleSource()
        let a = subtitleTrack(id: "a", language: "en")
        let b = subtitleTrack(id: "b", language: "fr")
        source.subtitlesResult = .success([a, b])
        source.vttByTrack["a"] = vtt([("00:01.000", "00:03.000", "Old A")])
        source.vttByTrack["b"] = vtt([("00:01.000", "00:03.000", "New B")])
        let processor = DeferredSubtitleTextProcessor()
        let oldGate = PlaybackSuspension()
        let newGate = PlaybackSuspension()
        processor.parseGates = [oldGate, newGate]
        let session = PlayerSubtitleSession(textProcessor: processor)
        session.reset(itemID: "m1")
        #expect(await session.loadTracks(
            itemId: "m1",
            using: source,
            preference: SubtitleSelectionPreference(mode: .off)
        ) == .loaded)
        let oldTask = Task { await session.selectSubtitle("a", using: source) }
        await oldGate.waitUntilSuspended()
        let newTask = Task { await session.selectSubtitle("b", using: source) }
        await newGate.waitUntilSuspended()
        oldTask.cancel()
        oldGate.resume()
        #expect(await oldTask.value == .stale)
        #expect(session.selectedSubtitleId == "b")
        #expect(session.cueLoadState == .loading)
        #expect(session.activeSubtitleText == nil)

        newGate.resume()
        #expect(await newTask.value == .loaded)
        session.updatePosition(2)
        #expect(session.activeSubtitleText == "New B")
    }
}
