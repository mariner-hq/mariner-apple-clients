import AppKit
import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private final class MacPlayerPolishFocusView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor
private final class MacPlayerPolishCounter {
    var value = 0

    func increment() {
        value += 1
    }
}

@MainActor
private func macPolishSoloFixture(
    duration: Double = 600,
    position: Double = 30,
    playing: Bool = true
) async throws -> (model: MacPlayerModel, client: MarinerClient) {
    let player = MacPlayerFakePlayer()
    player.assetDuration = duration
    player.itemDurationSeconds = duration
    player.currentTimeSeconds = position
    let model = MacPlayerModel(
        player: player,
        serviceOverride: MacPlayerFakeService(),
        systemIntegration: nil
    )
    await model.loadOffline(
        item: MediaItem(id: "m1", libraryId: "movies", title: "Arrival", favorited: false),
        localURL: URL(fileURLWithPath: "/dev/null")
    )
    await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
    if duration > 0 {
        await model.engine.handle(.timeMoved(position))
    }
    if playing {
        await model.engine.handle(.timeControl(.playing))
    }
    let client = MarinerClient(
        baseURL: try #require(URL(string: "http://mariner.player.test:7797"))
    )
    return (model, client)
}

@MainActor
private func macPolishSoloHost(
    model: MacPlayerModel,
    client: MarinerClient,
    chrome: MacPlayerChromeVisibility? = nil,
    locale: AppLocale = .en,
    easyReading: Bool = false,
    typeSize: DynamicTypeSize = .large,
    isFullScreen: Bool = false,
    onToggleFullScreen: @escaping () -> Void = {},
    size: CGSize = CGSize(width: 1000, height: 640)
) -> MacPartyHost<AnyView> {
    let root = AnyView(
        ZStack {
            MarinerPalette.surfaceContainerLowest
            MacPlayerControlsView(
                model: model,
                client: client,
                onClose: {},
                isFullScreen: isFullScreen,
                canShowFullScreen: true,
                onToggleFullScreen: onToggleFullScreen,
                chrome: chrome
            )
        }
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .modifier(MacEasyReadingModifier(enabled: easyReading))
        .marinerThemeContext(.marinerDark)
        .environment(\.dynamicTypeSize, typeSize)
        .environment(\.scenePhase, .active)
        .frame(width: size.width, height: size.height)
        .background(MacPlayerWindowBridge(controller: MacPlayerWindowController()))
    )
    return MacPartyHost(root: root, size: size)
}

