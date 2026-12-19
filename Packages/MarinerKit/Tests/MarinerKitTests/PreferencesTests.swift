import Foundation
import Testing
@testable import MarinerKit

@Suite("Preferences models")
struct PreferencesTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    @Test("decodes typed preference values with bounds")
    func decodesPreferenceValues() throws {
        let json = """
        {"preferences":[
          {"key":"playback.next_up_wait","value":12,"source":"profile","kind":"int","section":"playback","options":[],"hidden":false,"min":0,"max":30},
          {"key":"playback.default_volume","value":55,"source":"default","kind":"percent","section":"playback","options":[],"hidden":false},
          {"key":"playback.on_finish","value":"home","source":"profile","kind":"oneof","section":"playback","options":["stay","home","details"],"hidden":false},
          {"key":"playback.autoplay_next","value":false,"source":"profile","kind":"bool","section":"playback","options":[],"hidden":false}
        ]}
        """
        let snapshot = try decoder.decode(PreferencesResponse.self, from: Data(json.utf8))
        #expect(snapshot.preferences.count == 4)
        let wait = snapshot.preferences[0]
        #expect(wait.min == 0)
        #expect(wait.max == 30)
        #expect(wait.intValue == 12)
        #expect(snapshot.preferences[1].min == nil)
        #expect(snapshot.preferences[2].options == ["stay", "home", "details"])
        #expect(snapshot.preferences[3].boolValue == false)
    }

    @Test("out-of-range registry numbers fall back without losing valid settings")
    func oversizedPreferences() throws {
        let json = """
        {"preferences":[
          {"key":"playback.next_up_wait","value":1e100,"source":"profile","kind":"int","section":"playback","options":[],"hidden":false},
          {"key":"playback.default_volume","value":-1e100,"source":"profile","kind":"percent","section":"playback","options":[],"hidden":false},
          {"key":"playback.autoplay_next","value":false,"source":"profile","kind":"bool","section":"playback","options":[],"hidden":false}
        ]}
        """
        let snapshot = try decoder.decode(PreferencesResponse.self, from: Data(json.utf8))
        #expect(PlaybackPreferences(response: snapshot) == PlaybackPreferences(autoplayNext: false))
        var slider = PreferenceSliderDraft(initialValue: 50, bounds: 0...100)
        #expect(slider.commit(1e100) == 100)
        #expect(slider.commit(-1e100) == 0)
    }

    @Test("derives playback settings from a registry snapshot")
    func derivesPlaybackSettings() throws {
        let json = """
        {"preferences":[
          {"key":"playback.autoplay_next","value":false,"source":"profile","kind":"bool","section":"playback","options":[],"hidden":false},
          {"key":"playback.next_up_wait","value":25,"source":"profile","kind":"int","section":"playback","options":[],"hidden":false},
          {"key":"playback.on_finish","value":"home","source":"profile","kind":"oneof","section":"playback","options":["stay","home","details"],"hidden":false},
          {"key":"playback.resume_behaviour","value":"restart","source":"profile","kind":"oneof","section":"playback","options":["ask","resume","restart"],"hidden":false},
          {"key":"playback.default_volume","value":45,"source":"profile","kind":"percent","section":"playback","options":[],"hidden":false},
          {"key":"subtitles.default_mode","value":"off","source":"profile","kind":"oneof","section":"subtitles","options":["off","always","foreign_audio"],"hidden":false},
          {"key":"subtitles.preferred_language","value":"de","source":"profile","kind":"language","section":"subtitles","options":[],"hidden":false},
          {"key":"subtitles.prefer_forced","value":true,"source":"profile","kind":"bool","section":"subtitles","options":[],"hidden":false},
          {"key":"home.ordering","value":"recent","source":"profile","kind":"oneof","section":"discovery","options":["smart","recent"],"hidden":false}
        ]}
        """
        let snapshot = try decoder.decode(PreferencesResponse.self, from: Data(json.utf8))
        let settings = PlaybackPreferences(response: snapshot)
        #expect(settings.autoplayNext == false)
        #expect(settings.nextUpWait == 25)
        #expect(settings.onFinish == "home")
        #expect(settings.resumeBehaviour == "restart")
        #expect(settings.defaultVolume == 45)
        #expect(settings.subtitleDefaultMode == "off")
        #expect(settings.preferredSubtitleLanguage == "de")
        #expect(settings.preferForced)
        #expect(settings.homeOrdering == "recent")
    }

    @Test("clamps numeric bounds and normalizes unknown playback preference values")
    func normalizesPlaybackSettings() throws {
        let json = """
        {"preferences":[
          {"key":"playback.autoplay_next","value":"yes","source":"profile","kind":"bool","section":"playback","options":[],"hidden":false},
          {"key":"playback.next_up_wait","value":99,"source":"profile","kind":"int","section":"playback","options":[],"hidden":false,"min":0,"max":30},
          {"key":"playback.on_finish","value":"unknown","source":"profile","kind":"oneof","section":"playback","options":["stay","home","details"],"hidden":false},
          {"key":"playback.resume_behaviour","value":"sometimes","source":"profile","kind":"oneof","section":"playback","options":["ask","resume","restart"],"hidden":false},
          {"key":"playback.default_volume","value":140,"source":"profile","kind":"percent","section":"playback","options":[],"hidden":false},
          {"key":"subtitles.default_mode","value":"when_missing","source":"profile","kind":"oneof","section":"subtitles","options":["off","always","foreign_audio"],"hidden":false}
        ]}
        """
        let snapshot = try decoder.decode(PreferencesResponse.self, from: Data(json.utf8))
        let settings = PlaybackPreferences(response: snapshot)
        #expect(settings.autoplayNext)
        #expect(settings.nextUpWait == 30)
        #expect(settings.onFinish == "stay")
        #expect(settings.resumeBehaviour == "ask")
        #expect(settings.defaultVolume == 100)
        #expect(settings.subtitleDefaultMode == "always")

        let lowJSON = """
        {"preferences":[
          {"key":"playback.next_up_wait","value":-5,"source":"profile","kind":"int","section":"playback","options":[],"hidden":false,"min":0,"max":30},
          {"key":"playback.on_finish","value":"details","source":"profile","kind":"oneof","section":"playback","options":["stay","home","details"],"hidden":false},
          {"key":"playback.resume_behaviour","value":"resume","source":"profile","kind":"oneof","section":"playback","options":["ask","resume","restart"],"hidden":false},
          {"key":"playback.default_volume","value":-10,"source":"profile","kind":"percent","section":"playback","options":[],"hidden":false},
          {"key":"subtitles.default_mode","value":"foreign_audio","source":"profile","kind":"oneof","section":"subtitles","options":["off","always","foreign_audio"],"hidden":false}
        ]}
        """
        let lowSnapshot = try decoder.decode(PreferencesResponse.self, from: Data(lowJSON.utf8))
        let low = PlaybackPreferences(response: lowSnapshot)
        #expect(low.nextUpWait == 0)
        #expect(low.onFinish == "details")
        #expect(low.resumeBehaviour == "resume")
        #expect(low.defaultVolume == 0)
        #expect(low.subtitleDefaultMode == "foreign_audio")
    }
}
