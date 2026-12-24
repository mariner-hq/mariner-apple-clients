import AVFoundation
import AVKit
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

@MainActor
private final class MacPlayerKeyWindowIsolation {
    private struct State {
        let window: NSWindow
        let wasVisible: Bool
        let wasKey: Bool
        let wasMain: Bool
        let firstResponder: NSResponder?
    }

    private var states: [State] = []

    init() {
        let app = NSApplication.shared
        var seen = Set<ObjectIdentifier>()
        for _ in 0..<8 {
            guard let window = [app.keyWindow, app.mainWindow]
                .compactMap({ $0 })
                .first(where: { !seen.contains(ObjectIdentifier($0)) })
            else { break }
            seen.insert(ObjectIdentifier(window))
            states.append(State(
                window: window,
                wasVisible: window.isVisible,
                wasKey: window.isKeyWindow,
                wasMain: window.isMainWindow,
                firstResponder: window.firstResponder
            ))
            if window.isVisible {
                window.orderOut(nil)
            }
        }
    }

    var isIsolated: Bool {
        NSApplication.shared.keyWindow == nil
            && NSApplication.shared.mainWindow == nil
    }

    func restore() {
        for state in states.reversed() where state.wasVisible {
            if !state.window.isVisible {
                state.window.orderFrontRegardless()
            }
        }
        for state in states.reversed() {
            if state.wasMain {
                state.window.makeMainWindow()
            }
            if state.wasKey {
                state.window.makeKeyWindow()
            }
            if let responder = state.firstResponder,
               state.window.firstResponder !== responder {
                _ = state.window.makeFirstResponder(responder)
            }
        }
    }
}

private final class MacPlayerTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}

private final class MacPlayerAsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow: Bool = lock.withLock {
                if opened { return true }
                self.continuation = continuation
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }

    func open() {
        let pending: CheckedContinuation<Void, Never>? = lock.withLock {
            opened = true
            let current = continuation
            continuation = nil
            return current
        }
        pending?.resume()
    }
}

private func macPlayerYellowPlaceholderPixels(in image: CGImage) -> Int {
    let width = image.width
    let height = image.height
    guard width > 0, height > 0,
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
              data: nil,
              width: width,
              height: height,
              bitsPerComponent: 8,
              bytesPerRow: width * 4,
              space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ),
          let data = context.data
    else { return 0 }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
    var count = 0
    for offset in stride(from: 0, to: width * height * 4, by: 4) {
        let red = Int(bytes[offset])
        let green = Int(bytes[offset + 1])
        let blue = Int(bytes[offset + 2])
        if red > 180, green > 140, blue < 120 {
            count += 1
        }
    }
    return count
}

@MainActor
private final class MacPlayerFakePictureInPictureDriver: MacPictureInPictureControlling {
    var isPictureInPictureActive = false
    weak var delegate: (any AVPictureInPictureControllerDelegate)?
    var startCalls = 0
    var stopCalls = 0

    func startPictureInPicture() {
        startCalls += 1
    }

    func stopPictureInPicture() {
        stopCalls += 1
        isPictureInPictureActive = false
    }
}

@MainActor
private final class MacPlayerFakeWindow: NSWindow {
    var toggleFullScreenCalls = 0

    override func toggleFullScreen(_ sender: Any?) {
        toggleFullScreenCalls += 1
    }
}

@MainActor
private final class MacPlayerSimulatedFullScreenWindow: NSWindow {
    var simulatedFullScreen = false
    var toggleFullScreenCalls = 0

    override var styleMask: NSWindow.StyleMask {
        get {
            simulatedFullScreen
                ? [.titled, .fullScreen]
                : [.titled, .closable, .miniaturizable, .resizable]
        }
        set {}
    }

    override func toggleFullScreen(_ sender: Any?) {
        toggleFullScreenCalls += 1
    }
}

@MainActor
private final class MacPlayerSheetWindow: NSWindow {
    private let presentedSheet = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )

    override var attachedSheet: NSWindow? {
        presentedSheet
    }
}

private final class MacPlayerControlTarget: NSObject {
    var clickCount = 0

    @objc func press(_ sender: Any?) {
        clickCount += 1
    }
}

@MainActor
private final class MacPlayerBridgeUpdateCounter {
    var value = 0
}

private final class MacPlayerBridgeUpdateMarker: NSView {}

private struct MacPlayerBridgeUpdateProbe: NSViewRepresentable {
    let counter: MacPlayerBridgeUpdateCounter
    let revision: Int

    func makeNSView(context: Context) -> MacPlayerBridgeUpdateMarker {
        MacPlayerBridgeUpdateMarker()
    }

    func updateNSView(_ nsView: MacPlayerBridgeUpdateMarker, context: Context) {
        counter.value += 1
    }
}

private struct MacPlayerBridgeProbe: View {
    let controller: MacPlayerWindowController
    let counter: MacPlayerBridgeUpdateCounter
    let revision: Int

    var body: some View {
        VStack(spacing: 0) {
            Text("\(revision)")
                .frame(width: 20, height: 10)
            MacPlayerWindowBridge(controller: controller)
                .frame(width: 20, height: 20)
                .id(revision)
            MacPlayerBridgeUpdateProbe(counter: counter, revision: revision)
                .frame(width: 1, height: 1)
        }
    }
}

