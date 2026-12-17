import MarinerKit

extension PlayerModel {
    var modeLabel: String? {
        switch plan?.mode {
        case .direct: strings.player.directPlay
        case .hls: strings.player.adaptiveStream
        case nil: nil
        }
    }

    var activeSkipMarker: MediaMarker? {
        markers?.activeSkipMarker(at: position)
    }

    var finishShouldDismiss: Bool {
        guard didFinish, !settings.autoplayNext || nextUp == nil else { return false }
        return settings.onFinish == "home" || settings.onFinish == "details"
    }

    var showsNextUp: Bool {
        guard nextUp != nil, !nextUpDismissed, case .ready = phase, duration > 0 else { return false }
        let wait = Double(max(settings.nextUpWait, 0))
        return position >= max(duration - wait, 0)
    }

    func defaultSubtitleTrack(in tracks: [SubtitleTrack]) -> SubtitleTrack? {
        let servable = tracks.filter(\.servable)
        if !settings.preferredSubtitleLanguage.isEmpty,
           let preferred = servable.first(where: {
               ($0.language ?? "").lowercased().hasPrefix(settings.preferredSubtitleLanguage.lowercased())
           }) {
            return preferred
        }
        if settings.preferForced, let forced = servable.first(where: { $0.forced }) {
            return forced
        }
        return servable.first(where: { $0.isDefault || $0.forced })
    }
}
