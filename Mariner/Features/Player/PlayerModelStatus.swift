import AVFoundation
import MarinerKit

extension PlayerModel {
    var hasStartedPlayback: Bool { startup.hasOutput }

    /// Item readiness permits transport commands, but it does not mean that
    /// autoplay has produced anything a viewer can see or hear.
    var presentationPhase: Phase {
        phase == .ready && startup.awaitsOutput(for: engine) ? .loading : phase
    }

    /// The layer can become ready on either side of the playing event.
    /// Re-read the current layer on the main actor, never a queued value
    /// from a replaced item or a previous full-screen presentation.
    func observeDisplay(_ layer: AVPlayerLayer) {
        guard !engine.isTornDown else { return }
        startup.observe(
            layer,
            generation: engine.presentationGeneration,
            on: avPlayer
        ) { [weak self] in self?.checkPlaybackOutput() }
        checkPlaybackOutput()
    }

    func checkPlaybackOutput() {
        startup.checkOutput(for: engine, on: avPlayer)
    }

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
