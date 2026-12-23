import AVFoundation
import CoreVideo
import Foundation
import MarinerKit
import SwiftUI
import Testing
import UIKit
@testable import Mariner

@MainActor
private enum StartupVideoFixture {
    enum FixtureError: Error {
        case writerStart
        case pixelBuffer
        case append
    }

    static func writePair() async throws -> [URL] {
        [
            try await writeVideo(red: 210, green: 54, blue: 48, seconds: 14),
            try await writeVideo(red: 38, green: 92, blue: 202, seconds: 14),
        ]
    }

    static func writeVideo(
        red: UInt8,
        green: UInt8,
        blue: UInt8,
        seconds: Double
    ) async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        let width = 160
        let height = 90
        let framesPerSecond: Int32 = 6
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 220_000,
                    AVVideoMaxKeyFrameIntervalKey: 6,
                ],
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        guard writer.canAdd(input) else { throw FixtureError.writerStart }
        writer.add(input)
        guard writer.startWriting() else { throw FixtureError.writerStart }
        writer.startSession(atSourceTime: .zero)
        let frameCount = max(1, Int(seconds * Double(framesPerSecond)))
        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(1))
            }
            var buffer: CVPixelBuffer?
            let attributes = [
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            ] as CFDictionary
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attributes,
                &buffer
            )
            guard status == kCVReturnSuccess, let buffer else {
                throw FixtureError.pixelBuffer
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                for row in 0..<height {
                    let line = bytes + row * bytesPerRow
                    for column in 0..<width {
                        let pixel = line + column * 4
                        pixel[0] = blue
                        pixel[1] = green
                        pixel[2] = red
                        pixel[3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let time = CMTime(value: CMTimeValue(frame), timescale: framesPerSecond)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw FixtureError.append
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw FixtureError.append }
        return url
    }
}

private final class StartupFenceStubPlayer: AVPlayer {
    nonisolated(unsafe) var stubItem: AVPlayerItem?
    nonisolated(unsafe) var stubTimeControl: AVPlayer.TimeControlStatus = .playing
    nonisolated(unsafe) var stubExternal = false

    override var currentItem: AVPlayerItem? { stubItem }
    override var timeControlStatus: AVPlayer.TimeControlStatus { stubTimeControl }
    override var isExternalPlaybackActive: Bool { stubExternal }
}

@MainActor
private final class StartupFenceStubLayer: AVPlayerLayer {
    nonisolated(unsafe) private var stubReady = false

    override var isReadyForDisplay: Bool { stubReady }

    override func value(forKey key: String) -> Any? {
        if key == "readyForDisplay" { return stubReady }
        return super.value(forKey: key)
    }

    func setStubReady(_ value: Bool) {
        willChangeValue(forKey: "readyForDisplay")
        stubReady = value
        didChangeValue(forKey: "readyForDisplay")
    }
}

@MainActor
private final class StartupFencePlaybackPlayer: PlaybackPlayer {
    let avPlayer = AVPlayer()
    var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    var isExternalPlaybackAllowed = true
    var actualPlaybackEnabled = true
    var installedURLs: [URL] = []
    var playCalls = 0

    var currentTimeSeconds: Double {
        let seconds = avPlayer.currentTime().seconds
        return seconds.isFinite ? seconds : 0
    }

    var itemDurationSeconds: Double {
        guard let seconds = avPlayer.currentItem?.duration.seconds, seconds.isFinite else {
            return 0
        }
        return seconds
    }

    var hasItem: Bool { avPlayer.currentItem != nil }

    func install(url: URL, headers: [String: String]) {
        let asset = PlaybackAssetFactory.makeAsset(url: url, headers: headers)
        avPlayer.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        installedURLs.append(url)
    }

    func clearItem() {
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
    }

    func play() {
        playCalls += 1
        guard actualPlaybackEnabled else { return }
        avPlayer.play()
    }

    func pause() {
        avPlayer.pause()
    }

    func seek(toSeconds seconds: Double) async {
        await avPlayer.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
    }

    func seekNow(toSeconds seconds: Double) {
        avPlayer.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
    }

    func setVolume(_ volume: Float) {
        avPlayer.volume = volume
    }

    func assetDurationSeconds(for url: URL) async -> Double? { nil }
}

@MainActor
private final class StartupFenceService: PlaybackService {
    var streamURLResult: URL?
    var resolvedURLs: [URL] = []
    var startCalls: [(itemId: String, startSeconds: Double, clientSessionId: String, subtitleTrackId: String?)] = []
    var endCalls: [String] = []
    private var resolvedIndex = 0

    func streamURL(itemId: String) -> URL? { streamURLResult }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        try await startHlsSession(
            itemId: itemId,
            startSeconds: startSeconds,
            clientSessionId: clientSessionId,
            subtitleTrackId: nil
        )
    }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String,
        subtitleTrackId: String?
    ) async throws -> HlsSession {
        startCalls.append((itemId, startSeconds, clientSessionId, subtitleTrackId))
        return HlsSession(
            sessionId: "fence-hls-\(startCalls.count)",
            masterPlaylistUrl: "/api/v1/hls/fence-hls-\(startCalls.count)/master.m3u8",
            activeTiers: [],
            durationSeconds: 600,
            startSeconds: startSeconds
        )
    }

    func waitForPlaylist(path: String) async throws {}

    func resolvedURL(forPath path: String) -> URL? {
        guard !resolvedURLs.isEmpty else { return nil }
        let index = min(resolvedIndex, resolvedURLs.count - 1)
        resolvedIndex += 1
        return resolvedURLs[index]
    }

    func mediaRequestHeaders() -> [String: String] { [:] }

    func endHlsSession(sessionId: String, clientSessionId: String) async throws {
        endCalls.append(sessionId)
    }

    func savePlaybackState(itemId: String, position: Double, duration: Double) async throws {}
}

