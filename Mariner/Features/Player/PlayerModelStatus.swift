import AVFoundation
import MarinerKit
import Observation

/// Session-scoped so minimizing and re-expanding a playing title does not
/// restart the loading presentation. Playback position is never frame evidence.
@MainActor
@Observable
final class PlayerStartup {
    private(set) var hasOutput = false
    var pausedByViewer = false
    @ObservationIgnored private weak var videoLayer: AVPlayerLayer?
    @ObservationIgnored private weak var boundPlayer: AVPlayer?
    @ObservationIgnored private var displayObservation: NSKeyValueObservation?
    @ObservationIgnored private var displayToken = 0
    @ObservationIgnored private var boundGeneration: Int?
    @ObservationIgnored private var boundItem: ObjectIdentifier?
    @ObservationIgnored private var layerReadyForGeneration = false
    @ObservationIgnored private var requiresFreshDisplay = false
    /// Item identity of the last observed false-to-true display edge. A bind
    /// that arrives after the edge can accept readiness that belongs to the
    /// current item without accepting queued callbacks from an older one.
    @ObservationIgnored private var freshReadyItem: ObjectIdentifier?
    @ObservationIgnored private var onDisplayChanged: (@MainActor @Sendable () -> Void)?

    func reset() {
        pausedByViewer = false
        resetOutput()
    }

    /// Clears the ready latch and invalidates display evidence plus any queued
    /// layer callback from the previous item.
    func resetOutput() {
        let layerIsReady = videoLayer?.isReadyForDisplay == true
        let hadBoundOutput = boundItem != nil || layerReadyForGeneration || hasOutput
        hasOutput = false
        layerReadyForGeneration = false
        requiresFreshDisplay = layerIsReady && (requiresFreshDisplay || hadBoundOutput)
        freshReadyItem = nil
        boundGeneration = nil
        boundItem = nil
        refreshObservation()
    }

    func detach() {
        displayObservation?.invalidate()
        displayObservation = nil
        displayToken &+= 1
        videoLayer = nil
        boundPlayer = nil
        boundGeneration = nil
        boundItem = nil
        hasOutput = false
        layerReadyForGeneration = false
        requiresFreshDisplay = false
        freshReadyItem = nil
        onDisplayChanged = nil
    }

    /// Binds readiness to the active engine source generation and AVPlayer
    /// item. A replacement clears output until the active layer reports fresh
    /// display readiness for that item, while an already-ready current item
    /// keeps its evidence instead of waiting for a lost false transition.
    func sync(generation: Int, on player: AVPlayer) {
        let itemIdentity = player.currentItem.map(ObjectIdentifier.init)
        let changed = boundGeneration != generation
            || boundItem != itemIdentity
            || boundPlayer !== player
        guard changed else { return }
        let layerWasReady = videoLayer?.isReadyForDisplay == true
        let layerMatchesPlayer = videoLayer?.player === player
        let previousPlayer = boundPlayer
        let previousItem = boundItem
        let freshReadinessForNewItem = freshReadyItem != nil
            && freshReadyItem == itemIdentity
        let staleReadinessForPreviousItem = layerReadyForGeneration
            && previousItem != nil
            && previousItem != itemIdentity
            && previousPlayer === player
            && !freshReadinessForNewItem
        hasOutput = false
        layerReadyForGeneration = false
        requiresFreshDisplay = layerWasReady
            && (requiresFreshDisplay || staleReadinessForPreviousItem)
        boundGeneration = generation
        boundItem = itemIdentity
        boundPlayer = player
        freshReadyItem = nil
        if layerWasReady,
           layerMatchesPlayer,
           itemIdentity != nil,
           !requiresFreshDisplay {
            layerReadyForGeneration = true
        }
        // Keep the layer observation alive across item and generation binds so
        // the replacement's false-to-true transition still reaches the new
        // binding. Reset, detach and layer replacement still invalidate tokens.
        if previousPlayer !== player {
            refreshObservation()
        }
    }

    func observe(_ layer: AVPlayerLayer, changed: @escaping @MainActor @Sendable () -> Void) {
        if let player = boundPlayer ?? layer.player {
            observe(
                layer,
                generation: boundGeneration ?? 0,
                on: player,
                changed: changed
            )
            return
        }
        onDisplayChanged = changed
        videoLayer = layer
        requiresFreshDisplay = false
        layerReadyForGeneration = layer.isReadyForDisplay
        refreshObservation()
    }

