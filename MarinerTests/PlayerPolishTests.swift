import AVFoundation
import Foundation
import MarinerKit
import SwiftUI
import Testing
import UIKit
@testable import Mariner

@MainActor
private enum PlayerPolishFixtures {
    static let client = MarinerClient(baseURL: URL(string: "http://mariner.test:7797")!)

    static func writeSilence(seconds: Double = 30) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCapacity: AVAudioFrameCount = 64_000
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity))
        let chunks = max(1, Int(ceil(seconds * 16_000 / Double(frameCapacity))))
        for _ in 0..<chunks {
            buffer.frameLength = frameCapacity
            let channel = try #require(buffer.floatChannelData)
            channel[0].update(repeating: 0, count: Int(buffer.frameLength))
            try file.write(from: buffer)
        }
        return url
    }

    static func makeOfflineModel(
        url: URL,
        itemID: String = "polish-offline",
        readyAndPlaying: Bool = false
    ) async -> PlayerModel {
        let model = PlayerModel()
        let item = MediaItem(
            id: itemID,
            libraryId: "downloads",
            title: "Offline polish",
            favorited: false
        )
        await model.loadOffline(item: item, localURL: url)
        if readyAndPlaying {
            await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
            await model.engine.handle(.timeControl(.playing))
        }
        return model
    }
}

private struct SoloControlsStagePreview: View {
    let model: PlayerModel
    let client: MarinerClient
    let compactHeight: Bool
    @State private var showsSettings = false
    @State private var showsVolumePopover = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [MarinerPalette.surfaceContainer, MarinerPalette.surfaceContainerLowest],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            PlayerControlsView(
                model: model,
                client: client,
                onMinimize: {},
                onClose: {},
                showsSettings: $showsSettings,
                showsVolumePopover: $showsVolumePopover,
                onTogglePiP: {},
                isPiPActive: false
            )
        }
        .environment(\.verticalSizeClass, compactHeight ? .compact : .regular)
    }
}

private struct VolumePopoverStagePreview: View {
    let muted: Bool
    @State private var presented = true

    init(muted: Bool = false, presented: Bool = true) {
        self.muted = muted
        _presented = State(initialValue: presented)
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [MarinerPalette.surfaceContainer, MarinerPalette.surfaceContainerLowest],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            PlayerVolumeControlView(
                volumePercent: 60,
                isMuted: muted,
                fill: MarinerPalette.overlayScrim.opacity(0.85),
                onSetVolume: { _ in },
                onToggleMute: {},
                isPresented: $presented
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(24)
        }
    }
}

private struct LeadingVolumeProbe: View {
    var body: some View {
        HStack(spacing: 0) {
            PlayerVolumeControlView(
                volumePercent: 60,
                isMuted: false,
                fill: MarinerPalette.accent,
                onSetVolume: { _ in },
                onToggleMute: {}
            )
            Spacer(minLength: 0)
            PlayerSymbolView(systemName: "airplayvideo", size: 20)
                .foregroundStyle(MarinerPalette.onMedia)
                .frame(width: 44, height: 44)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MarinerPalette.surfaceContainerLowest)
    }
}