@Suite("Player startup output fence", .serialized)
@MainActor
struct PlayerStartupFenceTests {
    private enum RealReplacementPath: String, CaseIterable {
        case hlsRestart
        case replay
        case burnIn
        case retry
        case fallback
        case nextUp
    }

    private func seededHLSModel(startSeconds: Double = 60) async throws -> (
        model: PlayerModel,
        player: MiniPlayerFakePlayer,
        service: MiniPlayerFakeService
    ) {
        let player = MiniPlayerFakePlayer()
        let service = MiniPlayerFakeService()
        service.hlsSession = HlsSession(
            sessionId: "seed-hls",
            masterPlaylistUrl: "/api/v1/hls/seed-hls/master.m3u8",
            activeTiers: [],
            durationSeconds: 600,
            startSeconds: startSeconds
        )
        let model = PlayerModel(player: player, serviceOverride: service)
        model.engine.configure(service: service)
        await model.engine.prepareForLoad(itemId: "m1")
        try await model.engine.startHls(
            itemId: "m1",
            resume: startSeconds,
            knownDuration: 600,
            volume: nil
        )
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        model.startup.update(
            playing: model.isPlaying,
            buffering: model.isBuffering,
            outputReady: true
        )
        try #require(model.hasStartedPlayback)
        try #require(model.presentationPhase == .ready)
        return (model, player, service)
    }

    private func expectReplacementWaitsForFreshOutput(
        _ model: PlayerModel,
        path: String
    ) async {
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        #expect(model.phase == .ready, "\(path): replacement phase")
        #expect(!model.hasStartedPlayback, "\(path): old output must not carry over")
        #expect(model.presentationPhase == .loading, "\(path): loading gate before first frame")
    }