    func observe(
        _ layer: AVPlayerLayer,
        generation: Int,
        on player: AVPlayer,
        changed: @escaping @MainActor @Sendable () -> Void
    ) {
        onDisplayChanged = changed
        sync(generation: generation, on: player)
        guard videoLayer !== layer else {
            if displayObservation == nil { refreshObservation() }
            return
        }
        videoLayer = layer
        requiresFreshDisplay = false
        freshReadyItem = nil
        layerReadyForGeneration = layer.player === player && layer.isReadyForDisplay
        refreshObservation()
    }

    func outputIsReady(on player: AVPlayer) -> Bool {
        guard boundPlayer === player,
              boundGeneration != nil,
              let item = player.currentItem,
              let boundItem,
              ObjectIdentifier(item) == boundItem,
              player.timeControlStatus == .playing
        else { return false }
        if player.isExternalPlaybackActive { return true }
        if let layer = videoLayer, layer.player === player, layerReadyForGeneration {
            return true
        }
        // Audio-only items never make an AVPlayerLayer ready. Require
        // positive track evidence; an unknown presentation size is not audio.
        let tracks = item.tracks.filter(\.isEnabled)
        return tracks.contains(where: { $0.assetTrack?.mediaType == .audio })
            && tracks.allSatisfy { $0.assetTrack != nil && $0.assetTrack?.mediaType != .video }
    }

    func update(playing: Bool, buffering: Bool, outputReady: @autoclosure () -> Bool) {
        guard !hasOutput, playing, !buffering, outputReady() else { return }
        hasOutput = true
    }

    private func refreshObservation() {
        displayObservation?.invalidate()
        displayObservation = nil
        displayToken &+= 1
        guard let layer = videoLayer, onDisplayChanged != nil else { return }
        let token = displayToken
        let layerIdentity = ObjectIdentifier(layer)
        displayObservation = layer.observe(
            \.isReadyForDisplay,
            options: [.initial, .old, .new]
        ) { [weak self] observedLayer, change in
            let previousValue = change.oldValue
            let reportedValue = change.newValue
            // Tag the edge with the item that was current when it fired so a
            // delayed callback cannot claim a newer item.
            let eventItem = observedLayer.player?.currentItem.map(ObjectIdentifier.init)
            Task { @MainActor [weak self] in
                self?.receiveDisplay(
                    token: token,
                    layerIdentity: layerIdentity,
                    previousValue: previousValue,
                    reportedValue: reportedValue,
                    eventItem: eventItem
                )
            }
        }
    }

    private func receiveDisplay(
        token: Int,
        layerIdentity: ObjectIdentifier,
        previousValue: Bool?,
        reportedValue: Bool?,
        eventItem: ObjectIdentifier?
    ) {
        guard token == displayToken,
              let layer = videoLayer,
              ObjectIdentifier(layer) == layerIdentity
        else { return }
        let actualReady = layer.isReadyForDisplay
        let observedNotReady = (reportedValue == false && previousValue == true) || !actualReady
        let freshReadyEdge = reportedValue == true && previousValue == false
        if observedNotReady {
            requiresFreshDisplay = false
            layerReadyForGeneration = false
            if !actualReady { freshReadyItem = nil }
        }
        if freshReadyEdge {
            freshReadyItem = eventItem
        }
        if actualReady,
           layer.player === boundPlayer,
           let boundItem,
           let currentItem = layer.player?.currentItem.map(ObjectIdentifier.init),
           currentItem == boundItem {
            if freshReadyEdge, eventItem == boundItem {
                requiresFreshDisplay = false
                layerReadyForGeneration = true
            } else if !requiresFreshDisplay {
                layerReadyForGeneration = true
            }
        }
        onDisplayChanged?()
    }
}

extension PlayerModel {
    var hasStartedPlayback: Bool { startup.hasOutput }

    /// Item readiness permits transport commands, but it does not mean that
    /// autoplay has produced anything a viewer can see or hear.
    var presentationPhase: Phase {
        guard phase == .ready, !hasStartedPlayback, !startup.pausedByViewer,
              !engine.hasReachedEnd, !engine.hasLocalPlaybackHold else { return phase }
        return .loading
    }

    /// The layer can become ready on either side of the playing event.
    /// Re-read the current layer on the main actor, never a queued value
    /// from a replaced item or a previous full-screen presentation.
    func observeDisplay(_ layer: AVPlayerLayer) {
        startup.observe(
            layer,
            generation: engine.presentationGeneration,
            on: avPlayer
        ) { [weak self] in self?.checkPlaybackOutput() }
        checkPlaybackOutput()
    }

    func checkPlaybackOutput() {
        startup.sync(generation: engine.presentationGeneration, on: avPlayer)
        guard phase == .ready else { return }
        startup.update(
            playing: isPlaying,
            buffering: isBuffering,
            outputReady: startup.outputIsReady(on: avPlayer)
        )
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
