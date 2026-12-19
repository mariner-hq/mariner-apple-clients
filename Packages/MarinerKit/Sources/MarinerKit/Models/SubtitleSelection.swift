import Foundation

/// Profile subtitle auto-selection mode mirrored from `subtitles.default_mode`.
public enum SubtitlePreferenceMode: String, Sendable, Equatable, CaseIterable {
    case off
    case always
    case foreignAudio = "foreign_audio"

    /// Unknown profile values fall back to `always`, matching the WebUI.
    public init(settingsValue: String) {
        self = SubtitlePreferenceMode(rawValue: settingsValue) ?? .always
    }
}

/// Inputs for automatic subtitle-track selection. `audioLanguage` is the
/// primary technical audio track language lowercased, or nil when unknown.
public struct SubtitleSelectionPreference: Sendable, Equatable {
    public var mode: SubtitlePreferenceMode
    public var preferredLanguage: String
    public var preferForced: Bool
    public var audioLanguage: String?

    public init(
        mode: SubtitlePreferenceMode = .always,
        preferredLanguage: String = "",
        preferForced: Bool = false,
        audioLanguage: String? = nil
    ) {
        self.mode = mode
        self.preferredLanguage = preferredLanguage
        self.preferForced = preferForced
        self.audioLanguage = audioLanguage
    }

    public init(settings: PlaybackPreferences, audioLanguage: String? = nil) {
        self.init(
            mode: SubtitlePreferenceMode(settingsValue: settings.subtitleDefaultMode),
            preferredLanguage: settings.preferredSubtitleLanguage,
            preferForced: settings.preferForced,
            audioLanguage: audioLanguage
        )
    }
}

/// Pure solo text-subtitle rules mirroring the WebUI resolver and effective
/// forced-track fallback. Only servable text tracks (SRT/ASS/VTT) participate.
public enum SubtitleSelection {
    /// Resolves the automatic track for the profile preference. Exact
    /// language-code matching, preferred-language priority, optional forced
    /// preference, then the container default, matching the WebUI resolver.
    public static func selectTrack(
        from tracks: [SubtitleTrack],
        preference: SubtitleSelectionPreference
    ) -> SubtitleTrack? {
        if preference.mode == .off { return nil }

        let servable = tracks.filter(\.servable)
        if servable.isEmpty { return nil }

        let needsSubtitles = preference.mode != .foreignAudio
            || (!preference.preferredLanguage.isEmpty
                && preference.preferredLanguage != preference.audioLanguage)
        if !needsSubtitles {
            return servable.first(where: \.isDefault)
        }

        if !preference.preferredLanguage.isEmpty {
            let matches = servable.filter { $0.language == preference.preferredLanguage }
            if let match = matches.first {
                if preference.preferForced, let forced = matches.first(where: \.forced) {
                    return forced
                }
                return match
            }
        }

        if preference.preferForced, let forced = servable.first(where: \.forced) {
            return forced
        }

        return servable.first(where: \.isDefault)
    }

    /// A manual selection wins while it points at a servable track. Only an
    /// explicit Off/no selection falls back to the first servable forced track
    /// so forced subtitles still show while subtitles are off, matching the
    /// WebUI subtitle layer. A selected non-servable track displays nothing.
    public static func effectiveTrack(
        selectedID: String?,
        in tracks: [SubtitleTrack]
    ) -> SubtitleTrack? {
        if let selectedID {
            return tracks.first { $0.id == selectedID && $0.servable }
        }
        return tracks.first { $0.servable && $0.forced }
    }

    /// A track may be sent as the server's HLS `subtitle_track_id` only when
    /// the server marked it burnable, it is a non-servable bitmap track for the
    /// current item and it has a usable identifier. Text tracks keep using the
    /// WebVTT endpoint and are never burned in.
    public static func isVerifiedBurnableImageTrack(
        _ track: SubtitleTrack,
        itemID: String
    ) -> Bool {
        guard itemID.trimmedNonEmpty != nil,
              track.mediaItemId == itemID,
              track.id.trimmedNonEmpty != nil
        else { return false }
        return track.burnable && track.subtitleKind == .image
    }

    /// The verified burn track id for an explicit subtitle selection, or nil
    /// when the selection is Off, text or not a burnable image track for this
    /// item. Automatic selection never chooses an image track.
    public static func verifiedBurnTrackID(
        selectedID: String?,
        in tracks: [SubtitleTrack],
        itemID: String
    ) -> String? {
        guard let selectedID,
              let track = tracks.first(where: { $0.id == selectedID }),
              isVerifiedBurnableImageTrack(track, itemID: itemID)
        else { return nil }
        return track.id
    }
}