    @Test("HLS restart, replay, burn-in, retry and fallback reset the first-frame gate")
    func replacementPathsResetTheFirstFrameGate() async throws {
        do {
            let (model, player, _) = try await seededHLSModel()
            defer { model.tearDown() }
            await model.seek(to: 10)
            let installed = await MiniPlayerTestSupport.waitUntil {
                player.installed.count == 2 && model.engine.phase == .loading
            }
            try #require(installed)
            await expectReplacementWaitsForFreshOutput(model, path: "hls-restart")
            model.startup.update(playing: true, buffering: false, outputReady: true)
            #expect(model.presentationPhase == .ready)
        }

        do {
            let (model, _, _) = try await seededHLSModel()
            defer { model.tearDown() }
            let outcome = await model.engine.switchBurnSubtitle(to: "burn-1")
            #expect(outcome == .applied)
            await expectReplacementWaitsForFreshOutput(model, path: "burn-in")
        }

        do {
            let (model, player, service) = try await seededHLSModel()
            defer { model.tearDown() }
            await model.engine.handle(.reachedEnd)
            #expect(model.engine.hasReachedEnd)
            model.setPlaying(true)
            let installed = await MiniPlayerTestSupport.waitUntil {
                service.startCalls.count == 2
                    && player.installed.count == 2
                    && model.engine.phase == .loading
            }
            try #require(installed)
            await expectReplacementWaitsForFreshOutput(model, path: "replay")
        }

        do {
            let (model, player, _) = try await seededHLSModel()
            defer { model.tearDown() }
            await model.engine.handle(.playbackFailed(message: nil))
            try await model.engine.retryWithFreshHLS()
            let installed = await MiniPlayerTestSupport.waitUntil {
                player.installed.count == 2
            }
            try #require(installed)
            await expectReplacementWaitsForFreshOutput(model, path: "retry")
        }

        do {
            let player = MiniPlayerFakePlayer()
            let service = MiniPlayerFakeService()
            service.streamURLResult = URL(string: "http://mariner.test:7797/movie.mp4")
            service.hlsSession = HlsSession(
                sessionId: "fallback-hls",
                masterPlaylistUrl: "/api/v1/hls/fallback-hls/master.m3u8",
                activeTiers: [],
                durationSeconds: 600,
                startSeconds: 0
            )
            let model = PlayerModel(player: player, serviceOverride: service)
            defer { model.tearDown() }
            model.engine.configure(service: service)
            await model.engine.prepareForLoad(itemId: "m1")
            try await model.engine.startDirect(
                itemId: "m1",
                resume: 0,
                knownDuration: 600,
                volume: nil
            )
            await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
            await model.engine.handle(.timeControl(.playing))
            model.startup.update(
                playing: model.isPlaying,
                buffering: model.isBuffering,
                outputReady: true
            )
            try #require(model.hasStartedPlayback)
            await model.engine.handle(.playbackFailed(message: nil))
            let installed = await MiniPlayerTestSupport.waitUntil {
                model.engine.sourceKind == .hls
                    && player.installed.count == 2
                    && service.startCalls.count == 1
            }
            try #require(installed)
            await expectReplacementWaitsForFreshOutput(model, path: "fallback")
        }
    }

    @Test("Intentional pause stays actionable across replacement and resume waits for output")
    func intentionalPauseAcrossReplacement() async throws {
        let (model, player, _) = try await seededHLSModel()
        defer { model.tearDown() }
        model.setPlaying(false)
        await model.engine.handle(.timeControl(.paused))
        #expect(model.presentationPhase == .ready)
        let playCalls = player.playCalls
        let outcome = await model.engine.switchBurnSubtitle(to: "burn-paused")
        #expect(outcome == .applied)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.presentationPhase == .ready)
        #expect(player.playCalls == playCalls)
        model.setPlaying(true)
        #expect(model.presentationPhase == .loading)
        await model.engine.handle(.timeControl(.playing))
        #expect(model.presentationPhase == .loading)
    }

    private func stubItemModel() -> (
        model: PlayerModel,
        enginePlayer: MiniPlayerFakePlayer,
        stubPlayer: StartupFenceStubPlayer,
        layer: StartupFenceStubLayer
    ) {
        let enginePlayer = MiniPlayerFakePlayer()
        let stubPlayer = StartupFenceStubPlayer()
        stubPlayer.stubItem = AVPlayerItem(
            asset: AVURLAsset(url: URL(fileURLWithPath: "/fixture.mp4"))
        )
        let layer = StartupFenceStubLayer()
        layer.player = stubPlayer
        let model = PlayerModel(player: enginePlayer, avPlayer: stubPlayer)
        return (model, enginePlayer, stubPlayer, layer)
    }

