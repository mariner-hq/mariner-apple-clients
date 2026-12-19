import MarinerKit

extension PlayerModel {
    var didFallBackToHLS: Bool { engine.didFallBackToHLS }

    var modeLabel: String? {
        guard let plan else { return nil }
        if engine.didFallBackToHLS || engine.sourceKind == .hls {
            return strings.player.adaptiveStream
        }
        switch plan.mode {
        case .direct: return strings.player.directPlay
        case .hls: return strings.player.adaptiveStream
        }
    }

    var activeSkipMarker: MediaMarker? {
        markers?.activeSkipMarker(at: position)
    }
}