@MainActor
private func macPlayerKeyEvent(
    window: NSWindow,
    keyCode: UInt16,
    characters: String,
    isRepeat: Bool = false,
    modifiers: NSEvent.ModifierFlags = []
) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: isRepeat,
        keyCode: keyCode
    ))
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
        #expect(action(46, "m") == .toggleMute)
        #expect(action(46, "M", [.shift]) == .toggleMute)
        #expect(action(35, "p") == .togglePictureInPicture)
        #expect(action(35, "P", [.shift]) == .togglePictureInPicture)
        #expect(action(1, "s") == .skipMarker)
        #expect(action(1, "S", [.shift]) == .skipMarker)
        #expect(action(123, nil) == .seekBackward(seconds: 10))
        #expect(action(124, nil) == .seekForward(seconds: 10))
        #expect(action(126, nil) == .volumeUp)
        #expect(action(125, nil) == .volumeDown)
        #expect(MacPlayerKeyboardMap.seekStepSeconds == 10)
        #expect(MacPlayerKeyboardMap.volumeStepPercent == 5)
        #expect(action(49, " ", [.command]) == nil)
        #expect(action(3, "f", [.control, .command]) == nil)
        #expect(action(40, "k", [.option]) == nil)
        #expect(action(46, "m", [.command]) == nil)
        #expect(action(35, "p", [.control]) == nil)
        #expect(action(1, "s", [.option]) == nil)
        #expect(action(0, "a") == nil)
    }

    @Test("environment keys default to nil and route presentations stay distinct")
    func environmentAndRoute() throws {
        let keyWindowIsolation = MacPlayerKeyWindowIsolation()
        defer { keyWindowIsolation.restore() }
        #expect(keyWindowIsolation.isIsolated)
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

    @Test("terminal phases stop system integration and remove Now Playing ownership")
    func terminalPhaseStopsSystemIntegration() async throws {
        let integration = MacPlayerSystemIntegration()
        defer { integration.stop() }
        let player = MacPlayerFakePlayer()
        let model = MacPlayerModel(
            player: player,
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: integration
        )
        defer { model.tearDown() }
        await model.loadOffline(
            item: MediaItem(id: "offline", libraryId: "downloads", title: "Offline", favorited: false),
            localURL: URL(fileURLWithPath: "/dev/null")
        )
        #expect(integration.isRunning)
        await model.engine.handle(.itemStatus(.failed, message: "decode failed"))
        guard case .failed = model.phase else {
            Issue.record("Expected failed phase")
            return
        }
        model.phaseDidChange(model.phase)
        #expect(!integration.isRunning)
    }

    @Test("route dismissal and reset finish an adopted window controller")
    func routeCleanupRestoresWindow() throws {
        let keyWindowIsolation = MacPlayerKeyWindowIsolation()
        defer { keyWindowIsolation.restore() }
        #expect(keyWindowIsolation.isIsolated)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let initial = MacPlayerFirstResponder(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let other = MacPlayerFirstResponder(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
        container.addSubview(initial)
        container.addSubview(other)
        window.contentView = container
        let toolbar = NSToolbar(identifier: "mac-player-route-test")
        window.toolbar = toolbar
        toolbar.isVisible = true
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = false
        let originalBackground = NSColor(MarinerPalette.background)
        window.backgroundColor = originalBackground
        window.collectionBehavior = []
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(window.makeFirstResponder(initial))

        let route = MacPlayerRoute()
        let item = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            favorited: false
        )
        route.play(item)
        let first = try #require(route.presentation)
        first.windowController.attach(window: window)
        #expect(!toolbar.isVisible)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(window.makeFirstResponder(other))
        route.dismiss()
        #expect(route.presentation == nil)
        #expect(toolbar.isVisible)
        #expect(window.titleVisibility == .visible)
        #expect(!window.titlebarAppearsTransparent)
        #expect(window.backgroundColor?.isEqual(originalBackground) == true)
        #expect(window.collectionBehavior == [])
        #expect(window.firstResponder === initial)

        route.play(item)
        let second = try #require(route.presentation)
        second.windowController.attach(window: window)
        #expect(!toolbar.isVisible)
        route.playOffline(itemId: "m1", downloadID: "d1")
        #expect(toolbar.isVisible)
        #expect(window.collectionBehavior == [])
        let third = try #require(route.presentation)
        third.windowController.attach(window: window)
        #expect(!toolbar.isVisible)
        route.reset()
        #expect(route.presentation == nil)
        #expect(toolbar.isVisible)
        #expect(window.collectionBehavior == [])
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

    @Test("player chrome labels localize volume, full screen and Picture in Picture")
    func chromeLabelsAcrossLocales() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let volume = MacPlayerChromeText.volumeLabel(strings)
            #expect(!volume.isEmpty)
            #expect(volume != strings.player.audio)
            #expect(MacPlayerChromeText.volumeValue(strings, percent: 42).contains("42"))
            let enter = MacPlayerChromeText.fullScreenLabel(isFullScreen: false, strings: strings)
            let exit = MacPlayerChromeText.fullScreenLabel(isFullScreen: true, strings: strings)
            #expect(!enter.isEmpty)
            #expect(!exit.isEmpty)
            #expect(enter != exit)
            let pip = MacPlayerChromeText.pictureInPictureLabel(isActive: false, strings: strings)
            let pipExit = MacPlayerChromeText.pictureInPictureLabel(isActive: true, strings: strings)
            #expect(!pip.isEmpty)
            #expect(!pipExit.isEmpty)
            #expect(pip != pipExit)
        }
        let expectedMute: [AppLocale: (mute: String, unmute: String)] = [
            .en: ("Mute", "Unmute"),
            .fr: ("Couper le son", "Rétablir le son"),
            .de: ("Stummschalten", "Ton einschalten"),
            .ar: ("كتم الصوت", "إلغاء كتم الصوت"),
            .es: ("Silenciar", "Activar sonido"),
            .pt: ("Silenciar", "Ativar som"),
        ]
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let mute = MacPlayerChromeText.muteLabel(isMuted: false, strings: strings)
            let unmute = MacPlayerChromeText.muteLabel(isMuted: true, strings: strings)
            #expect(mute == expectedMute[locale]?.mute, "\(locale.rawValue) mute")
            #expect(unmute == expectedMute[locale]?.unmute, "\(locale.rawValue) unmute")
            #expect(mute != unmute)
            #expect(mute != MacPlayerChromeText.volumeLabel(strings))
        }
        let english = AppStrings.forLocale(.en)
        #expect(MacPlayerChromeText.volumeLabel(english) == "Volume")
        #expect(MacPlayerChromeText.muteLabel(isMuted: false, strings: english) == "Mute")
        #expect(MacPlayerChromeText.muteLabel(isMuted: true, strings: english) == "Unmute")
        #expect(MacPlayerChromeText.fullScreenLabel(isFullScreen: false, strings: english) == "Enter full screen")
        #expect(MacPlayerChromeText.fullScreenLabel(isFullScreen: true, strings: english) == "Exit full screen")
        #expect(MacPlayerChromeText.pictureInPictureLabel(isActive: false, strings: english) == "Picture in Picture")
        #expect(MacPlayerChromeText.pictureInPictureLabel(isActive: true, strings: english) == "Exit Picture in Picture")
        #expect(MacPlayerChromeText.volumeSymbolName(percent: 0) == "speaker.slash.fill")
        #expect(MacPlayerChromeText.volumeSymbolName(percent: 25) == "speaker.wave.1.fill")
        #expect(MacPlayerChromeText.volumeSymbolName(percent: 49) == "speaker.wave.1.fill")
        #expect(MacPlayerChromeText.volumeSymbolName(percent: 50) == "speaker.wave.2.fill")
        #expect(MacPlayerChromeText.volumeSymbolName(percent: 75) == "speaker.wave.3.fill")
        #expect(MacPlayerChromeText.volumeSymbolName(percent: 100) == "speaker.wave.3.fill")
        #expect(MacPlayerChromeText.volumeSymbolName(percent: 75, isMuted: true) == "speaker.slash.fill")
        #expect(MacPlayerChromeText.volumeValue(english, percent: 0).contains("0"))
        #expect(
            MacPlayerChromeText.fullScreenSymbolName(isFullScreen: false)
                != MacPlayerChromeText.fullScreenSymbolName(isFullScreen: true)
        )
    }

    @Test("mute control exposes localized action label and toggles from the hosted player chrome")
    func muteControlAccessibilityAndToggle() async throws {
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        let model = MacPlayerModel(
            player: player,
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }
        await model.loadOffline(
            item: MediaItem(id: "m1", libraryId: "movies", title: "Arrival", favorited: false),
            localURL: URL(fileURLWithPath: "/dev/null")
        )
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.player.test:7797"))
        )
        let host = MacPartyHost(
            root: MacPlayerControlsView(
                model: model,
                client: client,
                onClose: {}
            )
            .environment(\.locale, Locale(identifier: "en"))
            .marinerThemeContext(.marinerDark)
            .frame(width: 900, height: 520),
            size: CGSize(width: 900, height: 520)
        )
        defer { host.tearDown() }
        func exact(_ label: String, in snapshot: MacPartyAXSnapshot) -> Bool {
            snapshot.strings.contains(label)
        }
        try await macPlayerWait("player chrome exposes compact mute control") {
            let snapshot = host.accessibilitySnapshot()
            return exact("Mute", in: snapshot) && !exact("Volume", in: snapshot)
        }
        try await host.settle()
        #expect(host.press(label: "Mute"))
        try await macPlayerWait("pressing mute updates the action label and exposes the panel slider") {
            let snapshot = host.accessibilitySnapshot()
            return model.isMuted && exact("Unmute", in: snapshot)
                && exact("Volume", in: snapshot) && !exact("Mute", in: snapshot)
        }
        #expect(model.effectiveVolumePercent == 0)
        #expect(host.press(label: "Unmute"))
        try await macPlayerWait("pressing unmute restores the mute label") {
            let snapshot = host.accessibilitySnapshot()
            return !model.isMuted && exact("Mute", in: snapshot)
                && !exact("Unmute", in: snapshot)
        }
    }

    @Test("native Picture in Picture and AirPlay are capability gated from public APIs")
    func pictureInPictureAndAirPlay() throws {
        #expect(
            MacPlayerSystemCapabilities.supportsPictureInPicture
                == AVPictureInPictureController.isPictureInPictureSupported()
        )
        #expect(MacPlayerSystemCapabilities.supportsAirPlayRoutes)

        let fake = MacPlayerFakePictureInPictureDriver()
        let layer = AVPlayerLayer(player: AVPlayer())
        let supported = MacPictureInPictureController(isSupported: true) { _ in fake }
        supported.attach(layer: layer)
        #expect(supported.isAvailable)
        #expect(!supported.isActive)
        #expect(fake.delegate != nil)
        supported.toggle()
        #expect(fake.startCalls == 1)
        #expect(fake.stopCalls == 0)
        supported.pictureInPictureDidStart()
        #expect(supported.isActive)
        #expect(
            MacPlayerChromeText.pictureInPictureLabel(
                isActive: supported.isActive,
                strings: AppStrings.forLocale(.en)
            ) == "Exit Picture in Picture"
        )
        supported.toggle()
        #expect(fake.stopCalls == 1)
        supported.pictureInPictureDidStop()
        #expect(!supported.isActive)
        fake.isPictureInPictureActive = true
        supported.stop()
        #expect(fake.stopCalls == 2)
        fake.isPictureInPictureActive = false
        supported.pictureInPictureFailed()
        #expect(!supported.isActive)
        supported.detach()
        #expect(!supported.isAvailable)
        #expect(!supported.isActive)
        #expect(fake.delegate == nil)

        let factoryCalls = MacPlayerTestCounter()
        let disabled = MacPictureInPictureController(isSupported: false) { _ in
            factoryCalls.increment()
            return fake
        }
        disabled.attach(layer: layer)
        disabled.toggle()
        #expect(factoryCalls.value == 0)
        #expect(!disabled.isAvailable)
        disabled.detach()

        let unavailable = MacPictureInPictureController(isSupported: true) { _ in nil }
        unavailable.attach(layer: layer)
        #expect(!unavailable.isAvailable)
        unavailable.toggle()
        #expect(fake.startCalls == 1)
        unavailable.detach()

        let picker = AVRoutePickerView()
        let player = AVPlayer()
        MacAirPlayRoutePicker.configure(
            picker,
            player: player,
            label: AppStrings.forLocale(.en).player.airPlay
        )
        #expect(picker.player === player)
        #expect(!picker.isRoutePickerButtonBordered)
        #expect(picker.toolTip == "AirPlay")
        let tint = try #require(picker.routePickerButtonColor(for: .normal).usingColorSpace(.sRGB))
        let expected = try #require(NSColor(MarinerPalette.onMedia).usingColorSpace(.sRGB))
        #expect(abs(tint.redComponent - expected.redComponent) < 0.01)
        #expect(abs(tint.greenComponent - expected.greenComponent) < 0.01)
        #expect(abs(tint.blueComponent - expected.blueComponent) < 0.01)
    }

    @Test("full screen exit keeps its controller alive until focus and collection behavior restore")
    func fullScreenExitRetainsControllerUntilCompletion() async throws {
        let window = MacPlayerSimulatedFullScreenWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let initial = MacPlayerFirstResponder(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let other = MacPlayerFirstResponder(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
        container.addSubview(initial)
        container.addSubview(other)
        window.contentView = container
        window.collectionBehavior = []
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(window.makeFirstResponder(initial))

        var controller: MacPlayerWindowController? = MacPlayerWindowController()
        weak let weakController = controller
        controller?.attach(window: window)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(window.makeFirstResponder(other))
        window.simulatedFullScreen = true
        controller?.finish()
        controller = nil

        #expect(weakController != nil)
        #expect(window.toggleFullScreenCalls == 1)
        NotificationCenter.default.post(
            name: NSWindow.didExitFullScreenNotification,
            object: window
        )
        try await macPlayerWait("full screen exit completion restores window") {
            window.collectionBehavior == [] && window.firstResponder === initial
        }
        #expect(window.collectionBehavior == [])
        #expect(window.firstResponder === initial)
    }

    @Test("M P S shortcuts route once and respect text inputs, modifiers, repeats and sheets")
    func keyboardRoutingRespectsContexts() throws {
        let window = MacPlayerFakeWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        textView.isEditable = true
        let focus = MacPlayerFirstResponder(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        container.addSubview(textView)
        container.addSubview(focus)
        window.contentView = container
        window.orderFrontRegardless()
        defer { window.close() }
        let controller = MacPlayerWindowController()
        controller.attach(window: window, focusView: focus)
        #expect(window.firstResponder === focus)
        var actions: [MacPlayerShortcut] = []
        controller.installKeyMonitor { actions.append($0) }
        defer { controller.finish() }

        for (code, character, expected) in [
            (UInt16(46), "m", MacPlayerShortcut.toggleMute),
            (UInt16(35), "p", .togglePictureInPicture),
            (UInt16(1), "s", .skipMarker),
        ] {
            let event = try macPlayerKeyEvent(window: window, keyCode: code, characters: character)
            #expect(controller.handleKeyEvent(event) == nil)
            #expect(actions.last == expected)
            let beforeRepeat = actions.count
            let repeatEvent = try macPlayerKeyEvent(
                window: window,
                keyCode: code,
                characters: character,
                isRepeat: true
            )
            #expect(controller.handleKeyEvent(repeatEvent) == nil)
            #expect(actions.count == beforeRepeat)
            let modified = try macPlayerKeyEvent(
                window: window,
                keyCode: code,
                characters: character,
                modifiers: [.command]
            )
            #expect(controller.handleKeyEvent(modified) === modified)
        }

        #expect(window.makeFirstResponder(textView))
        #expect(window.firstResponder is NSTextView)
        let typing = try macPlayerKeyEvent(window: window, keyCode: 46, characters: "m")
        #expect(controller.handleKeyEvent(typing) === typing)
        #expect(actions.count == 3)

        let sheetWindow = MacPlayerSheetWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        sheetWindow.isReleasedWhenClosed = false
        sheetWindow.alphaValue = 0
        sheetWindow.orderFrontRegardless()
        defer { sheetWindow.close() }
        let sheetController = MacPlayerWindowController()
        sheetController.attach(window: sheetWindow)
        var sheetActions: [MacPlayerShortcut] = []
        sheetController.installKeyMonitor { sheetActions.append($0) }
        defer { sheetController.finish() }
        let sheetEscape = try macPlayerKeyEvent(
            window: sheetWindow,
            keyCode: 53,
            characters: "\u{1b}"
        )
        #expect(sheetController.handleKeyEvent(sheetEscape) === sheetEscape)
        let sheetMute = try macPlayerKeyEvent(window: sheetWindow, keyCode: 46, characters: "m")
        #expect(sheetController.handleKeyEvent(sheetMute) === sheetMute)
        #expect(sheetActions.isEmpty)
    }

    @Test("Escape exits native full screen before closing the player")
    func escapeExitsFullScreenBeforeClosing() async throws {
        let window = MacPlayerFakeWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.collectionBehavior = []
        window.orderFrontRegardless()
        defer { window.close() }
        let controller = MacPlayerWindowController()
        controller.attach(window: window)
        var actions: [MacPlayerShortcut] = []
        controller.installKeyMonitor { actions.append($0) }
        defer { controller.finish() }

        NotificationCenter.default.post(
            name: NSWindow.didEnterFullScreenNotification,
            object: window
        )
        try await macPlayerWait("full screen state active for escape") {
            controller.isFullScreen
        }
        let escape = try macPlayerKeyEvent(window: window, keyCode: 53, characters: "\u{1b}")
        #expect(controller.handleKeyEvent(escape) == nil)
        #expect(window.toggleFullScreenCalls == 1)
        #expect(actions.isEmpty)
        let repeatedEscape = try macPlayerKeyEvent(
            window: window,
            keyCode: 53,
            characters: "\u{1b}",
            isRepeat: true
        )
        #expect(controller.handleKeyEvent(repeatedEscape) == nil)
        #expect(window.toggleFullScreenCalls == 1)
        #expect(actions.isEmpty)

        NotificationCenter.default.post(
            name: NSWindow.didExitFullScreenNotification,
            object: window
        )
        try await macPlayerWait("full screen state exited for escape") {
            !controller.isFullScreen
        }
        let closeEscape = try macPlayerKeyEvent(window: window, keyCode: 53, characters: "\u{1b}")
        #expect(controller.handleKeyEvent(closeEscape) == nil)
        #expect(window.toggleFullScreenCalls == 1)
        #expect(actions == [.close])
    }

    @Test("full screen control hides shell chrome, tracks native state and restores focus")
    func fullScreenChromeFocusAndEscape() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let initial = MacPlayerFirstResponder(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let focus = MacPlayerFirstResponder(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
        container.addSubview(initial)
        container.addSubview(focus)
        window.contentView = container
        let toolbar = NSToolbar(identifier: "mac-player-test")
        window.toolbar = toolbar
        toolbar.isVisible = true
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = false
        let originalBackground = NSColor(MarinerPalette.background)
        window.backgroundColor = originalBackground
        window.collectionBehavior = []
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(window.makeFirstResponder(initial))
        #expect(window.firstResponder === initial)

        let controller = MacPlayerWindowController()
        controller.attach(window: window, focusView: focus)
        #expect(controller.window === window)
        #expect(controller.fullScreenAvailable)
        #expect(!controller.isFullScreen)
        #expect(!toolbar.isVisible)
        #expect(window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(window.firstResponder === focus)
        #expect(window.backgroundColor?.isEqual(originalBackground) == false)
        controller.attach(window: window, focusView: focus)
        #expect(window.firstResponder === focus)

        var actions: [MacPlayerShortcut] = []
        controller.installKeyMonitor { actions.append($0) }
        let escape = try macPlayerKeyEvent(window: window, keyCode: 53, characters: "\u{1b}")
        #expect(controller.handleKeyEvent(escape) == nil)
        #expect(actions == [.close])
        let fullScreen = try macPlayerKeyEvent(window: window, keyCode: 3, characters: "f")
        #expect(controller.handleKeyEvent(fullScreen) == nil)
        #expect(actions == [.close, .toggleFullScreen])
        let repeated = try macPlayerKeyEvent(
            window: window,
            keyCode: 53,
            characters: "\u{1b}",
            isRepeat: true
        )
        #expect(controller.handleKeyEvent(repeated) == nil)
        #expect(actions == [.close, .toggleFullScreen])
        let modified = try macPlayerKeyEvent(
            window: window,
            keyCode: 3,
            characters: "f",
            modifiers: [.command]
        )
        #expect(controller.handleKeyEvent(modified) === modified)

        let otherWindow = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 200, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        otherWindow.isReleasedWhenClosed = false
        otherWindow.alphaValue = 0
        otherWindow.orderFrontRegardless()
        defer { otherWindow.close() }
        let otherEscape = try macPlayerKeyEvent(
            window: otherWindow,
            keyCode: 53,
            characters: "\u{1b}"
        )
        #expect(controller.handleKeyEvent(otherEscape) === otherEscape)

        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        try await macPlayerWait("full screen state entered") { controller.isFullScreen }
        #expect(
            MacPlayerChromeText.fullScreenLabel(
                isFullScreen: controller.isFullScreen,
                strings: AppStrings.forLocale(.en)
            ) == "Exit full screen"
        )
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        try await macPlayerWait("full screen state exited") { !controller.isFullScreen }

        controller.finish()
        #expect(window.firstResponder === initial)
        #expect(toolbar.isVisible)
        #expect(window.titleVisibility == .visible)
        #expect(!window.titlebarAppearsTransparent)
        #expect(window.backgroundColor?.isEqual(originalBackground) == true)
        #expect(window.collectionBehavior == [])
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        try await Task.sleep(for: .milliseconds(30))
        #expect(!controller.isFullScreen)
    }

    @Test("full screen control invokes the native window toggle and honors unsupported windows")
    func fullScreenNativeToggle() {
        let window = MacPlayerFakeWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 320, height: 200),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.collectionBehavior = []
        let controller = MacPlayerWindowController()
        controller.attach(window: window)
        #expect(controller.fullScreenAvailable)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        controller.toggleFullScreen()
        controller.toggleFullScreen()
        #expect(window.toggleFullScreenCalls == 2)
        #expect(!controller.isFullScreen)
        controller.finish()
        #expect(window.collectionBehavior == [])

        let disallowed = MacPlayerFakeWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 320, height: 200),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        disallowed.isReleasedWhenClosed = false
        disallowed.alphaValue = 0
        disallowed.collectionBehavior = [.fullScreenNone]
        let disabled = MacPlayerWindowController()
        disabled.attach(window: disallowed)
        #expect(!disabled.fullScreenAvailable)
        #expect(!disallowed.collectionBehavior.contains(.fullScreenPrimary))
        disabled.toggleFullScreen()
        #expect(disallowed.toggleFullScreenCalls == 0)
        disabled.finish()
        #expect(disallowed.collectionBehavior.contains(.fullScreenNone))
    }

    @Test("focused native controls win Space and arrows over player transport shortcuts")
    func focusedControlsWinKeysOverTransportShortcuts() throws {
        let window = MacPlayerFakeWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let initial = MacPlayerFirstResponder(frame: NSRect(x: 0, y: 0, width: 80, height: 40))
        let focus = MacPlayerFirstResponder(frame: NSRect(x: 80, y: 0, width: 80, height: 40))
        let target = MacPlayerControlTarget()
        let button = NSButton(
            title: "Close",
            target: target,
            action: #selector(MacPlayerControlTarget.press(_:))
        )
        button.frame = NSRect(x: 0, y: 80, width: 120, height: 32)
        let slider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
        slider.frame = NSRect(x: 140, y: 80, width: 180, height: 28)
        for view in [initial, focus, button, slider] {
            container.addSubview(view)
        }
        window.contentView = container
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(window.makeFirstResponder(initial))

        let controller = MacPlayerWindowController()
        controller.attach(window: window, focusView: focus)
        #expect(window.firstResponder === focus)
        var actions: [MacPlayerShortcut] = []
        controller.installKeyMonitor { actions.append($0) }
        defer { controller.finish() }

        let surfaceSpace = try macPlayerKeyEvent(window: window, keyCode: 49, characters: " ")
        #expect(controller.handleKeyEvent(surfaceSpace) == nil)
        #expect(actions == [.togglePlayback])
        let surfaceArrow = try macPlayerKeyEvent(window: window, keyCode: 124, characters: "\u{F703}")
        #expect(controller.handleKeyEvent(surfaceArrow) == nil)
        #expect(actions.last == .seekForward(seconds: 10))
        actions.removeAll()

        let commandSpace = try macPlayerKeyEvent(
            window: window,
            keyCode: 49,
            characters: " ",
            modifiers: [.command]
        )
        #expect(controller.handleKeyEvent(commandSpace) === commandSpace)
        #expect(actions.isEmpty)

        #expect(window.makeFirstResponder(button))
        let buttonSpace = try macPlayerKeyEvent(window: window, keyCode: 49, characters: " ")
        let returnedButtonSpace = controller.handleKeyEvent(buttonSpace)
        #expect(returnedButtonSpace === buttonSpace)
        #expect(actions.isEmpty)
        window.sendEvent(buttonSpace)
        #expect(target.clickCount == 1)
        #expect(actions.isEmpty)

        #expect(window.makeFirstResponder(slider))
        let before = slider.doubleValue
        let sliderArrow = try macPlayerKeyEvent(window: window, keyCode: 124, characters: "\u{F703}")
        let returnedSliderArrow = controller.handleKeyEvent(sliderArrow)
        #expect(returnedSliderArrow === sliderArrow)
        #expect(actions.isEmpty)
        window.sendEvent(sliderArrow)
        #expect(slider.doubleValue > before)
        #expect(actions.isEmpty)

        let upArrow = try macPlayerKeyEvent(window: window, keyCode: 126, characters: "\u{F700}")
        #expect(controller.handleKeyEvent(upArrow) === upArrow)
        let leftArrow = try macPlayerKeyEvent(window: window, keyCode: 123, characters: "\u{F702}")
        #expect(controller.handleKeyEvent(leftArrow) === leftArrow)
        #expect(actions.isEmpty)
    }

    @Test("player window bridge claims focus once and preserves focused controls across updates")
    func bridgeUpdatesPreserveFocus() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 280),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 280))
        let initial = MacPlayerFirstResponder(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        let button = NSButton(title: "Action", target: nil, action: nil)
        button.frame = NSRect(x: 0, y: 60, width: 120, height: 32)
        container.addSubview(initial)
        container.addSubview(button)
        window.contentView = container
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(window.makeFirstResponder(initial))
        #expect(window.firstResponder === initial)

        let controller = MacPlayerWindowController()
        defer { controller.finish() }
        let counter = MacPlayerBridgeUpdateCounter()
        var revision = 0
        let hosting = NSHostingView(
            rootView: MacPlayerBridgeProbe(
                controller: controller,
                counter: counter,
                revision: revision
            )
            .frame(width: 40, height: 40)
        )
        hosting.frame = NSRect(x: 0, y: 120, width: 40, height: 40)
        container.addSubview(hosting)
        container.layoutSubtreeIfNeeded()
        try await macPlayerWait("bridge mounted in player window") {
            controller.window === window && counter.value >= 1
        }
        let bridge = window.firstResponder as? MacPlayerWindowBridge.BridgeView
        #expect(bridge != nil)
        #expect(window.firstResponder === bridge)
        #expect(window.firstResponder !== initial)

        func updateBridge() {
            revision += 1
            hosting.rootView = MacPlayerBridgeProbe(
                controller: controller,
                counter: counter,
                revision: revision
            )
            .frame(width: 40, height: 40)
            hosting.layoutSubtreeIfNeeded()
        }
        #expect(window.makeFirstResponder(button))
        let buttonUpdates = counter.value
        updateBridge()
        try await macPlayerWait("bridge updates after control focus") {
            counter.value > buttonUpdates
        }
        #expect(window.firstResponder === button)

        if let bridge {
            #expect(bridge.acceptsFirstResponder)
            let currentBridge = try #require(findBridge(in: hosting))
            controller.attach(window: window, focusView: currentBridge)
            controller.attach(window: window, focusView: currentBridge)
            #expect(window.firstResponder === button)

            let controlUpdates = counter.value
            updateBridge()
            try await macPlayerWait("bridge updates preserve focused control") {
                counter.value > controlUpdates
            }
            #expect(window.firstResponder === button)
        }
    }

    private func findBridge(in view: NSView) -> MacPlayerWindowBridge.BridgeView? {
        if let bridge = view as? MacPlayerWindowBridge.BridgeView {
            return bridge
        }
        for subview in view.subviews {
            if let bridge = findBridge(in: subview) {
                return bridge
            }
        }
        return nil
    }

    @Test("replacement player inherits full-screen ownership and restores shell state on final close")
    func replacementInheritsFullScreenOwnership() async throws {
        let window = MacPlayerSimulatedFullScreenWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let initial = MacPlayerFirstResponder(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let focusA = MacPlayerFirstResponder(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
        let focusB = MacPlayerFirstResponder(frame: NSRect(x: 200, y: 0, width: 100, height: 100))
        for view in [initial, focusA, focusB] {
            container.addSubview(view)
        }
        window.contentView = container
        let toolbar = NSToolbar(identifier: "mac-player-successor-test")
        window.toolbar = toolbar
        toolbar.isVisible = true
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = false
        window.collectionBehavior = []
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(window.makeFirstResponder(initial))

        let first = MacPlayerWindowController()
        first.attach(window: window, focusView: focusA)
        #expect(window.firstResponder === focusA)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        window.simulatedFullScreen = true
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        try await macPlayerWait("first player enters simulated full screen") { first.isFullScreen }
        first.finish()
        #expect(window.toggleFullScreenCalls == 1)
        #expect(toolbar.isVisible)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))

        let second = MacPlayerWindowController()
        second.attach(window: window, focusView: focusB)
        #expect(window.firstResponder === focusB)
        #expect(second.fullScreenAvailable)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(!toolbar.isVisible)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        try await Task.sleep(for: .milliseconds(60))
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(second.fullScreenAvailable)
        #expect(window.firstResponder === focusB)
        #expect(window.toggleFullScreenCalls == 1)

        second.finish()
        #expect(window.collectionBehavior == [])
        #expect(window.firstResponder === initial)
        #expect(toolbar.isVisible)
        #expect(window.toggleFullScreenCalls == 1)
    }

    @Test("replacement fences late full-screen exit fallback timers")
    func replacementFencesFullScreenFallback() async throws {
        let window = MacPlayerSimulatedFullScreenWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let initial = MacPlayerFirstResponder(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let focusA = MacPlayerFirstResponder(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
        let focusB = MacPlayerFirstResponder(frame: NSRect(x: 200, y: 0, width: 100, height: 100))
        for view in [initial, focusA, focusB] {
            container.addSubview(view)
        }
        window.contentView = container
        window.collectionBehavior = []
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(window.makeFirstResponder(initial))

        let first = MacPlayerWindowController()
        first.attach(window: window, focusView: focusA)
        window.simulatedFullScreen = true
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        try await macPlayerWait("first player enters simulated full screen") { first.isFullScreen }
        first.finish()
        #expect(window.toggleFullScreenCalls == 1)

        let second = MacPlayerWindowController()
        second.attach(window: window, focusView: focusB)
        #expect(window.firstResponder === focusB)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))

        try await Task.sleep(for: .milliseconds(2400))
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(second.fullScreenAvailable)
        #expect(window.firstResponder === focusB)
        #expect(window.toggleFullScreenCalls == 1)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        try await Task.sleep(for: .milliseconds(40))
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(window.firstResponder === focusB)

        second.finish()
        #expect(window.collectionBehavior == [])
        #expect(window.firstResponder === initial)
    }

    @Test("trickplay preview crops manifest frames and bounds decoding, cache and dedupe")
    func trickplayCropAndLoader() async throws {
        let png = try macPlayerPNGData(width: 64, height: 18)
        let manifest = TrickplayManifest(
            spriteUrl: "/api/v1/items/m1/trickplay/sprite.jpg",
            thumbWidth: 32,
            thumbHeight: 18,
            tileColumns: 2,
            tileRows: 1,
            intervalSeconds: 10,
            frameCount: 2,
            frames: [
                TrickplayFrame(t: 0, x: 0, y: 0),
                TrickplayFrame(t: 10, x: 32, y: 0),
            ]
        )
        let namespace = UUID()
        let loader = MacTrickplaySpriteLoader()
        let key = MacTrickplaySpriteKey(namespace: namespace, path: manifest.spriteUrl)
        let counter = MacPlayerTestCounter()
        let sprite = try #require(try await loader.image(for: key) {
            counter.increment()
            return png
        })
        #expect(sprite.width == 64)
        #expect(sprite.height == 18)
        #expect(counter.value == 1)
        let cached = try #require(try await loader.image(for: key) {
            counter.increment()
            return Data()
        })
        #expect(cached.width == 64)
        #expect(counter.value == 1)

        let early = try #require(
            MacTrickplayPreviewCrop.croppedImage(from: sprite, manifest: manifest, seconds: 0)
        )
        #expect(early.width == 32)
        #expect(early.height == 18)
        let late = try #require(
            MacTrickplayPreviewCrop.croppedImage(from: sprite, manifest: manifest, seconds: 12)
        )
        #expect(late.width == 32)
        #expect(late.height == 18)
        let invalidManifest = TrickplayManifest(
            spriteUrl: manifest.spriteUrl,
            thumbWidth: 32,
            thumbHeight: 18,
            tileColumns: 2,
            tileRows: 1,
            intervalSeconds: 10,
            frameCount: 1,
            frames: [TrickplayFrame(t: 0, x: 40, y: 0)]
        )
        #expect(
            MacTrickplayPreviewCrop.croppedImage(
                from: sprite,
                manifest: invalidManifest,
                seconds: 0
            ) == nil
        )

        let payloadLimited = MacTrickplaySpriteLoader(maxPayloadBytes: 16)
        #expect(try await payloadLimited.image(
            for: MacTrickplaySpriteKey(namespace: namespace, path: "/payload")
        ) { png } == nil)
        let pixelLimited = MacTrickplaySpriteLoader(maxDecodedPixels: 100)
        #expect(try await pixelLimited.image(
            for: MacTrickplaySpriteKey(namespace: namespace, path: "/pixels")
        ) { png } == nil)
        let invalidData = MacTrickplaySpriteLoader()
        #expect(try await invalidData.image(
            for: MacTrickplaySpriteKey(namespace: namespace, path: "/invalid")
        ) { Data("not an image".utf8) } == nil)

        let tinyCache = MacTrickplaySpriteLoader(cacheCostLimit: 1)
        let tinyKey = MacTrickplaySpriteKey(namespace: namespace, path: "/tiny-cache")
        let tinyCounter = MacPlayerTestCounter()
        let firstTiny = try await tinyCache.image(for: tinyKey) {
            tinyCounter.increment()
            return png
        }
        let secondTiny = try await tinyCache.image(for: tinyKey) {
            tinyCounter.increment()
            return png
        }
        #expect(firstTiny != nil)
        #expect(secondTiny != nil)
        #expect(tinyCounter.value == 2)

        let dedupeCounter = MacPlayerTestCounter()
        let dedupeKey = MacTrickplaySpriteKey(namespace: namespace, path: "/dedupe")
        async let firstConcurrent = loader.image(for: dedupeKey) {
            dedupeCounter.increment()
            try await Task.sleep(for: .milliseconds(50))
            return png
        }
        async let secondConcurrent = loader.image(for: dedupeKey) {
            dedupeCounter.increment()
            try await Task.sleep(for: .milliseconds(50))
            return png
        }
        let concurrent = try await (firstConcurrent, secondConcurrent)
        #expect(concurrent.0 != nil)
        #expect(concurrent.1 != nil)
        #expect(dedupeCounter.value == 1)

        let cancelCounter = MacPlayerTestCounter()
        let cancelKey = MacTrickplaySpriteKey(namespace: namespace, path: "/cancel")
        let task = Task {
            try await loader.image(for: cancelKey) {
                cancelCounter.increment()
                try await Task.sleep(for: .seconds(2))
                return png
            }
        }
        task.cancel()
        let cancelled = try await task.value
        #expect(cancelled == nil)
    }

    @Test("trickplay sprite errors expire auth and cancelled waiters keep shared fetches alive")
    func trickplaySpriteErrorsAndSharedWaiters() async throws {
        let png = try macPlayerPNGData(width: 64, height: 18)
        let namespace = UUID()
        let loader = MacTrickplaySpriteLoader()
        let key = MacTrickplaySpriteKey(namespace: namespace, path: "/shared-waiters")
        let gate = MacPlayerAsyncGate()
        defer { gate.open() }
        let calls = MacPlayerTestCounter()
        let firstFinished = MacPlayerTestCounter()
        let first = Task { () -> CGImage? in
            let image = try await loader.image(for: key) {
                calls.increment()
                await gate.wait()
                return png
            }
            firstFinished.increment()
            return image
        }
        try await macPlayerWait("shared sprite fetch started") { calls.value == 1 }
        let second = Task { () -> CGImage? in
            try await loader.image(for: key) {
                calls.increment()
                await gate.wait()
                return png
            }
        }
        try await Task.sleep(for: .milliseconds(40))
        first.cancel()
        var returnedPromptly = false
        do {
            try await macPlayerWait(
                "cancelled waiter returned while shared fetch stays pending",
                timeout: .milliseconds(400)
            ) { firstFinished.value == 1 }
            returnedPromptly = true
        } catch {
            returnedPromptly = false
        }
        gate.open()
        let firstImage = try await first.value
        let secondImage = try await second.value
        #expect(returnedPromptly)
        #expect(firstImage == nil)
        #expect(secondImage != nil)
        #expect(calls.value == 1)

        let retryLoader = MacTrickplaySpriteLoader()
        let retryKey = MacTrickplaySpriteKey(namespace: namespace, path: "/transient")
        let failed = try await retryLoader.image(for: retryKey) {
            throw MarinerError.transport("offline")
        }
        #expect(failed == nil)
        let recovered = try await retryLoader.image(for: retryKey) { png }
        #expect(recovered?.width == 64)

        let stub = MacPlayerStubSession { _ in
            .init(status: 401, json: #"{"code":"unauthorized","message":"Session expired"}"#)
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.player.test:7797")),
            token: "viewer-token",
            session: stub.session
        )
        let manifest = TrickplayManifest(
            spriteUrl: "/api/v1/items/m1/trickplay/sprite.jpg",
            thumbWidth: 32,
            thumbHeight: 18,
            tileColumns: 2,
            tileRows: 1,
            intervalSeconds: 10,
            frameCount: 1,
            frames: [TrickplayFrame(t: 0, x: 0, y: 0)]
        )
        let authKey = MacTrickplaySpriteKey(
            namespace: client.cacheNamespace,
            path: manifest.spriteUrl
        )
        var sawUnauthorized = false
        do {
            _ = try await loader.image(for: authKey) {
                try await client.trickplaySpriteData(path: manifest.spriteUrl)
            }
        } catch MarinerError.unauthorized {
            sawUnauthorized = true
        }
        #expect(sawUnauthorized)

        let notified = MacPlayerTestCounter()
        let preview = MacTrickplayPreviewView(
            manifest: manifest,
            client: client,
            seconds: 0,
            loader: MacTrickplaySpriteLoader(),
            onUnauthorized: { notified.increment() }
        )
        .frame(width: 160, height: 90)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 160, height: 90),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let hosting = NSHostingView(rootView: preview)
        hosting.frame = NSRect(x: 0, y: 0, width: 160, height: 90)
        window.contentView = hosting
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        try await macPlayerWait("trickplay preview reports sprite 401") { notified.value == 1 }
        #expect(notified.value == 1)
    }
}