    private func startFixtureHLS(_ model: PlayerModel, itemId: String) async throws {
        let service = MiniPlayerFakeService()
        service.hlsSession = HlsSession(
            sessionId: "fixture-\(itemId)",
            masterPlaylistUrl: "/api/v1/hls/fixture-\(itemId)/master.m3u8",
            activeTiers: [],
            durationSeconds: 600,
            startSeconds: 0
        )
        await model.engine.prepareForLoad(itemId: itemId)
        model.engine.configure(service: service)
        try await model.engine.startHls(
            itemId: itemId,
            resume: 0,
            knownDuration: 600,
            volume: nil
        )
    }

    private func makeReadyStubModel() async throws -> (
        model: PlayerModel,
        enginePlayer: MiniPlayerFakePlayer,
        stubPlayer: StartupFenceStubPlayer,
        layer: StartupFenceStubLayer
    ) {
        let fixture = stubItemModel()
        fixture.model.observeDisplay(fixture.layer)
        try await startFixtureHLS(fixture.model, itemId: "stub-item")
        await fixture.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await fixture.model.engine.handle(.timeControl(.playing))
        return fixture
    }

    @Test("Stale queued KVO callbacks and old layer values cannot latch the gate")
    func staleCallbacksCannotLatchReady() async throws {
        let fixture = try await makeReadyStubModel()
        defer { fixture.model.tearDown() }
        let model = fixture.model
        #expect(model.phase == .ready)
        #expect(model.isPlaying)
        #expect(!model.hasStartedPlayback)

        fixture.layer.setStubReady(true)
        let initial = await MiniPlayerTestSupport.waitUntil {
            model.hasStartedPlayback
        }
        try #require(initial)
        #expect(model.presentationPhase == .ready)

        fixture.layer.setStubReady(true)
        model.startup.resetOutput()
        try await Task.sleep(for: .milliseconds(30))
        model.checkPlaybackOutput()
        #expect(!model.hasStartedPlayback, "stale callback must not latch after reset")
        #expect(model.presentationPhase == .loading)

        fixture.layer.setStubReady(false)
        try await Task.sleep(for: .milliseconds(30))
        fixture.layer.setStubReady(true)
        let recovered = await MiniPlayerTestSupport.waitUntil {
            model.hasStartedPlayback
        }
        #expect(recovered, "fresh false then true must recover output")
        #expect(model.presentationPhase == .ready)
    }

    @Test("Later rebuffer and exported AirPlay output keep the gate semantics")
    func rebufferAndAirPlay() async throws {
        let fixture = try await makeReadyStubModel()
        defer { fixture.model.tearDown() }
        let model = fixture.model
        fixture.layer.setStubReady(true)
        let started = await MiniPlayerTestSupport.waitUntil {
            model.hasStartedPlayback
        }
        try #require(started)
        await model.engine.handle(.timeControl(.waitingToPlay))
        #expect(model.isBuffering)
        #expect(model.presentationPhase == .ready)
        fixture.layer.setStubReady(false)
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.hasStartedPlayback)
        #expect(model.presentationPhase == .ready)
        await model.engine.handle(.timeControl(.playing))
        #expect(model.presentationPhase == .ready)

