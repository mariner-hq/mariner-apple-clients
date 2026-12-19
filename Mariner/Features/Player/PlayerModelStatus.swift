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
}