@Suite("Mac player polish", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacPlayerPolishTests {
    @Test("window bridge keeps keyboard focus out of the hidden shell and restores it on close")
    func windowBridgeFocusRestoration() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 240))
        let initial = MacPlayerPolishFocusView(frame: NSRect(x: 0, y: 0, width: 80, height: 40))
        container.addSubview(initial)
        window.contentView = container
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(window.makeFirstResponder(initial))
        #expect(window.firstResponder === initial)

        let controller = MacPlayerWindowController()
        let hosting = NSHostingView(
            rootView: MacPlayerWindowBridge(controller: controller)
                .frame(width: 20, height: 20)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 20, height: 20)
        container.addSubview(hosting)
        container.layoutSubtreeIfNeeded()
        try await macPlayerWait("bridge clears hidden shell focus") {
            window.firstResponder !== initial
        }
        #expect(controller.window === window)
        controller.finish()
        try await macPlayerWait("bridge restores previous focus on close") {
            window.firstResponder === initial
        }
    }

    @Test("chrome policy hides only while playing with accessibility clear and motion respected")
    func chromePolicy() {
        #expect(MacPlayerChromePolicy.autoHideDelay == .seconds(4))
        #expect(
            MacPlayerChromePolicy.canAutoHide(
                isReady: true,
                isPlaying: true,
                isBuffering: false,
                isScrubbing: false,
                isChromePinned: false,
                isVoiceOverEnabled: false,
                isSwitchControlEnabled: false,
                isSceneActive: true
            )
        )
        let blockedStates: [(Bool, Bool, Bool, Bool, Bool, Bool, Bool, Bool)] = [
            (false, true, false, false, false, false, false, true),
            (true, false, false, false, false, false, false, true),
            (true, true, true, false, false, false, false, true),
            (true, true, false, true, false, false, false, true),
            (true, true, false, false, true, false, false, true),
            (true, true, false, false, false, true, false, true),
            (true, true, false, false, false, false, true, true),
            (true, true, false, false, false, false, false, false),
        ]
        for state in blockedStates {
            #expect(
                !MacPlayerChromePolicy.canAutoHide(
                    isReady: state.0,
                    isPlaying: state.1,
                    isBuffering: state.2,
                    isScrubbing: state.3,
                    isChromePinned: state.4,
                    isVoiceOverEnabled: state.5,
                    isSwitchControlEnabled: state.6,
                    isSceneActive: state.7
                )
            )
        }
        #expect(
            MacPlayerChromePolicy.animation(reduceMotion: true, allowsMotion: true) == nil
        )
        #expect(
            MacPlayerChromePolicy.animation(reduceMotion: false, allowsMotion: false) == nil
        )
        let animation = MacPlayerChromePolicy.animation(
            reduceMotion: false,
            allowsMotion: true
        )
        #expect(animation != nil)
        #expect(!PlayerLoadingView.moves(reduceMotion: true, allowsMotion: true))
        #expect(!PlayerLoadingView.moves(reduceMotion: false, allowsMotion: false))
        #expect(PlayerLoadingView.moves(reduceMotion: false, allowsMotion: true))
    }

    @Test("chrome visibility timer reveals on interaction, throttles pointer activity and stops when pinned")
    func chromeVisibilityLifecycle() async throws {
        let chrome = MacPlayerChromeVisibility(autoHideDelay: .milliseconds(50))
        chrome.setCanAutoHide(true)
        try await macPlayerWait("chrome hides after delay") { chrome.isHidden }
        chrome.noteInteraction()
        #expect(!chrome.isHidden)
        try await macPlayerWait("chrome hides after interaction") { chrome.isHidden }

        chrome.toggle()
        #expect(!chrome.isHidden)
        try await macPlayerWait("chrome hides after toggle reveal") { chrome.isHidden }
        chrome.toggle()
        #expect(!chrome.isHidden)

        chrome.setCanAutoHide(false)
        #expect(!chrome.isHidden)
        try await Task.sleep(for: .milliseconds(80))
        #expect(!chrome.isHidden)
        chrome.toggle()
        #expect(!chrome.isHidden)

        let start = Date(timeIntervalSinceReferenceDate: 100)
        chrome.notePointerActivity(now: start)
        #expect(chrome.lastPointerActivity == start)
        chrome.notePointerActivity(now: start.addingTimeInterval(0.05))
        #expect(chrome.lastPointerActivity == start)
        chrome.notePointerActivity(now: start.addingTimeInterval(0.3))
        #expect(chrome.lastPointerActivity == start.addingTimeInterval(0.3))

        chrome.setCanAutoHide(true)
        try await macPlayerWait("chrome hides after re-enable") { chrome.isHidden }
        chrome.stop()
        #expect(!chrome.isHidden)
        try await Task.sleep(for: .milliseconds(80))
        #expect(!chrome.isHidden)
    }

    @Test("Solo playback waits for output, yields to pause and distinguishes rebuffering")
    func continuousStartup() async throws {
        let (model, _) = try await macPolishSoloFixture(playing: false)
        defer { model.tearDown() }
        #expect(model.phase == .ready)
        #expect(model.presentationPhase == .loading)
        let transport: [MacPlayerShortcut] = [
            .togglePlayback, .seekBackward(seconds: 10), .seekForward(seconds: 10),
            .skipMarker, .togglePictureInPicture,
        ]
        #expect(transport.allSatisfy { !$0.isAvailable(in: model.presentationPhase) })
        #expect(MacPlayerShortcut.close.isAvailable(in: model.presentationPhase))
        #expect(model.loadingPhase == .starting)
        await model.engine.handle(.timeControl(.waitingToPlay))
        #expect(model.presentationPhase == .loading)
        await model.engine.handle(.timeControl(.playing))
        #expect(model.presentationPhase == .loading)
        model.togglePlayback()
        await model.engine.handle(.timeControl(.paused))
        #expect(model.presentationPhase == .ready)
        #expect(MacPlayerShortcut.togglePlayback.isAvailable(in: model.presentationPhase))
        model.togglePlayback()
        #expect(model.presentationPhase == .loading)
        await model.engine.handle(.timeControl(.playing))
        model.startup.update(playing: model.isPlaying, buffering: model.isBuffering, outputReady: true)
        #expect(model.presentationPhase == .ready)
        #expect(transport.allSatisfy { $0.isAvailable(in: model.presentationPhase) })
        await model.engine.handle(.timeControl(.waitingToPlay))
        #expect(model.isBuffering)
        #expect(model.presentationPhase == .ready)
    }

    @Test("branded loading mark localizes preparing and buffering in English and Arabic RTL easy reading")
    func loadingMarkHosted() async throws {
        for (locale, phase) in [
            (AppLocale.en, MacPlayerLoadingPhase.preparing),
            (AppLocale.en, .starting),
            (AppLocale.en, .buffering),
            (.ar, .preparing),
            (.ar, .starting),
            (.ar, .buffering),
        ] {
            let strings = AppStrings.forLocale(locale)
            let expected: String = switch phase {
            case .preparing: strings.player.preparingAccessibility
            case .starting: strings.player.starting
            case .buffering: strings.player.bufferingAccessibility
            }
            let host = MacPartyHost(
                root: ZStack {
                    MarinerPalette.surfaceContainerLowest
                    MacPlayerLoadingMark(
                        phase: phase,
                        compact: phase == .buffering
                    )
                }
                .environment(\.locale, locale.foundationLocale)
                .environment(
                    \.layoutDirection,
                    locale.direction == .rtl ? .rightToLeft : .leftToRight
                )
                .modifier(MacEasyReadingModifier(enabled: true))
                .marinerThemeContext(.marinerDark)
                .environment(\.dynamicTypeSize, .accessibility2)
                .frame(width: 520, height: 320),
                size: CGSize(width: 520, height: 320)
            )
            defer { host.tearDown() }
            try await awaitWait {
                host.accessibilitySnapshot().contains(expected)
            }
            let bitmap = try host.bitmap()
            #expect(bitmap.pixelWidth >= 520)
            #expect(bitmap.pixelHeight >= 320)
            #expect(bitmap.distinctColors >= 6)
        }
    }

    @Test("solo compact volume sits leading in English and Arabic RTL")
    func soloVolumeLeadingPlacement() async throws {
        let fixture = try await macPolishSoloFixture()
        defer { fixture.model.tearDown() }
        let english = hostSolo(
            fixture,
            locale: .en,
            size: CGSize(width: 1000, height: 640)
        )
        defer { english.tearDown() }
        let englishStrings = AppStrings.forLocale(.en)
        try await macPlayerWait("english solo controls visible") {
            english.accessibilitySnapshot().contains(englishStrings.player.mute)
        }
        let englishMute = try #require(english.frame(label: englishStrings.player.mute))
        let englishPause = try #require(english.frame(label: englishStrings.common.pause))
        #expect(englishMute.midX < englishPause.midX)
        let englishSkip = try #require(english.frame(label: englishStrings.player.goBack10))
        #expect(englishMute.midX < englishSkip.midX)
        #expect(english.accessibilitySnapshot().strings.filter { $0 == englishStrings.player.seek }.count == 1)

        let arabic = hostSolo(
            fixture,
            locale: .ar,
            easyReading: true,
            typeSize: .accessibility2,
            size: CGSize(width: 1000, height: 760)
        )
        defer { arabic.tearDown() }
        let arabicStrings = AppStrings.forLocale(.ar)
        try await macPlayerWait("arabic solo controls visible") {
            arabic.accessibilitySnapshot().contains(arabicStrings.player.mute)
        }
        let arabicMute = try #require(arabic.frame(label: arabicStrings.player.mute))
        let arabicPause = try #require(arabic.frame(label: arabicStrings.common.pause))
        #expect(arabicMute.midX > arabicPause.midX)
        let arabicSkip = try #require(arabic.frame(label: arabicStrings.player.goBack10))
        #expect(arabicMute.midX > arabicSkip.midX)
    }

    @Test("compact volume opens an anchored panel with slider and mute reachable by VoiceOver activation")
    func compactVolumeAnchoredPanel() async throws {
        let fixture = try await macPolishSoloFixture()
        defer { fixture.model.tearDown() }
        let host = hostSolo(fixture)
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        let initial = host.accessibilitySnapshot()
        #expect(!initial.contains(strings.player.volume), "\(initial.strings)")
        try await macPlayerWait("compact volume starts closed") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.player.mute)
                && !snapshot.contains(strings.player.volume)
        }
        let buttonFrame = try #require(host.frame(label: strings.player.mute))
        #expect(host.press(label: strings.player.mute))
        try await macPlayerWait("mute activation reveals panel and slider") {
            let snapshot = host.accessibilitySnapshot()
            return fixture.model.isMuted && snapshot.contains(strings.player.unmute)
                && snapshot.contains(strings.player.volume)
        }
        let sliderFrame = try #require(host.frame(label: strings.player.volume))
        #expect(sliderFrame.maxY <= buttonFrame.minY)
        #expect(sliderFrame.midX > buttonFrame.minX - 20)
        #expect(fixture.model.effectiveVolumePercent == 0)
        #expect(host.press(label: strings.player.unmute))
        try await macPlayerWait("unmute restores mute label inside panel") {
            let snapshot = host.accessibilitySnapshot()
            return !fixture.model.isMuted && snapshot.contains(strings.player.mute)
                && !snapshot.contains(strings.player.unmute)
        }
    }

    @Test("solo volume panel clears timeline, time labels and transport across locales, widths and accessibility sizes")
    func soloVolumePanelGeometry() async throws {
        let cases: [(name: String, locale: AppLocale, easyReading: Bool, typeSize: DynamicTypeSize, size: CGSize)] = [
            ("solo-en", .en, false, .large, CGSize(width: 1000, height: 640)),
            ("solo-en-min-window", .en, false, .large, CGSize(width: 760, height: 520)),
            ("solo-en-narrow", .en, false, .large, CGSize(width: 280, height: 480)),
            ("solo-ar-rtl-easy-accessibility", .ar, true, .accessibility2, CGSize(width: 1000, height: 760)),
            ("solo-ar-rtl-compact-accessibility", .ar, true, .accessibility2, CGSize(width: 760, height: 640)),
        ]
        for config in cases {
            try await assertSoloVolumePanelGeometry(config)
        }
    }

    private func assertSoloVolumePanelGeometry(
        _ config: (name: String, locale: AppLocale, easyReading: Bool, typeSize: DynamicTypeSize, size: CGSize)
    ) async throws {
        let fixture = try await macPolishSoloFixture(duration: 600, position: 30, playing: true)
        defer { fixture.model.tearDown() }
        let host = macPolishSoloHost(
            model: fixture.model,
            client: fixture.client,
            locale: config.locale,
            easyReading: config.easyReading,
            typeSize: config.typeSize,
            size: config.size
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(config.locale)
        try await macPlayerWait("\(config.name) controls visible") {
            host.accessibilitySnapshot().contains(strings.player.mute)
        }
        let volumeButtonFrame = try #require(
            host.frame(label: strings.player.mute),
            "\(config.name): missing volume button frame"
        )
        #expect(host.press(label: strings.player.mute), "\(config.name): mute activation failed")
        try await macPlayerWait("\(config.name) volume panel visible") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.player.unmute)
                && snapshot.contains(strings.player.volume)
        }
        try await host.settle()
        try macAssertVolumePanelGeometry(
            host: host,
            strings: strings,
            locale: config.locale,
            elapsedText: MediaFormatting.clockText(seconds: 30),
            totalText: MediaFormatting.clockText(seconds: 600),
            transportLabels: [
                strings.common.pause,
                strings.player.goBack10,
                strings.player.goForward10,
            ],
            volumeButtonFrame: volumeButtonFrame,
            configuration: config.name
        )
    }

    @Test("solo chrome auto-hides while playing, reveals on tap and stays visible while paused")
    func soloChromeAutoHide() async throws {
        let fixture = try await macPolishSoloFixture()
        defer { fixture.model.tearDown() }
        let chrome = MacPlayerChromeVisibility(autoHideDelay: .milliseconds(80))
        let host = hostSolo(fixture, chrome: chrome)
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macPlayerWait("solo chrome starts visible") {
            host.accessibilitySnapshot().contains(strings.player.mute)
        }
        try await macPlayerWait("solo chrome hides while playing", timeout: .seconds(2)) {
            !host.accessibilitySnapshot().contains(strings.player.mute)
        }
        #expect(chrome.isHidden)
        #expect(host.isEnabled(label: strings.player.mute) != true)
        #expect(!host.press(label: strings.player.mute))

        host.click(at: NSPoint(x: 500, y: 320))
        try await macPlayerWait("tap reveals solo chrome") {
            host.accessibilitySnapshot().contains(strings.player.mute)
        }
        #expect(!chrome.isHidden)
        try await macPlayerWait("solo chrome hides again", timeout: .seconds(2)) {
            chrome.isHidden
        }

        await fixture.model.engine.handle(.timeControl(.paused))
        try await macPlayerWait("pause keeps solo chrome visible") {
            host.accessibilitySnapshot().contains(strings.player.mute)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!chrome.isHidden)
        #expect(host.accessibilitySnapshot().contains(strings.player.mute))
    }

    @Test("full screen controls hide while playing, reveal on tap and background double-click toggles full screen")
    func fullScreenAutoHideAndDoubleClick() async throws {
        let fixture = try await macPolishSoloFixture()
        defer { fixture.model.tearDown() }
        let chrome = MacPlayerChromeVisibility(autoHideDelay: .milliseconds(80))
        let counter = MacPlayerPolishCounter()
        let host = hostSolo(
            fixture,
            chrome: chrome,
            isFullScreen: true,
            onToggleFullScreen: { counter.increment() }
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macPlayerWait("full screen controls visible") {
            host.accessibilitySnapshot().contains(strings.player.exitFullScreen)
        }
        try await macPlayerWait("full screen controls hide while playing", timeout: .seconds(2)) {
            !host.accessibilitySnapshot().contains(strings.player.exitFullScreen)
        }
        host.doubleClick(at: NSPoint(x: 500, y: 320))
        try await macPlayerWait("double click toggles full screen") {
            counter.value == 1
        }
        #expect(!chrome.isHidden)
        try await macPlayerWait("double click reveals full screen control") {
            host.accessibilitySnapshot().contains(strings.player.exitFullScreen)
        }
        try await macPlayerWait("full screen controls hide again", timeout: .seconds(2)) {
            chrome.isHidden
        }
    }

    @Test("shared timeline renders one seek bar with plain time values, disabled state and Arabic RTL")
    func sharedTimelineHosted() async throws {
        var seeked: [Double] = []
        let timeline = MacPlayerTimelineView(
            scrubValue: .constant(nil),
            positionSeconds: 30,
            durationSeconds: 600,
            isDisabled: false,
            onSeek: { seeked.append($0) }
        )
        let host = MacPartyHost(
            root: timeline
                .environment(\.locale, AppLocale.en.foundationLocale)
                .marinerThemeContext(.marinerDark)
                .frame(width: 640)
                .background(MarinerPalette.surfaceContainerLowest),
            size: CGSize(width: 640, height: 140)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        let elapsedText = MediaFormatting.clockText(seconds: 30)
        let totalText = MediaFormatting.clockText(seconds: 600)
        try await awaitWait {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.strings.filter { $0 == strings.player.seek }.count == 1
                && snapshot.strings.contains(elapsedText)
                && snapshot.strings.contains(totalText)
        }
        #expect(seeked.isEmpty)
        let seekFrame = try #require(host.frame(label: strings.player.seek))
        #expect(seekFrame.width > 400)

        let disabledHost = MacPartyHost(
            root: MacPlayerTimelineView(
                scrubValue: .constant(nil),
                positionSeconds: 0,
                durationSeconds: 0,
                isDisabled: false,
                onSeek: { _ in }
            )
            .environment(\.locale, AppLocale.en.foundationLocale)
            .marinerThemeContext(.marinerDark)
            .frame(width: 640)
            .background(MarinerPalette.surfaceContainerLowest),
            size: CGSize(width: 640, height: 140)
        )
        defer { disabledHost.tearDown() }
        let disabledInitial = disabledHost.accessibilitySnapshot()
        let disabledEnabled = disabledHost.isEnabled(label: strings.player.seek)
        #expect(
            disabledEnabled == false,
            "enabled=\(String(describing: disabledEnabled)) \(disabledInitial.strings)"
        )
        try await awaitWait {
            disabledHost.isEnabled(label: strings.player.seek) == false
        }

        let arabicStrings = AppStrings.forLocale(.ar)
        let arabicHost = MacPartyHost(
            root: MacPlayerTimelineView(
                scrubValue: .constant(nil),
                positionSeconds: 30,
                durationSeconds: 600,
                isDisabled: false,
                onSeek: { _ in }
            )
            .environment(\.locale, AppLocale.ar.foundationLocale)
            .environment(\.layoutDirection, .rightToLeft)
            .modifier(MacEasyReadingModifier(enabled: true))
            .marinerThemeContext(.marinerDark)
            .environment(\.dynamicTypeSize, .accessibility2)
            .frame(width: 640)
            .background(MarinerPalette.surfaceContainerLowest),
            size: CGSize(width: 640, height: 180)
        )
        defer { arabicHost.tearDown() }
        try await awaitWait {
            let snapshot = arabicHost.accessibilitySnapshot()
            return snapshot.strings.filter { $0 == arabicStrings.player.seek }.count == 1
                && snapshot.strings.contains(elapsedText)
                && snapshot.strings.contains(totalText)
        }
        #expect(try host.bitmap().distinctColors >= 4)
    }

    private func hostSolo(
        _ fixture: (model: MacPlayerModel, client: MarinerClient),
        chrome: MacPlayerChromeVisibility? = nil,
        locale: AppLocale = .en,
        easyReading: Bool = false,
        typeSize: DynamicTypeSize = .large,
        isFullScreen: Bool = false,
        onToggleFullScreen: @escaping () -> Void = {},
        size: CGSize = CGSize(width: 1000, height: 640)
    ) -> MacPartyHost<AnyView> {
        macPolishSoloHost(
            model: fixture.model,
            client: fixture.client,
            chrome: chrome,
            locale: locale,
            easyReading: easyReading,
            typeSize: typeSize,
            isFullScreen: isFullScreen,
            onToggleFullScreen: onToggleFullScreen,
            size: size
        )
    }

    private func awaitWait(
        timeout: Duration = .seconds(3),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