        let enginePlayer = MiniPlayerFakePlayer()
        let stubPlayer = StartupFenceStubPlayer()
        stubPlayer.stubItem = AVPlayerItem(
            asset: AVURLAsset(url: URL(fileURLWithPath: "/fixture.mp4"))
        )
        stubPlayer.stubExternal = true
        let externalModel = PlayerModel(
            player: enginePlayer,
            avPlayer: stubPlayer
        )
        defer { externalModel.tearDown() }
        try await startFixtureHLS(externalModel, itemId: "airplay-item")
        await externalModel.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await externalModel.engine.handle(.timeControl(.playing))
        #expect(externalModel.hasStartedPlayback)
        #expect(externalModel.presentationPhase == .ready)
    }

    @Test("A new layer after minimize restores readiness without regressing a playing item")
    func newLayerAfterMinimize() async throws {
        let fixture = try await makeReadyStubModel()
        defer { fixture.model.tearDown() }
        let model = fixture.model
        let firstLayer = fixture.layer
        firstLayer.setStubReady(true)
        let started = await MiniPlayerTestSupport.waitUntil {
            model.hasStartedPlayback
        }
        try #require(started)

        let secondLayer = StartupFenceStubLayer()
        secondLayer.player = fixture.stubPlayer
        model.observeDisplay(secondLayer)
        #expect(model.hasStartedPlayback)
        #expect(model.presentationPhase == .ready)
        secondLayer.setStubReady(true)
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.presentationPhase == .ready)

        let beforeFrame = stubItemModel()
        defer { beforeFrame.model.tearDown() }
        beforeFrame.model.observeDisplay(beforeFrame.layer)
        try await startFixtureHLS(beforeFrame.model, itemId: "minimized")
        await beforeFrame.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await beforeFrame.model.engine.handle(.timeControl(.playing))
        #expect(!beforeFrame.model.hasStartedPlayback)
        #expect(beforeFrame.model.presentationPhase == .loading)
        let expandedLayer = StartupFenceStubLayer()
        expandedLayer.player = beforeFrame.stubPlayer
        expandedLayer.setStubReady(true)
        beforeFrame.model.observeDisplay(expandedLayer)
        #expect(beforeFrame.model.hasStartedPlayback)
        #expect(beforeFrame.model.presentationPhase == .ready)
    }

    @Test("A late bind to an already-ready current layer latches startup output")
    func lateBindReadyLayer() async throws {
        let fixture = stubItemModel()
        defer { fixture.model.tearDown() }
        let model = fixture.model
        model.observeDisplay(fixture.layer)
        fixture.layer.setStubReady(true)
        try await Task.sleep(for: .milliseconds(50))
        try await startFixtureHLS(model, itemId: "late-bind")
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        #expect(model.phase == .ready)
        #expect(model.hasStartedPlayback)
        #expect(model.presentationPhase == .ready)
    }

    @Test("A ready layer reported before the first item bind latches after sync")
    func readyBeforeFirstBind() async throws {
        let enginePlayer = MiniPlayerFakePlayer()
        let stubPlayer = StartupFenceStubPlayer()
        let layer = StartupFenceStubLayer()
        layer.player = stubPlayer
        let model = PlayerModel(player: enginePlayer, avPlayer: stubPlayer)
        defer { model.tearDown() }
        model.observeDisplay(layer)
        let service = MiniPlayerFakeService()
        service.hlsSession = HlsSession(
            sessionId: "first-bind",
            masterPlaylistUrl: "/api/v1/hls/first-bind/master.m3u8",
            activeTiers: [],
            durationSeconds: 600,
            startSeconds: 0
        )
        await model.engine.prepareForLoad(itemId: "first-bind")
        model.engine.configure(service: service)
        try await model.engine.startHls(
            itemId: "first-bind",
            resume: 0,
            knownDuration: 600,
            volume: nil
        )
        stubPlayer.stubItem = AVPlayerItem(
            asset: AVURLAsset(url: URL(fileURLWithPath: "/fixture.mp4"))
        )
        layer.setStubReady(true)
        try await Task.sleep(for: .milliseconds(50))
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        #expect(model.phase == .ready)
        #expect(model.hasStartedPlayback)
        #expect(model.presentationPhase == .ready)
    }

    @Test("Replacing the item rejects prior layer readiness until a fresh display edge")
    func stalePriorItemReadinessFenced() async throws {
        let fixture = stubItemModel()
        defer { fixture.model.tearDown() }
        let model = fixture.model
        model.observeDisplay(fixture.layer)
        fixture.layer.setStubReady(true)
        try await startFixtureHLS(model, itemId: "item-a")
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        let initial = await MiniPlayerTestSupport.waitUntil {
            model.hasStartedPlayback
        }
        try #require(initial)

        fixture.stubPlayer.stubItem = AVPlayerItem(
            asset: AVURLAsset(url: URL(fileURLWithPath: "/replacement.mp4"))
        )
        try await startFixtureHLS(model, itemId: "item-b")
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        #expect(model.phase == .ready)
        #expect(!model.hasStartedPlayback, "old item readiness must not carry over")
        #expect(model.presentationPhase == .loading)

        fixture.layer.setStubReady(false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!model.hasStartedPlayback)
        fixture.layer.setStubReady(true)
        let recovered = await MiniPlayerTestSupport.waitUntil {
            model.hasStartedPlayback
        }
        #expect(recovered)
        #expect(model.presentationPhase == .ready)
    }

    @Test("Reset output without prior bound output accepts a current already-ready layer")
    func resetOutputUnboundReadyLayer() async throws {
        let enginePlayer = MiniPlayerFakePlayer()
        let stubPlayer = StartupFenceStubPlayer()
        let layer = StartupFenceStubLayer()
        layer.player = stubPlayer
        let model = PlayerModel(player: enginePlayer, avPlayer: stubPlayer)
        defer { model.tearDown() }
        model.observeDisplay(layer)
        layer.setStubReady(true)
        try await Task.sleep(for: .milliseconds(50))
        model.startup.resetOutput()
        stubPlayer.stubItem = AVPlayerItem(
            asset: AVURLAsset(url: URL(fileURLWithPath: "/unbound.mp4"))
        )
        try await startFixtureHLS(model, itemId: "unbound")
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        #expect(model.phase == .ready)
        #expect(model.hasStartedPlayback)
        #expect(model.presentationPhase == .ready)
    }

    @Test("Paused out-of-window HLS replacement stays actionable and recovers on Play")
    func pausedOutOfWindowReplacementRecoversOnPlay() async throws {
        let enginePlayer = MiniPlayerFakePlayer()
        let stubPlayer = StartupFenceStubPlayer()
        stubPlayer.stubItem = AVPlayerItem(
            asset: AVURLAsset(url: URL(fileURLWithPath: "/paused-a.mp4"))
        )
        let layer = StartupFenceStubLayer()
        layer.player = stubPlayer
        let service = MiniPlayerFakeService()
        service.hlsSession = HlsSession(
            sessionId: "paused-hls",
            masterPlaylistUrl: "/api/v1/hls/paused-hls/master.m3u8",
            activeTiers: [],
            durationSeconds: 600,
            startSeconds: 60
        )
        let model = PlayerModel(
            player: enginePlayer,
            serviceOverride: service,
            avPlayer: stubPlayer
        )
        defer { model.tearDown() }
        model.engine.configure(service: service)
        model.observeDisplay(layer)
        await model.engine.prepareForLoad(itemId: "paused-item")
        try await model.engine.startHls(
            itemId: "paused-item",
            resume: 60,
            knownDuration: 600,
            volume: nil
        )
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        layer.setStubReady(true)
        let initial = await MiniPlayerTestSupport.waitUntil {
            model.hasStartedPlayback
        }
        try #require(initial)

        model.setPlaying(false)
        await model.engine.handle(.timeControl(.paused))
        #expect(model.presentationPhase == .ready)
        let playCallsAfterPause = enginePlayer.playCalls
        await model.seek(to: 10)
        let restarted = await MiniPlayerTestSupport.waitUntil {
            enginePlayer.installed.count == 2 && model.engine.phase == .loading
        }
        try #require(restarted)
        #expect(service.startCalls.count == 2)

        layer.setStubReady(false)
        try await Task.sleep(for: .milliseconds(30))
        stubPlayer.stubItem = AVPlayerItem(
            asset: AVURLAsset(url: URL(fileURLWithPath: "/paused-b.mp4"))
        )
        layer.setStubReady(true)
        try await Task.sleep(for: .milliseconds(30))
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.phase == .ready)
        #expect(model.presentationPhase == .ready, "paused replacement keeps controls")
        #expect(enginePlayer.playCalls == playCallsAfterPause)
        #expect(!model.hasStartedPlayback)

        model.setPlaying(true)
        await model.engine.handle(.timeControl(.playing))
        #expect(model.isPlaying)
        #expect(model.hasStartedPlayback)
        #expect(model.presentationPhase == .ready)
        #expect(enginePlayer.playCalls == playCallsAfterPause + 1)
    }

    @Test("Zero-anchor HLS replay keeps output on the same reader")
    func zeroAnchorReplayKeepsOutput() async throws {
        let (model, player, service) = try await seededHLSModel(startSeconds: 0)
        defer { model.tearDown() }
        let generation = model.engine.presentationGeneration
        await model.engine.handle(.reachedEnd)
        #expect(model.engine.hasReachedEnd)
        #expect(model.presentationPhase == .ready)
        let playCalls = player.playCalls
        model.setPlaying(true)
        #expect(model.position == 0)
        #expect(player.seekNowCalls == [0])
        #expect(player.playCalls == playCalls + 1)
        #expect(service.startCalls.count == 1)
        #expect(model.engine.presentationGeneration == generation)
        #expect(model.hasStartedPlayback)
        #expect(model.presentationPhase == .ready)
        await model.engine.handle(.timeControl(.playing))
        #expect(model.presentationPhase == .ready)
    }

    @Test("Minimized startup does not present an enabled accent play control before output")
    func minimizedStartupMatchesPresentationPhase() async throws {
        let model = PlayerModel(player: MiniPlayerFakePlayer())
        defer { model.tearDown() }
        let item = MediaItem(
            id: "mini-startup",
            libraryId: "downloads",
            title: "Harbor Lights",
            favorited: false
        )
        await model.loadOffline(
            item: item,
            localURL: URL(fileURLWithPath: "/fixture.mp4")
        )
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.phase == .ready)
        #expect(model.presentationPhase == .loading)
        let view = MiniPlayerView(model: model, onExpand: {}, onClose: {})
            .frame(width: 342, height: 110)
            .background(MarinerPalette.background)
        let snapshot = try await HostedRenderHarness.render(
            view,
            locale: .en,
            width: 342,
            height: 110
        )
        let accentPixels = snapshot.pixelCount { red, green, blue in
            red < 90 && green > 130 && blue > 110 && Int(green) > Int(red) + 50
        }
        #expect(
            accentPixels < 80,
            "accent pixels \(accentPixels): minimized startup must not show an enabled Play button"
        )
    }

    @Test("Real video layer reset fences stale readiness and recovers on replacement")
    func realLayerResetFencesStaleReadiness() async throws {
        let urls = try await StartupVideoFixture.writePair()
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        let model = PlayerModel()
        defer { model.tearDown() }
        let host = HostedRenderHost(
            root: PlayerSurfaceView(player: model.avPlayer) { layer in
                model.observeDisplay(layer)
            }
            .frame(width: 160, height: 90),
            size: CGSize(width: 160, height: 90)
        )
        defer { host.tearDown() }
        await model.loadOffline(
            item: MediaItem(
                id: "video-a",
                libraryId: "downloads",
                title: "Video A",
                favorited: false
            ),
            localURL: urls[0]
        )
        let started = await MiniPlayerTestSupport.waitUntil(timeout: .seconds(10)) {
            model.hasStartedPlayback
        }
        try #require(started, "first real video should produce output")
        #expect(model.presentationPhase == .ready)

        model.startup.resetOutput()
        model.checkPlaybackOutput()
        #expect(!model.hasStartedPlayback)
        #expect(model.presentationPhase == .loading)

        await model.loadOffline(
            item: MediaItem(
                id: "video-b",
                libraryId: "downloads",
                title: "Video B",
                favorited: false
            ),
            localURL: urls[1]
        )
        #expect(!model.hasStartedPlayback)
        let restarted = await MiniPlayerTestSupport.waitUntil(timeout: .seconds(10)) {
            model.hasStartedPlayback
        }
        #expect(restarted, "replacement real video should produce fresh output")
        #expect(model.presentationPhase == .ready)
    }

    @Test("Real video and layer replacement paths wait for the new item output")
    func realReplacementPathsWaitForFreshOutput() async throws {
        let urls = try await StartupVideoFixture.writePair()
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        for path in RealReplacementPath.allCases {
            let player = StartupFencePlaybackPlayer()
            let service = StartupFenceService()
            let model = PlayerModel(
                player: player,
                serviceOverride: service,
                avPlayer: player.avPlayer
            )
            model.engine.configure(service: service)
            let host = HostedRenderHost(
                root: PlayerSurfaceView(player: player.avPlayer) { layer in
                    model.observeDisplay(layer)
                }
                .frame(width: 160, height: 90),
                size: CGSize(width: 160, height: 90)
            )
            defer {
                host.tearDown()
                model.tearDown()
            }

            if path == .fallback {
                service.streamURLResult = urls[0]
                service.resolvedURLs = [urls[1]]
                await model.engine.prepareForLoad(itemId: "direct-item")
                try await model.engine.startDirect(
                    itemId: "direct-item",
                    resume: 0,
                    knownDuration: 14,
                    volume: nil
                )
            } else {
                service.resolvedURLs = [urls[0], urls[1]]
                await model.engine.prepareForLoad(itemId: "hls-item")
                try await model.engine.startHls(
                    itemId: "hls-item",
                    resume: 60,
                    knownDuration: 600,
                    volume: nil
                )
            }
            await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
            await model.engine.handle(.timeControl(.playing))
            let initialOutput = await waitForActualOutput(model: model, player: player)
            try #require(initialOutput, "\(path.rawValue): initial output")
            #expect(model.presentationPhase == .ready, "\(path.rawValue): initial ready")

            player.actualPlaybackEnabled = false
            switch path {
            case .hlsRestart:
                await model.seek(to: 10)
            case .burnIn:
                let outcome = await model.engine.switchBurnSubtitle(to: "burn-real")
                #expect(outcome == .applied, "\(path.rawValue): burn switch")
            case .replay:
                await model.engine.handle(.reachedEnd)
                model.setPlaying(true)
                let installed = await MiniPlayerTestSupport.waitUntil(timeout: .seconds(5)) {
                    service.startCalls.count == 2
                        && player.installedURLs.count == 2
                        && model.engine.phase == .loading
                }
                #expect(installed, "\(path.rawValue): replay installed")
            case .retry:
                await model.engine.handle(.playbackFailed(message: nil))
                try await model.engine.retryWithFreshHLS()
            case .fallback:
                await model.engine.handle(.playbackFailed(message: nil))
                let installed = await MiniPlayerTestSupport.waitUntil(timeout: .seconds(5)) {
                    model.engine.sourceKind == .hls
                        && player.installedURLs.count == 2
                        && model.engine.phase == .loading
                }
                #expect(installed, "\(path.rawValue): fallback installed")
            case .nextUp:
                await model.loadOffline(
                    item: MediaItem(
                        id: "next-item",
                        libraryId: "downloads",
                        title: "Video B",
                        favorited: false
                    ),
                    localURL: urls[1]
                )
            }

            await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
            await model.engine.handle(.timeControl(.playing))
            #expect(model.phase == .ready, "\(path.rawValue): replacement phase")
            #expect(!model.hasStartedPlayback, "\(path.rawValue): stale output latch")
            #expect(
                model.presentationPhase == .loading,
                "\(path.rawValue): gate before replacement first frame"
            )

            player.actualPlaybackEnabled = true
            player.play()
            let playing = await MiniPlayerTestSupport.waitUntil(timeout: .seconds(5)) {
                player.avPlayer.timeControlStatus == .playing
            }
            #expect(playing, "\(path.rawValue): actual replacement playback")
            await model.engine.handle(.timeControl(.playing))
            let output = await MiniPlayerTestSupport.waitUntil(timeout: .seconds(8)) {
                model.hasStartedPlayback
            }
            #expect(output, "\(path.rawValue): fresh replacement output")
            #expect(model.presentationPhase == .ready, "\(path.rawValue): ready after output")
        }
    }

    private func waitForActualOutput(
        model: PlayerModel,
        player: StartupFencePlaybackPlayer
    ) async -> Bool {
        let playing = await MiniPlayerTestSupport.waitUntil(timeout: .seconds(5)) {
            player.avPlayer.timeControlStatus == .playing
        }
        guard playing else { return false }
        await model.engine.handle(.timeControl(.playing))
        return await MiniPlayerTestSupport.waitUntil(timeout: .seconds(8)) {
            model.hasStartedPlayback
        }
    }
}
