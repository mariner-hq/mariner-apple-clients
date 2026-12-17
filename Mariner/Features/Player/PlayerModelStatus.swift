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

    var showsNextUp: Bool {
        guard nextUp != nil, !nextUpDismissed, case .ready = phase, duration > 0 else { return false }
        let wait = Double(max(settings.nextUpWait, 0))
        return position >= max(duration - wait, 0)
    }
}