@Suite("Player volume and chrome polish")
@MainActor
struct PlayerChromeAndVolumeTests {
    @Test("solo volume uses the playback player, clamps, mutes and resets per load")
    func soloVolumeModel() async throws {
        let url = try PlayerPolishFixtures.writeSilence()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = await PlayerPolishFixtures.makeOfflineModel(url: url)
        defer { model.tearDown() }

        #expect(model.volumePercent == 70)
        #expect(!model.isMuted)
        #expect(model.effectiveVolumePercent == 70)
        #expect(abs(model.avPlayer.volume - 0.7) < 0.001)

        model.setVolumePercent(40)
        #expect(model.volumePercent == 40)
        #expect(abs(model.avPlayer.volume - 0.4) < 0.001)

        model.toggleMute()
        #expect(model.isMuted)
        #expect(model.effectiveVolumePercent == 0)
        #expect(model.avPlayer.volume == 0)
        model.toggleMute()
        #expect(!model.isMuted)
        #expect(model.volumePercent == 40)
        #expect(abs(model.avPlayer.volume - 0.4) < 0.001)

        model.adjustVolume(by: PlayerKeyboardMap.volumeStepPercent)
        #expect(!model.isMuted)
        #expect(model.volumePercent == 45)
        #expect(abs(model.avPlayer.volume - 0.45) < 0.001)

        model.setVolumePercent(150)
        #expect(model.volumePercent == 100)
        #expect(model.avPlayer.volume == 1)
        model.setVolumePercent(-20)
        #expect(model.volumePercent == 0)
        #expect(model.avPlayer.volume == 0)
        model.setVolumePercent(.nan)
        #expect(model.volumePercent == 0)

        model.setVolumePercent(30)
        model.toggleMute()
        #expect(model.isMuted)
        await model.loadOffline(
            item: MediaItem(
                id: "polish-reload",
                libraryId: "downloads",
                title: "Next offline title",
                favorited: false
            ),
            localURL: url
        )
        #expect(model.volumePercent == 70)
        #expect(!model.isMuted)
        #expect(abs(model.avPlayer.volume - 0.7) < 0.001)
        #expect(!model.hasStartedPlayback)
    }

    @Test("Audio-only playback leaves startup without a video layer")
    func soloStartedPlayback() async throws {
        let url = try PlayerPolishFixtures.writeSilence()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = await PlayerPolishFixtures.makeOfflineModel(url: url)
        defer { model.tearDown() }

        let started = await MiniPlayerTestSupport.waitUntil { model.hasStartedPlayback }
        #expect(started)
        #expect(model.presentationPhase == .ready)
    }

    enum Start: CaseIterable { case direct, adaptive, fallback, resumed, offline }

    @Test("Autoplay awaits both playing transport and first output", arguments: Start.allCases, [false, true])
    func startupSequence(source: Start, slow: Bool) async throws {
        let player = MiniPlayerFakePlayer()
        let model = PlayerModel(player: player)
        defer { model.tearDown() }
        let service = MiniPlayerFakeService()
        service.streamURLResult = URL(string: "http://mariner.test:7797/movie.mp4")
        service.hlsSession = HlsSession(
            sessionId: "startup",
            masterPlaylistUrl: "/api/v1/hls/startup/master.m3u8",
            activeTiers: [],
            durationSeconds: 600,
            startSeconds: 0
        )
        let engine = model.engine
        switch source {
        case .offline, .resumed:
            let saved = PlaybackState(
                mediaItemId: "m1", positionSeconds: 120, durationSeconds: 600, completed: false, updatedAt: 1
            )
            await model.loadOffline(
                item: MediaItem(id: "m1", libraryId: "downloads", title: "Offline", favorited: false),
                localURL: URL(fileURLWithPath: "/fixture.mp4"),
                savedState: source == .resumed ? saved : nil
            )
            if source == .resumed {
                #expect(model.resumePromptPosition == 120)
                await model.resumeFromPrompt()
                #expect(model.resumePromptPosition == nil)
                #expect(model.position == 120)
            }
        case .direct, .adaptive, .fallback:
            await engine.prepareForLoad(itemId: "m1")
            engine.configure(service: service)
            if source == .adaptive {
                try await engine.startHls(itemId: "m1", resume: 0, knownDuration: 600, volume: nil)
            } else {
                try await engine.startDirect(itemId: "m1", resume: 0, knownDuration: 600, volume: nil)
                if source == .fallback {
                    await engine.handle(.itemStatus(.readyToPlay, message: nil))
                    #expect(model.presentationPhase == .loading)
                    await engine.handle(.playbackFailed(message: nil))
                    #expect(model.presentationPhase == .loading)
                    let installed = await MiniPlayerTestSupport.waitUntil { engine.sourceKind == .hls }
                    try #require(installed)
                }
            }
        }

        func firstFrame() {
            model.startup.update(playing: model.isPlaying, buffering: model.isBuffering, outputReady: true)
        }
        #expect(model.presentationPhase == .loading)
        await engine.handle(.itemStatus(.readyToPlay, message: nil))
        #expect(model.phase == .ready)
        #expect(model.presentationPhase == .loading)
        if slow {
            await engine.handle(.timeControl(.paused))
            #expect(model.presentationPhase == .loading)
            await engine.handle(.timeControl(.waitingToPlay))
            firstFrame()
            #expect(model.presentationPhase == .loading)
            await engine.handle(.timeMoved(model.position))
            #expect(model.presentationPhase == .loading)
        }
        await engine.handle(.timeControl(.playing))
        #expect(model.presentationPhase == .loading)
        firstFrame()
        #expect(model.presentationPhase == .ready)
        await engine.handle(.timeControl(.waitingToPlay))
        #expect(model.isBuffering)
        #expect(model.presentationPhase == .ready)
    }

