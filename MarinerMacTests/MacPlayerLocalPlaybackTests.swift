import AVFoundation
import AppKit
import Foundation
import MarinerKit
import MediaPlayer
import SwiftUI
import Testing
@testable import MarinerMac

private final class MacPlayerFirstResponder: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@Suite("Mac player models, inputs and system adapter", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacPlayerSystemAndInputTests {
    @Test("Now Playing metadata reports speed, pause rate and defaults")
    func nowPlayingMetadata() {
        let playing = MacPlayerSystemIntegration.nowPlayingInfo(
            title: "Film",
            subtitle: "S1 E1",
            position: 30,
            duration: 600,
            isPlaying: true,
            playbackRate: 1.5
        )
        #expect(playing[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.5)
        #expect(playing[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.5)
        #expect(playing[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 30)
        #expect(playing[MPMediaItemPropertyPlaybackDuration] as? Double == 600)
        #expect(playing[MPMediaItemPropertyTitle] as? String == "Film")
        #expect(playing[MPMediaItemPropertyArtist] as? String == "S1 E1")

        let paused = MacPlayerSystemIntegration.nowPlayingInfo(
            title: "Film",
            subtitle: nil,
            position: 30,
            duration: 600,
            isPlaying: false,
            playbackRate: 1.5
        )
        #expect(paused[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        #expect(paused[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.5)
        #expect(paused[MPMediaItemPropertyArtist] == nil)

        let invalid = MacPlayerSystemIntegration.nowPlayingInfo(
            title: nil,
            subtitle: nil,
            position: 0,
            duration: 0,
            isPlaying: true,
            playbackRate: 0
        )
        #expect(invalid[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
        #expect(invalid[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1)
        #expect(invalid[MPMediaItemPropertyPlaybackDuration] == nil)
    }

    @Test("keyboard mapping covers transport shortcuts and leaves modified keys to AppKit")
    func keyboardMapping() {
        func action(_ code: UInt16, _ characters: String?, _ flags: NSEvent.ModifierFlags = []) -> MacPlayerShortcut? {
            MacPlayerKeyboardMap.action(keyCode: code, characters: characters, modifiers: flags)
        }
        #expect(action(53, "\u{1b}") == .close)
        #expect(action(49, " ") == .togglePlayback)
        #expect(action(40, "k") == .togglePlayback)
        #expect(action(40, "K", [.shift]) == .togglePlayback)
        #expect(action(3, "f") == .toggleFullScreen)
        #expect(action(3, "F", [.shift]) == .toggleFullScreen)
        #expect(action(123, nil) == .seekBackward(seconds: 10))
        #expect(action(124, nil) == .seekForward(seconds: 10))
        #expect(action(126, nil) == .volumeUp)
        #expect(action(125, nil) == .volumeDown)
        #expect(MacPlayerKeyboardMap.seekStepSeconds == 10)
        #expect(MacPlayerKeyboardMap.volumeStepPercent == 5)
        #expect(action(49, " ", [.command]) == nil)
        #expect(action(3, "f", [.control, .command]) == nil)
        #expect(action(40, "k", [.option]) == nil)
        #expect(action(0, "a") == nil)
    }

    @Test("environment keys default to nil and route presentations stay distinct")
    func environmentAndRoute() throws {
        let defaults = EnvironmentValues()
        #expect(defaults.macPlay == nil)
        #expect(defaults.macPlayOffline == nil)

        let item = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            favorited: false
        )
        let route = MacPlayerRoute()
        #expect(route.presentation == nil)
        route.play(item)
        let online = try #require(route.presentation)
        #expect(online.request == .online(item))
        #expect(online.windowController.window == nil)
        let onlineID = online.id

        route.dismiss()
        #expect(route.presentation == nil)
        route.playOffline(itemId: "m1", downloadID: "d1")
        let offline = try #require(route.presentation)
        #expect(offline.request == .offline(itemId: "m1", downloadID: "d1"))
        #expect(offline.id != onlineID)

        route.reset()
        #expect(route.presentation == nil)
        route.play(item)
        let secondOnline = try #require(route.presentation)
        #expect(secondOnline.id != onlineID)
        #expect(secondOnline.id != offline.id)
    }

    @Test("surface layer adapter keeps one AVPlayerLayer across player and size changes")
    func surfaceLayerAdapter() throws {
        let player = AVPlayer()
        let replacement = AVPlayer()
        let view = MacPlayerSurfaceNSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        let layer = try #require(view.playerLayer)
        #expect(layer.videoGravity == .resizeAspect)
        view.setPlayer(player)
        #expect(layer.player === player)
        view.frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
        view.layoutSubtreeIfNeeded()
        view.setPlayer(player)
        #expect(view.playerLayer === layer)
        #expect(layer.player === player)
        view.setPlayer(replacement)
        #expect(layer.player === replacement)
        #expect(view.playerLayer === layer)
    }

    @Test("window controller restores focus and reports window dismissal")
    func windowControllerFocusAndClose() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 320, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        let initial = MacPlayerFirstResponder(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let other = MacPlayerFirstResponder(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
        container.addSubview(initial)
        container.addSubview(other)
        window.contentView = container
        window.orderFrontRegardless()
        #expect(window.makeFirstResponder(initial))
        #expect(window.firstResponder === initial)

        let controller = MacPlayerWindowController()
        controller.attach(window: window)
        #expect(window.makeFirstResponder(other))
        #expect(window.firstResponder === other)
        controller.finish()
        #expect(window.firstResponder === initial)
        controller.finish()

        let closingController = MacPlayerWindowController()
        closingController.attach(window: window)
        closingController.attach(window: window)
        var closeCount = 0
        closingController.setWindowCloseHandler {
            closeCount += 1
        }
        window.close()
        try await macPlayerWait("window close notification") {
            closeCount == 1
        }
        #expect(closeCount == 1)
        closingController.finish()
        #expect(closeCount == 1)
    }

    @Test("next-up offer renders in English, Arabic RTL and accessibility text")
    func nextUpOfferRendering() throws {
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.player.test:7797"))
        )
        let item = MediaItem(
            id: "e2",
            libraryId: "shows",
            title: "Episode 2",
            episodeNumber: 2,
            seasonNumber: 1,
            showTitle: "Harbor Lights",
            runtime: 45,
            favorited: false
        )
        let offer = NextUpOffer(item: item, preferences: PlaybackPreferences())

        func render(_ locale: AppLocale, _ size: DynamicTypeSize) throws -> CGImage {
            let view = MacPlayerNextUpView(
                offer: offer,
                client: client,
                onAutoplay: { _ in },
                onPlay: {},
                onDismiss: {},
                onClose: {}
            )
            .environment(\.locale, Locale(identifier: locale.rawValue))
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, size)
            .marinerThemeContext(.marinerDark)
            .frame(width: 420)
            .background(MarinerPalette.background)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            return try #require(renderer.cgImage)
        }

        let english = try render(.en, .large)
        let arabic = try render(.ar, .large)
        let accessible = try render(.en, .accessibility3)
        #expect(english.width == 420)
        #expect(arabic.width == 420)
        #expect(accessible.width == 420)
        #expect(english.height > 120)
        #expect(arabic.height > 120)
        #expect(accessible.height > 120)
    }
}