// MARK: - Real local AVPlayer

@Suite("Mac player real local AVPlayer", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct MacPlayerLocalPlaybackTests {
    @Test("Real video waits for a new display layer across replacement and unavailable teardown")
    func firstFrameReplacement() async throws {
        let urls = try await StartupVideoFixture.writePair()
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        let model = MacPlayerModel()
        defer { model.tearDown() }
        let player = try #require(model.avPlayer)
        func hostSurface() -> MacPartyHost<MacPlayerSurfaceView> {
            MacPartyHost(
                root: MacPlayerSurfaceView(player: player, pictureInPicture: nil) { layer in
                    model.observeDisplay(layer)
                },
                size: CGSize(width: 320, height: 180)
            )
        }
        let first = hostSurface()
        await model.loadOffline(
            item: MediaItem(id: "first", libraryId: "downloads", title: "First", favorited: false),
            localURL: urls[0]
        )
        try await macPlayerWait("initial video output", timeout: .seconds(10)) {
            model.startup.hasOutput && model.presentationPhase == .ready
        }
        let previous = try #require(player.currentItem)
        first.tearDown()
        await model.loadOffline(
            item: MediaItem(id: "second", libraryId: "downloads", title: "Second", favorited: false),
            localURL: urls[1]
        )
        #expect(player.currentItem !== previous)
        #expect(!model.startup.hasOutput)
        #expect(model.presentationPhase == .loading)
        let session = MacPlayerSession(
            request: .online(try #require(model.item)),
            windowController: MacPlayerWindowController(),
            model: model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        defer { session.finish() }
        try #require(session.minimize())
        let second = MacPartyHost(
            root: MacMiniPlayerView(playback: session, onExpand: {}, onClose: {}),
            size: CGSize(width: 760, height: 150)
        )
        defer { second.tearDown() }
        try await macPlayerWait("replacement video output", timeout: .seconds(10)) {
            model.startup.hasOutput && model.presentationPhase == .ready
        }
        try #require(session.expand())
        let expanded = hostSurface()
        defer { expanded.tearDown() }
        #expect(model.presentationPhase == .ready)
        model.showOfflineUnavailable()
        #expect(!model.startup.hasOutput)
        #expect(model.presentationPhase == .unavailable(AppLanguage.strings.player.offlineCopyUnavailable))
        model.tearDown()
        #expect(!model.startup.hasOutput)
    }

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
        try await macPlayerWait("audio-only output clears startup without a video layer") {
            model.startup.hasOutput && model.presentationPhase == .ready
        }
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

    @Test("local playback and AVPlayerLayer survive full-screen presentation state changes")
    func playbackSurvivesFullScreenStateChanges() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence(to: url)
        let item = MediaItem(
            id: "local-full-screen",
            libraryId: "downloads",
            title: "Local Full Screen",
            favorited: false
        )
        let model = MacPlayerModel()
        defer { model.tearDown() }
        await model.loadOffline(item: item, localURL: url)
        try await macPlayerWait("local player ready before full screen", timeout: .seconds(6)) {
            model.phase == .ready
        }
        let player = try #require(model.avPlayer)
        let surface = MacPlayerSurfaceNSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        surface.setPlayer(player)
        let layer = try #require(surface.playerLayer)
        let pictureInPicture = MacPictureInPictureController()
        pictureInPicture.attach(layer: layer)
        #expect(pictureInPicture.isAvailable == pictureInPicture.isSupported)
        if pictureInPicture.isSupported {
            #expect(pictureInPicture.isAvailable)
        }

        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        container.addSubview(surface)
        window.contentView = container
        window.orderFrontRegardless()
        defer { window.close() }

        let controller = MacPlayerWindowController()
        controller.attach(window: window)
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        try await macPlayerWait("full screen state while playing") { controller.isFullScreen }
        #expect(model.avPlayer === player)
        #expect(surface.playerLayer === layer)
        #expect(layer.player === player)
        #expect(model.phase == .ready)
        #expect(!model.engine.isTornDown)
        #expect(!model.usedOnlineService)

        surface.frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
        surface.layoutSubtreeIfNeeded()
        #expect(surface.playerLayer === layer)
        #expect(layer.player === player)
        #expect(model.phase == .ready)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        try await macPlayerWait("full screen state exited while playing") { !controller.isFullScreen }
        #expect(model.avPlayer === player)
        #expect(layer.player === player)
        #expect(model.phase == .ready)
        #expect(!model.engine.isTornDown)

        controller.finish()
        pictureInPicture.detach()
        #expect(!pictureInPicture.isAvailable)
        await model.finishSession()?.value
        #expect(model.engine.isTornDown)
    }

    @Test("real local AVPlayer sustains playback to completion and releases its item")
    func realLocalAVPlayerSustainedPlayback() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence(to: url, seconds: 2)
        let item = MediaItem(
            id: "local-sustained",
            libraryId: "downloads",
            title: "Sustained WAV",
            favorited: false
        )
        let model = MacPlayerModel()
        defer { model.tearDown() }
        let clock = ContinuousClock()
        let started = clock.now
        await model.loadOffline(item: item, localURL: url)
        try await macPlayerWait("sustained local AVPlayer ready", timeout: .seconds(6)) {
            model.phase == .ready
        }
        try await macPlayerWait("sustained local AVPlayer advances", timeout: .seconds(4)) {
            model.position > 0.2
        }
        let firstPosition = model.position
        try await Task.sleep(for: .milliseconds(350))
        #expect(model.position > firstPosition)
        try await macPlayerWait("sustained local AVPlayer reaches end", timeout: .seconds(5)) {
            model.didFinish
        }
        let elapsed = started.duration(to: clock.now)
        #expect(elapsed > .seconds(1))
        #expect(model.duration > 1.5)
        #expect(abs(model.position - model.duration) < 0.25)
        #expect(!model.usedOnlineService)
        _ = model.finishSession()
        #expect(model.engine.isTornDown)
        #expect(model.avPlayer?.currentItem == nil)
        #expect(!model.engine.hasPlayerItem)
    }

    @Test("player controls and settings render in dark, light, RTL and Easy Reading")
    func controlsRenderAcrossThemesAndSizes() async throws {
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        player.currentTimeSeconds = 30
        let model = MacPlayerModel(
            player: player,
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }
        await model.loadOffline(
            item: MediaItem(id: "m1", libraryId: "movies", title: "Arrival", favorited: false),
            localURL: URL(fileURLWithPath: "/dev/null")
        )
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeMoved(30))
        #expect(model.phase == .ready)
        #expect(model.duration == 600)

        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.player.test:7797"))
        )
        let light = ThemeSnapshot(
            id: "mariner-light",
            name: "Mariner Light",
            colorScheme: "light",
            layout: ThemeLayout(),
            capabilities: ThemeCapabilities(),
            tokens: ThemeSnapshot.lightTokens
        )
        func render<Content: View>(
            _ view: Content,
            width: CGFloat,
            height: CGFloat,
            theme: ThemeSnapshot,
            locale: AppLocale,
            size: DynamicTypeSize
        ) throws -> CGImage {
            let content = view
                .environment(\.locale, Locale(identifier: locale.rawValue))
                .environment(
                    \.layoutDirection,
                    locale.direction == .rtl ? .rightToLeft : .leftToRight
                )
                .environment(\.dynamicTypeSize, size)
                .marinerThemeContext(theme)
                .frame(width: width, height: height)
                .background(MarinerPalette.surfaceContainerLowest)
            return try macTestRenderImage(content)
        }
        func controls(isFullScreen: Bool) -> MacPlayerControlsView {
            MacPlayerControlsView(
                model: model,
                client: client,
                onClose: {},
                isFullScreen: isFullScreen,
                canShowFullScreen: true,
                onToggleFullScreen: {},
                showsPictureInPicture: true,
                isPictureInPictureActive: false,
                onTogglePictureInPicture: {},
                supportsAirPlay: false
            )
        }

        let darkLarge = try render(
            controls(isFullScreen: false),
            width: 900,
            height: 520,
            theme: .marinerDark,
            locale: .en,
            size: .large
        )
        let lightLarge = try render(
            controls(isFullScreen: true),
            width: 900,
            height: 520,
            theme: light,
            locale: .en,
            size: .large
        )
        let lightRTL = try render(
            controls(isFullScreen: false),
            width: 900,
            height: 520,
            theme: light,
            locale: .ar,
            size: .large
        )
        let lightAccessible = try render(
            controls(isFullScreen: false),
            width: 900,
            height: 620,
            theme: light,
            locale: .ar,
            size: .accessibility3
        )
        for image in [darkLarge, lightLarge, lightRTL, lightAccessible] {
            #expect(image.width == 900)
            #expect(image.height > 400)
            #expect(macPlayerYellowPlaceholderPixels(in: image) == 0)
        }

        let settings = MacPlayerSettingsView(model: model, client: client)
        let settingsImage = try render(
            settings,
            width: 640,
            height: 720,
            theme: light,
            locale: .ar,
            size: .accessibility2
        )
        #expect(settingsImage.width == 640)
        #expect(settingsImage.height == 720)
        #expect(model.trickplay == nil)
    }
}