    @Test("Viewer pause, interruption hold and retry remain actionable before the first frame")
    func startupInterruptions() async {
        let model = PlayerModel(player: MiniPlayerFakePlayer())
        defer { model.tearDown() }
        await model.loadOffline(
            item: MediaItem(id: "m1", libraryId: "downloads", title: "Offline", favorited: false),
            localURL: URL(fileURLWithPath: "/fixture.mp4")
        )
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.waitingToPlay))
        model.togglePlayback()
        await model.engine.handle(.timeControl(.paused))
        #expect(model.presentationPhase == .ready)
        model.togglePlayback()
        #expect(model.presentationPhase == .loading)
        model.engine.beginInterruption()
        model.engine.endInterruption(shouldResume: false)
        #expect(model.presentationPhase == .ready)
        model.setPlaying(true)
        #expect(model.presentationPhase == .loading)
        model.engine.fail(message: "Failed")
        #expect(model.presentationPhase == .failed("Failed"))
        await model.retry(client: PlayerPolishFixtures.client)
        #expect(model.presentationPhase == .loading)
    }

    @Test("party model starts without local playback and keeps local volume")
    func partyVolumeModel() {
        let model = PartyLivePlayerModel(partyId: "p-volume", client: PlayerPolishFixtures.client)
        defer { model.tearDown() }
        #expect(!model.hasStartedPlayback)
        model.setVolumePercent(55)
        #expect(model.volumePercent == 55)
        #expect(abs(model.avPlayer.volume - 0.55) < 0.001)
        model.toggleMute()
        #expect(model.isMuted)
        #expect(model.avPlayer.volume == 0)
        model.adjustVolume(by: PlayerKeyboardMap.volumeStepPercent)
        #expect(!model.isMuted)
        #expect(model.volumePercent == 60)
    }

    @Test("chrome auto-hide guards cover playing, buffering, modals and accessibility")
    func chromeVisibilityPolicy() {
        let playing = PlayerChromeVisibility.Context(isReady: true, isPlaying: true)
        #expect(playing.allowsAutoHide)
        #expect(PlayerChromeVisibility.autoHideDelay == .seconds(4))

        let blocked: [PlayerChromeVisibility.Context] = [
            .init(isReady: false, isPlaying: true),
            .init(isReady: true, isPlaying: false),
            .init(isReady: true, isPlaying: true, isBuffering: true),
            .init(isReady: true, isPlaying: true, isScrubbing: true),
            .init(isReady: true, isPlaying: true, presentsSettings: true),
            .init(isReady: true, isPlaying: true, presentsChat: true),
            .init(isReady: true, isPlaying: true, confirmsLeave: true),
            .init(isReady: true, isPlaying: true, isLeaving: true),
            .init(isReady: true, isPlaying: true, presentsVolumePopover: true),
            .init(isReady: true, isPlaying: true, voiceOverEnabled: true),
            .init(isReady: true, isPlaying: true, switchControlEnabled: true),
        ]
        for context in blocked {
            #expect(!context.allowsAutoHide)
        }
    }

    @Test("chrome state resets on every interaction and background taps toggle")
    func chromeVisibilityState() {
        var chrome = PlayerChromeVisibility()
        #expect(chrome.hideTaskToken(canAutoHide: true) == 0)
        #expect(chrome.hideTaskToken(canAutoHide: false) == nil)

        chrome.hideAfterDelay(canAutoHide: true)
        #expect(chrome.isHidden)
        #expect(chrome.hideTaskToken(canAutoHide: true) == nil)

        chrome.toggleByBackgroundTap(canAutoHide: true)
        #expect(!chrome.isHidden)
        #expect(chrome.hideTaskToken(canAutoHide: true) == 0)

        chrome.toggleByBackgroundTap(canAutoHide: true)
        #expect(chrome.isHidden)
        chrome.toggleByBackgroundTap(canAutoHide: false)
        #expect(!chrome.isHidden)

        chrome.noteInteraction()
        #expect(chrome.interaction == 1)
        #expect(chrome.hideTaskToken(canAutoHide: true) == 1)
        chrome.noteInteraction()
        #expect(chrome.interaction == 2)
        #expect(chrome.hideTaskToken(canAutoHide: true) == 2)

        let hiddenToken = chrome.hideTaskToken(canAutoHide: true)
        chrome.hideAfterDelay(canAutoHide: false)
        #expect(!chrome.isHidden)
        #expect(chrome.hideTaskToken(canAutoHide: true) == hiddenToken)

        chrome.hideAfterDelay(canAutoHide: true)
        chrome.sync(canAutoHide: false)
        #expect(!chrome.isHidden)
    }

    @Test("shared keyboard guards block modal, leaving, skip and PiP states")
    func keyboardGuards() {
        let modifiers = EventModifiers()
        let ready = PlayerKeyboardMap.Context(
            isReady: true,
            hasActiveSkipMarker: true,
            isPictureInPictureSupported: true
        )
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: .space, characters: " ", modifiers: modifiers, context: ready
            ) == .togglePlayback
        )
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: .escape, characters: "", modifiers: modifiers, context: ready
            ) == .close
        )
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: KeyEquivalent("f"), characters: "f", modifiers: modifiers, context: ready
            ) == .toggleFullScreen
        )
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: KeyEquivalent("s"), characters: "s", modifiers: modifiers, context: ready
            ) == .skipMarker
        )
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: KeyEquivalent("p"), characters: "p", modifiers: modifiers, context: ready
            ) == .togglePictureInPicture
        )

        let notReady = PlayerKeyboardMap.Context(isReady: false)
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: .space, characters: " ", modifiers: modifiers, context: notReady
            ) == nil
        )
        let modal = PlayerKeyboardMap.Context(
            isReady: true,
            hasModalPresentation: true,
            hasActiveSkipMarker: true,
            isPictureInPictureSupported: true
        )
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: .space, characters: " ", modifiers: modifiers, context: modal
            ) == nil
        )
        let leaving = PlayerKeyboardMap.Context(isReady: true, isLeaving: true)
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: KeyEquivalent("m"), characters: "m", modifiers: modifiers, context: leaving
            ) == nil
        )
        let noMarker = PlayerKeyboardMap.Context(isReady: true, isPictureInPictureSupported: false)
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: KeyEquivalent("s"), characters: "s", modifiers: modifiers, context: noMarker
            ) == nil
        )
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: KeyEquivalent("p"), characters: "p", modifiers: modifiers, context: noMarker
            ) == nil
        )
        #expect(
            PlayerKeyboardMap.guardedShortcut(
                for: KeyEquivalent("k"), characters: "k", modifiers: modifiers, context: noMarker
            ) == .togglePlayback
        )
    }
}