// MARK: - Real local AVPlayer

@Suite("Mac player real local AVPlayer", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct MacPlayerLocalPlaybackTests {
    private func writeSilence(to url: URL, seconds: Double = 4) throws {
        let sampleRate = 16_000.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCount = AVAudioFrameCount(seconds * sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channel = try #require(buffer.floatChannelData)
        channel[0].update(repeating: 0, count: Int(buffer.frameLength))
        try file.write(from: buffer)
    }

    @Test("real local AVPlayer reaches ready, applies rate, volume, seek and tears down")
    func realLocalAVPlayerLifecycle() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        try writeSilence(to: url)
        let item = MediaItem(
            id: "local-wav",
            libraryId: "downloads",
            title: "Local WAV",
            favorited: false
        )
        let model = MacPlayerModel()
        defer { model.tearDown() }

        await model.loadOffline(item: item, localURL: url)
        #expect(model.engine.sourceKind == .offline)
        #expect(model.avPlayer != nil)
        #expect(model.volumePercent == 70)
        try await macPlayerWait("real local AVPlayer ready", timeout: .seconds(6)) {
            model.phase == .ready
        }
        #expect(model.phase == .ready)
        #expect(model.duration > 3.5)
        #expect(model.isOfflinePlayback)
        let player = try #require(model.avPlayer)
        #expect(abs(Double(player.volume) - 0.7) < 0.001)

        #expect(model.supportsPlaybackRate)
        #expect(model.setPlaybackRate(1.5))
        #expect(model.playbackRate == 1.5)
        #expect(player.defaultRate == 1.5)
        model.setVolumePercent(25)
        #expect(model.volumePercent == 25)
        #expect(abs(Double(player.volume) - 0.25) < 0.001)

        model.engine.pause()
        try await macPlayerWait("paused real AVPlayer") {
            player.timeControlStatus == .paused && !model.isPlaying
        }
        await model.seek(to: 1.0)
        try await macPlayerWait("real AVPlayer seek") {
            abs(model.position - 1.0) < 0.15
        }
        #expect(abs(model.position - 1.0) < 0.15)
        #expect(abs(player.currentTime().seconds - 1.0) < 0.2)
        #expect(player.defaultRate == 1.5)

        _ = model.finishSession()
        #expect(model.engine.isTornDown)
        #expect(model.avPlayer?.currentItem == nil)
        #expect(model.usedOnlineService == false)
    }

    @Test("real DownloadsStore copy keeps durable per-copy resume across AVPlayer sessions")
    func realDownloadStoreResume() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-player-wav-\(UUID().uuidString)", isDirectory: true)
        let wavURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: wavURL)
        }
        try writeSilence(to: wavURL)
        let wavData = try Data(contentsOf: wavURL)
        try macPlayerSeedDownload(
            root: root,
            downloadID: "d1",
            mediaItemID: "wav1",
            title: "Local WAV",
            container: "wav",
            data: wavData
        )
        let store = DownloadsStore(directory: root)
        await store.restoreLocalCopies()
        let copy = try #require(store.localPlaybackCopy(for: "wav1", downloadID: "d1"))
        #expect(copy.resume == nil)

        let model = MacPlayerModel()
        defer { model.tearDown() }
        let loaded = await model.loadOffline(itemId: "wav1", downloadID: "d1", downloads: store)
        #expect(loaded)
        #expect(model.item?.title == "Local WAV")
        #expect(model.engine.sourceKind == .offline)
        try await macPlayerWait("real saved copy ready", timeout: .seconds(6)) {
            model.phase == .ready
        }
        #expect(model.duration > 3.5)
        model.engine.pause()
        try await macPlayerWait("paused saved copy") {
            (model.avPlayer?.timeControlStatus == .paused) && !model.isPlaying
        }
        await model.seek(to: 1.0)
        try await macPlayerWait("saved copy seek") {
            abs(model.position - 1.0) < 0.15
        }
        #expect(abs(model.position - 1.0) < 0.15)
        let completion = model.finishSession()
        await completion?.value
        try await macPlayerWait("durable local resume written") {
            let saved = store.localResume(for: copy)
            return saved != nil && abs((saved?.positionSeconds ?? 0) - 1.0) < 0.25
        }
        let savedResume = try #require(store.localResume(for: copy))
        #expect(savedResume.mediaItemId == "wav1")
        #expect(abs(savedResume.positionSeconds - 1.0) < 0.25)
        #expect(savedResume.completed == false)

        // A fresh store restores the same per-copy resume from disk and a fresh
        // AVPlayer session resumes at that position without online services.
        let restoredStore = DownloadsStore(directory: root)
        await restoredStore.restoreLocalCopies()
        let restoredCopy = try #require(restoredStore.localPlaybackCopy(for: "wav1", downloadID: "d1"))
        #expect(abs((restoredCopy.resume?.positionSeconds ?? 0) - 1.0) < 0.25)
        let secondModel = MacPlayerModel()
        defer { secondModel.tearDown() }
        let reloaded = await secondModel.loadOffline(
            itemId: "wav1",
            downloadID: "d1",
            downloads: restoredStore
        )
        #expect(reloaded)
        #expect(secondModel.resumePromptPosition == nil)
        #expect(abs(secondModel.position - (restoredCopy.resume?.positionSeconds ?? 0)) < 0.05)
        try await macPlayerWait("restored copy ready", timeout: .seconds(6)) {
            secondModel.phase == .ready
        }
        await secondModel.finishSession()?.value
        #expect(secondModel.usedOnlineService == false)
    }
}