@Suite("Hosted player polish rendering")
@MainActor
struct HostedPlayerPolishRenderingTests {
    @Test("Solo startup keeps the full loading presentation through readiness and initial waiting")
    func continuousStartup() async throws {
        for (locale, size) in [
            (AppLocale.en, CGSize(width: 390, height: 844)),
            (.ar, CGSize(width: 1024, height: 768)),
        ] {
            let model = PlayerModel(player: MiniPlayerFakePlayer())
            defer { model.tearDown() }
            let view = PlayerView(
                model: model,
                client: PlayerPolishFixtures.client,
                pip: PictureInPictureController(),
                onMinimize: {},
                onClose: {}
            )
            let host = HostedRenderHost(
                root: HostedRenderHarness.prepared(view, locale: locale, easyReading: locale == .ar),
                size: size
            )
            defer { host.tearDown() }
            func capture(_ stage: String, phase: PlayerModel.Phase = .loading) async throws {
                try await host.settle()
                let snapshot = try host.snapshot()
                #expect(snapshot.hasVisibleContent)
                #expect(model.presentationPhase == phase, "\(stage): first frame still pending")
                var context = view.keyboardContext
                context.hasActiveSkipMarker = true
                context.isPictureInPictureSupported = true
                for key in [KeyEquivalent.leftArrow, .rightArrow, .space, "s", "p"] {
                    #expect(PlayerKeyboardMap.guardedShortcut(
                        for: key, characters: String(key.character), modifiers: [], context: context
                    ) == nil, "\(stage): early shortcut \(key)")
                }
                #expect(host.sliderCount() == 0, "\(stage): premature transport controls")
                Attachment.record(snapshot.pngData, named: "startup-\(locale.rawValue)-\(stage).png")
            }
            try await capture("preparing", phase: .idle)
            await model.loadOffline(
                item: MediaItem(id: "m1", libraryId: "downloads", title: "Offline", favorited: false),
                localURL: URL(fileURLWithPath: "/fixture.mp4")
            )
            await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
            try await capture("ready")
            await model.engine.handle(.timeControl(.waitingToPlay))
            try await capture("waiting")
            await model.engine.handle(.timeControl(.playing))
            try await capture("before-frame")
        }
    }

    @Test("solo controls auto-hide after playback and return as one surfaced capture pair")
    func soloControlsAutoHide() async throws {
        let url = try PlayerPolishFixtures.writeSilence(seconds: 40)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = await PlayerPolishFixtures.makeOfflineModel(url: url, readyAndPlaying: true)
        defer { model.tearDown() }
        #expect(model.isPlaying)
        #expect(!model.isBuffering)

        let root = HostedRenderHarness.prepared(
            SoloControlsStagePreview(
                model: model,
                client: PlayerPolishFixtures.client,
                compactHeight: false
            ),
            locale: .en
        )
        let host = HostedRenderHost(root: root, size: CGSize(width: 390, height: 780))
        defer { host.tearDown() }
        try await host.settle(milliseconds: 150)
        let visible = try host.snapshot()
        #expect(host.sliderCount() == 1)
        #expect(visible.sliderPlaceholderPixelCount() == 0)
        #expect(visible.hasVisibleContent)
        Attachment.record(visible.pngData, named: "player-solo-controls-visible-en.png")

        try await Task.sleep(for: .milliseconds(4_700))
        try await host.settle(milliseconds: 150)
        let hidden = try host.snapshot()
        #expect(hidden.hasVisibleContent)
        #expect(visible.sha256 != hidden.sha256)
        Attachment.record(hidden.pngData, named: "player-solo-controls-hidden-en.png")
    }

    @Test("solo controls capture in standard, compact, landscape and Arabic RTL")
    func soloControlsCaptures() async throws {
        let url = try PlayerPolishFixtures.writeSilence()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = await PlayerPolishFixtures.makeOfflineModel(url: url, readyAndPlaying: true)
        defer { model.tearDown() }

        let cases: [(String, AppLocale, CGFloat, CGFloat)] = [
            ("player-solo-en.png", .en, 390, 780),
            ("player-solo-ar.png", .ar, 390, 780),
            ("player-solo-se-en.png", .en, 375, 667),
            ("player-solo-compact-en.png", .en, 320, 568),
            ("player-solo-compact-ar.png", .ar, 320, 568),
            ("player-solo-landscape-en.png", .en, 667, 375),
        ]
        var hashes: [String: String] = [:]
        for (name, locale, width, height) in cases {
            let root = HostedRenderHarness.prepared(
                SoloControlsStagePreview(
                    model: model,
                    client: PlayerPolishFixtures.client,
                    compactHeight: height < width || (width <= 320 && height <= 568)
                ),
                locale: locale
            )
            let host = HostedRenderHost(root: root, size: CGSize(width: width, height: height))
            defer { host.tearDown() }
            try await host.settle(milliseconds: 120)
            let snapshot = try host.snapshot()
            #expect(host.sliderCount() == 1, "\(name): single seek slider")
            #expect(snapshot.sliderPlaceholderPixelCount() == 0, "\(name)")
            #expect(snapshot.hasVisibleContent, "\(name)")
            #expect(snapshot.pixelSize == CGSize(width: width, height: height), "\(name)")
            hashes[name] = snapshot.sha256
            Attachment.record(snapshot.pngData, named: name)
        }
        #expect(hashes["player-solo-en.png"] != hashes["player-solo-ar.png"])
        #expect(hashes["player-solo-compact-en.png"] != hashes["player-solo-compact-ar.png"])
    }

    @Test("The bright bearing moves around Port Light during startup and buffering")
    func loadingMotion() async throws {
        for (compact, motion) in [(false, MarinerMotionMode.full), (true, .full), (false, .reduced)] {
            let strings = AppStrings.english.player
            let label = compact ? strings.bufferingAccessibility : strings.preparingAccessibility
            let content = PlayerLoadingView(label: label, accessibilityLabel: label, compact: compact)
                .environment(\.marinerLayout, MarinerThemeLayout(motion: motion))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(MarinerPalette.surfaceContainerLowest)
            let host = HostedRenderHost(
                root: HostedRenderHarness.prepared(content, locale: .en),
                size: CGSize(width: 320, height: 320)
            )
            defer { host.tearDown() }
            try await host.settle()
            let first = try host.snapshot()
            try await host.settle(milliseconds: 200)
            let second = try host.snapshot()
            Attachment.record(first.pngData, named: "orbit-\(motion)-\(compact)-first.png")
            Attachment.record(second.pngData, named: "orbit-\(motion)-\(compact)-second.png")
            let before = first.rgbaPixels()
            let after = second.rgbaPixels()
            try #require(before.count == after.count)
            // A dim glow behind a stationary logo is not progress motion.
            let moved = stride(from: 1, to: before.count, by: 4).filter {
                abs(Int(before[$0]) - Int(after[$0])) > 80
            }
            if motion == .reduced {
                #expect(before == after)
                #expect(first.hasVisibleContent)
            } else {
                #expect(moved.count > 60, "compact: \(compact)")
            }
        }
    }

    @Test("shared loading mark renders localized on the dark surface without system spinners")
    func loadingMarkRendering() async throws {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let label = strings.player.preparingAccessibility
            let buffering = strings.player.bufferingAccessibility
            #expect(!label.isEmpty)
            #expect(!buffering.isEmpty)
            let content = PlayerLoadingView(
                label: strings.player.starting,
                accessibilityLabel: label
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MarinerPalette.surfaceContainerLowest)
            let host = HostedRenderHost(
                root: HostedRenderHarness.prepared(content, locale: locale),
                size: CGSize(width: 320, height: 360)
            )
            defer { host.tearDown() }
            try await host.settle()
            let snapshot = try host.snapshot()
            #expect(host.activityIndicatorCount() == 0, "\(locale.rawValue)")
            #expect(host.sliderCount() == 0, "\(locale.rawValue)")
            #expect(snapshot.hasVisibleContent, "\(locale.rawValue)")
            #expect(snapshot.sliderPlaceholderPixelCount() == 0, "\(locale.rawValue)")
            if locale == .en {
                Attachment.record(snapshot.pngData, named: "player-loading-en.png")
            } else if locale == .ar {
                Attachment.record(snapshot.pngData, named: "player-loading-ar.png")
            }
        }

        let compact = PlayerLoadingView(
            label: AppStrings.english.player.bufferingAccessibility,
            accessibilityLabel: AppStrings.english.player.bufferingAccessibility,
            compact: true
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MarinerPalette.surfaceContainerLowest)
        let compactHost = HostedRenderHost(
            root: HostedRenderHarness.prepared(compact, locale: .en),
            size: CGSize(width: 320, height: 240)
        )
        defer { compactHost.tearDown() }
        try await compactHost.settle()
        let compactSnapshot = try compactHost.snapshot()
        #expect(compactHost.activityIndicatorCount() == 0)
        #expect(compactSnapshot.hasVisibleContent)
        Attachment.record(compactSnapshot.pngData, named: "player-loading-compact-en.png")
    }

    @Test("one combined timeline slider carries accessible label, value and disabled state")
    func singleTimelineScrubber() async throws {
        let view = PlayerTimelineView(
            position: 42,
            duration: 5_760,
            client: PlayerPolishFixtures.client,
            compactHeight: false,
            isDisabled: false,
            onSeek: { _ in }
        )
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(MarinerPalette.surfaceContainerLowest)
        let host = HostedRenderHost(
            root: HostedRenderHarness.prepared(view, locale: .en),
            size: CGSize(width: 390, height: 160)
        )
        defer { host.tearDown() }
        try await host.settle()
        let snapshot = try host.snapshot()
        #expect(host.sliderCount() == 1)
        let slider = try #require(host.sliders().first)
        #expect(PlayerTimelineText.accessibilityValue(position: 42, duration: 5_760).contains(" / "))
        #expect(PlayerTimelineText.accessibilityValue(position: 42, duration: 5_760).hasPrefix("0:42"))
        #expect(slider.isEnabled)
        #expect(snapshot.sliderPlaceholderPixelCount() == 0)
        #expect(snapshot.hasVisibleContent)

        let disabled = PlayerTimelineView(
            position: 0,
            duration: 0,
            client: PlayerPolishFixtures.client,
            compactHeight: false,
            isDisabled: true,
            onSeek: { _ in }
        )
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(MarinerPalette.surfaceContainerLowest)
        let disabledHost = HostedRenderHost(
            root: HostedRenderHarness.prepared(disabled, locale: .en),
            size: CGSize(width: 390, height: 160)
        )
        defer { disabledHost.tearDown() }
        try await disabledHost.settle()
        #expect(disabledHost.sliderCount() == 1)
        let disabledSlider = try #require(disabledHost.sliders().first)
        #expect(!disabledSlider.isEnabled)
    }

    @Test("timeline drafts commit once on release, discard cancellation and accept non-touch adjustments")
    func timelineInput() async throws {
        var seeks: [Double] = []
        var edits: [Bool] = []
        let view = PlayerTimelineView(
            position: 15,
            duration: 60,
            client: PlayerPolishFixtures.client,
            compactHeight: false,
            isDisabled: false,
            onSeek: { seeks.append($0) },
            onScrubbingChanged: { edits.append($0) }
        )
        let host = HostedRenderHost(
            root: HostedRenderHarness.prepared(view, locale: .ar),
            size: CGSize(width: 390, height: 160)
        )
        defer { host.tearDown() }
        try await host.settle()
        let slider = try #require(host.sliders().first)
        #expect(slider.effectiveUserInterfaceLayoutDirection == .rightToLeft)
        slider.sendActions(for: .touchDown)
        slider.value = 0.5
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchCancel)
        #expect(seeks.isEmpty)
        #expect(edits == [true, false])

        slider.sendActions(for: .touchDown)
        slider.value = 0.25
        slider.sendActions(for: .valueChanged)
        slider.value = 0.75
        slider.sendActions(for: .valueChanged)
        #expect(seeks.isEmpty)
        slider.sendActions(for: .touchUpOutside)
        #expect(seeks == [45])
        #expect(edits == [true, false, true, false])

        slider.value = 0.5
        slider.sendActions(for: .valueChanged)
        #expect(seeks == [45, 30])
        #expect(edits.count == 4)
    }

    @Test("compact volume control has no inline slider and sits leading in LTR and RTL")
    func compactVolumeLayoutAndRTL() async throws {
        let probe = LeadingVolumeProbe()
        let english = try await HostedRenderHarness.render(
            probe,
            locale: .en,
            width: 320,
            height: 64
        )
        let arabic = try await HostedRenderHarness.render(
            probe,
            locale: .ar,
            width: 320,
            height: 64
        )
        let enLeft = english.pixelCount(in: CGRect(x: 0, y: 0, width: 160, height: 64)) { red, green, blue in
            green > 140 && green > Int(red) + 60 && blue > 100
        }
        let enRight = english.pixelCount(in: CGRect(x: 160, y: 0, width: 160, height: 64)) { red, green, blue in
            green > 140 && green > Int(red) + 60 && blue > 100
        }
        let arLeft = arabic.pixelCount(in: CGRect(x: 0, y: 0, width: 160, height: 64)) { red, green, blue in
            green > 140 && green > Int(red) + 60 && blue > 100
        }
        let arRight = arabic.pixelCount(in: CGRect(x: 160, y: 0, width: 160, height: 64)) { red, green, blue in
            green > 140 && green > Int(red) + 60 && blue > 100
        }
        #expect(enLeft > enRight, "volume control must sit on the leading left in LTR")
        #expect(arRight > arLeft, "volume control must mirror to the leading right in RTL")
        #expect(enLeft > 500)
        #expect(arRight > 500)

        let compactHost = HostedRenderHost(
            root: HostedRenderHarness.prepared(
                PlayerVolumeControlView(
                    volumePercent: 60,
                    isMuted: false,
                    fill: MarinerPalette.surfaceContainer,
                    onSetVolume: { _ in },
                    onToggleMute: {}
                )
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(MarinerPalette.background),
                locale: .en
            ),
            size: CGSize(width: 320, height: 80)
        )
        defer { compactHost.tearDown() }
        try await compactHost.settle()
        #expect(compactHost.sliderCount() == 0, "closed volume control must stay compact")
        let compactSnapshot = try compactHost.snapshot()
        #expect(compactSnapshot.hasVisibleContent)
        #expect(compactSnapshot.sliderPlaceholderPixelCount() == 0)

        for locale in AppLocale.allCases {
            for typeSize in [DynamicTypeSize.large, .accessibility5] {
                let popover = PlayerVolumePopoverView(
                    volumePercent: 60,
                    isMuted: false,
                    onSetVolume: { _ in },
                    onToggleMute: {}
                )
                let snapshot = try await HostedRenderHarness.render(
                    popover,
                    locale: locale,
                    width: 320,
                    height: 320,
                    typeSize: typeSize
                )
                #expect(snapshot.hasVisibleContent, "\(locale.rawValue) \(typeSize)")
                #expect(snapshot.sliderPlaceholderPixelCount() == 0, "\(locale.rawValue) \(typeSize)")
                if locale == .en, typeSize == .large {
                    Attachment.record(snapshot.pngData, named: "player-volume-popover-en.png")
                } else if locale == .ar, typeSize == .large {
                    Attachment.record(snapshot.pngData, named: "player-volume-popover-ar.png")
                } else if locale == .en, typeSize == .accessibility5 {
                    Attachment.record(snapshot.pngData, named: "player-volume-popover-ax5-en.png")
                }
            }
        }
    }

    @Test("volume popover presents a compact real slider anchored to the control")
    func volumePopoverPresentation() async throws {
        let host = HostedRenderHost(
            root: HostedRenderHarness.prepared(VolumePopoverStagePreview(), locale: .en),
            size: CGSize(width: 320, height: 568)
        )
        defer { host.tearDown() }
        try await host.settle(milliseconds: 350)
        #expect(host.hasPresentedContent())
        #expect(host.sliderCount() == 0, "closed-stage has no inline volume slider")
        #expect(host.presentedSliders().count == 1, "popover hosts one horizontal slider")
        let presented = try #require(try host.presentedSnapshot())
        #expect(presented.hasVisibleContent)
        #expect(presented.sliderPlaceholderPixelCount() == 0)
        #expect(presented.pixelSize.width <= 280)
        Attachment.record(presented.pngData, named: "player-volume-popover-presented-en.png")

        let arabicHost = HostedRenderHost(
            root: HostedRenderHarness.prepared(VolumePopoverStagePreview(), locale: .ar),
            size: CGSize(width: 320, height: 568)
        )
        defer { arabicHost.tearDown() }
        try await arabicHost.settle(milliseconds: 350)
        #expect(arabicHost.presentedSliders().count == 1)
        let arabicPresented = try #require(try arabicHost.presentedSnapshot())
        #expect(arabicPresented.hasVisibleContent)
        #expect(presented.sha256 != arabicPresented.sha256)
        Attachment.record(arabicPresented.pngData, named: "player-volume-popover-presented-ar.png")

        let muted = try await HostedRenderHarness.render(
            VolumePopoverStagePreview(muted: true, presented: false),
            locale: .en,
            width: 320,
            height: 568
        )
        let unmuted = try await HostedRenderHarness.render(
            VolumePopoverStagePreview(muted: false, presented: false),
            locale: .en,
            width: 320,
            height: 568
        )
        #expect(muted.hasVisibleContent)
        #expect(muted.sha256 != unmuted.sha256, "mute state changes the compact speaker control")
    }
}
