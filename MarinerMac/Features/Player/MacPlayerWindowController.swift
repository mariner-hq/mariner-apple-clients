import AppKit
import MarinerKit
import Observation
import SwiftUI

/// Tracks which player controller owns a shared library window's takeover
/// state, and the original shell window behavior that survives replacement
/// until the final player closes. Window state is main-actor isolated.
@MainActor
private enum MacPlayerWindowOwnership {
    struct Record {
        weak var window: NSWindow?
        weak var owner: MacPlayerWindowController?
        var generation: UInt64
        let baselineCollectionBehavior: NSWindow.CollectionBehavior
        weak var baselineResponder: NSResponder?
    }

    private static var records: [ObjectIdentifier: Record] = [:]
    private static var nextGeneration: UInt64 = 0

    static func claim(_ window: NSWindow, owner: MacPlayerWindowController) -> Record {
        let key = ObjectIdentifier(window)
        records = records.filter { $0.value.window != nil }
        if var existing = records[key], existing.window === window {
            if existing.owner === owner {
                return existing
            }
            existing.owner?.supersedeForReplacement()
            nextGeneration &+= 1
            existing.generation = nextGeneration
            existing.owner = owner
            records[key] = existing
            return existing
        }
        nextGeneration &+= 1
        let record = Record(
            window: window,
            owner: owner,
            generation: nextGeneration,
            baselineCollectionBehavior: window.collectionBehavior,
            baselineResponder: window.firstResponder
        )
        records[key] = record
        return record
    }

    static func record(for window: NSWindow, generation: UInt64) -> Record? {
        guard let record = records[ObjectIdentifier(window)],
              record.window === window,
              record.generation == generation
        else { return nil }
        return record
    }

    static func isCurrentOwner(
        _ owner: MacPlayerWindowController,
        window: NSWindow,
        generation: UInt64
    ) -> Bool {
        record(for: window, generation: generation)?.owner === owner
    }

    static func updateBaselineResponder(
        _ responder: NSResponder?,
        window: NSWindow,
        generation: UInt64
    ) {
        let key = ObjectIdentifier(window)
        guard var record = records[key],
              record.window === window,
              record.generation == generation,
              record.owner != nil
        else { return }
        record.baselineResponder = responder
        records[key] = record
    }

    static func release(window: NSWindow, generation: UInt64) {
        let key = ObjectIdentifier(window)
        guard let record = records[key], record.generation == generation else { return }
        records.removeValue(forKey: key)
    }

    static func isSuperseded(generation: UInt64, window: NSWindow) -> Bool {
        guard let record = records[ObjectIdentifier(window)], record.window === window else {
            return false
        }
        return record.generation != generation
    }
}

/// Owns the native window integration for one open player presentation:
/// focus capture and restore, hidden shell chrome, native full-screen state,
/// keyboard shortcuts and window-close cleanup. The surface itself never
/// reinstalls playback on resize or full-screen changes.
@MainActor
@Observable
final class MacPlayerWindowController {
    private(set) var isFullScreen = false
    private(set) var fullScreenAvailable = true
    @ObservationIgnored private(set) weak var window: NSWindow?
    @ObservationIgnored private var ownershipGeneration: UInt64 = 0
    @ObservationIgnored private var isSuperseded = false
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private weak var previousResponder: NSResponder?
    @ObservationIgnored private weak var focusView: NSView?
    @ObservationIgnored private var focusClaimed = false
    @ObservationIgnored private var wasFullScreen = false
    @ObservationIgnored private var chromeCaptured = false
    @ObservationIgnored private var previousToolbarVisible = true
    @ObservationIgnored private var previousTitleVisibility: NSWindow.TitleVisibility = .visible
    @ObservationIgnored private var previousTitlebarAppearsTransparent = false
    @ObservationIgnored private var previousBackgroundColor: NSColor?
    @ObservationIgnored private var previousCollectionBehavior: NSWindow.CollectionBehavior?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?
    @ObservationIgnored private var fullScreenObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var keyHandler: (@MainActor (MacPlayerShortcut) -> Void)?
    @ObservationIgnored private var onWindowClose: (@MainActor () -> Void)?
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var awaitingFullScreenExit = false
    @ObservationIgnored private var pendingFocusRestore: (window: NSWindow, responder: NSResponder)?
    @ObservationIgnored private var focusRestoreFallback: Task<Void, Never>?

    /// Captures the current key window and focused responder before the shell
    /// is disabled for the player overlay.
    func captureFromKeyWindow() {
        guard !finished, !isSuperseded, !isSuspended, let window = NSApp.keyWindow else { return }
        adopt(window)
    }

    /// Attaches the hosting window when the player view appears (including
    /// offscreen hosts that are not the key window). Repeated calls for the
    /// same window keep the existing observer and responder capture. The
    /// optional focus view becomes first responder once so keyboard input
    /// never lands in the hidden shell without stealing later control focus.
    func attach(window: NSWindow?, focusView: NSView? = nil) {
        guard !finished, !isSuperseded, !isSuspended, let window else { return }
        adopt(window)
        if let focusView {
            self.focusView = focusView
        }
        claimFocusIfNeeded(in: window)
    }

    /// Releases full-player window ownership while a playback session stays
    /// alive in the mini-player: removes the player key monitor, restores the
    /// shell toolbar/titlebar chrome and returns focus to the shell. The
    /// window-close observer and close handler stay installed so closing the
    /// library window still tears down a minimized session.
    func suspendFullPresentation() {
        guard !finished, !isSuperseded, !isSuspended else { return }
        isSuspended = true
        removeKeyMonitor()
        focusView = nil
        focusClaimed = false
        let responder = previousResponder
        previousResponder = nil
        restoreChromeIfNeeded()
        guard let window else {
            restoreCollectionBehaviorIfNeeded()
            return
        }
        let needsFullScreenExit = !wasFullScreen && window.styleMask.contains(.fullScreen)
        if needsFullScreenExit && fullScreenAvailable {
            awaitingFullScreenExit = true
            if let responder {
                pendingFocusRestore = (window, responder)
            }
            scheduleFocusRestoreFallback()
            window.toggleFullScreen(nil)
            return
        }
        restoreCollectionBehaviorIfNeeded()
        if let responder {
            restoreFocus(responder, in: window)
        }
    }

    /// Reclaims the library window when the session expands back to the full
    /// player overlay. Captures the shell's current focus as the new restore
    /// target and reapplies the player window chrome.
    func resumeFullPresentation() {
        guard !finished, !isSuperseded, isSuspended else { return }
        isSuspended = false
        if awaitingFullScreenExit {
            awaitingFullScreenExit = false
            focusRestoreFallback?.cancel()
            focusRestoreFallback = nil
            pendingFocusRestore = nil
            restoreCollectionBehaviorIfNeeded()
        }
        if let window {
            previousResponder = window.firstResponder
            updateBaselineResponder(window)
            configureFullTakeover(window, capturesFullScreenOrigin: false)
        } else {
            captureFromKeyWindow()
        }
    }

    private func adopt(_ window: NSWindow) {
        guard !finished, !isSuperseded else { return }
        if window !== self.window {
            if let oldWindow = self.window {
                restoreChromeIfNeeded()
                restoreCollectionBehaviorIfNeeded()
                detachWindowObservers()
                releaseOwnership(for: oldWindow)
            }
            previousResponder = nil
            previousCollectionBehavior = nil
            let record = MacPlayerWindowOwnership.claim(window, owner: self)
            ownershipGeneration = record.generation
            self.window = window
            observeWindow(window)
            configureFullTakeover(window, capturesFullScreenOrigin: true)
        }
    }

    private func configureFullTakeover(_ window: NSWindow, capturesFullScreenOrigin: Bool) {
        let baseline = MacPlayerWindowOwnership.record(
            for: window,
            generation: ownershipGeneration
        )
        if previousResponder == nil {
            previousResponder = baseline?.baselineResponder ?? window.firstResponder
        }
        updateBaselineResponder(window)
        focusClaimed = false
        if capturesFullScreenOrigin {
            wasFullScreen = window.styleMask.contains(.fullScreen)
        }
        isFullScreen = window.styleMask.contains(.fullScreen)
        captureChromeIfNeeded(window)
        applyChrome(window)
        if previousCollectionBehavior == nil {
            previousCollectionBehavior = baseline?.baselineCollectionBehavior
                ?? window.collectionBehavior
        }
        let disallowsFullScreen = window.collectionBehavior.contains(.fullScreenNone)
            || (baseline?.baselineCollectionBehavior.contains(.fullScreenNone) ?? false)
        fullScreenAvailable = !disallowsFullScreen
        if !disallowsFullScreen,
           !window.collectionBehavior.contains(.fullScreenPrimary),
           !window.collectionBehavior.contains(.fullScreenAuxiliary) {
            window.collectionBehavior.insert(.fullScreenPrimary)
        }
    }

    private func updateBaselineResponder(_ window: NSWindow) {
        guard ownershipGeneration != 0 else { return }
        MacPlayerWindowOwnership.updateBaselineResponder(
            previousResponder,
            window: window,
            generation: ownershipGeneration
        )
    }

    private func releaseOwnership(for window: NSWindow) {
        guard ownershipGeneration != 0 else { return }
        MacPlayerWindowOwnership.release(
            window: window,
            generation: ownershipGeneration
        )
        ownershipGeneration = 0
    }

    /// Relinquishes this window without mutating it when a successor player
    /// adopts the window before an asynchronous full-screen exit finishes.
    fileprivate func supersedeForReplacement() {
        guard !isSuperseded else { return }
        focusRestoreFallback?.cancel()
        focusRestoreFallback = nil
        awaitingFullScreenExit = false
        pendingFocusRestore = nil
        removeKeyMonitor()
        onWindowClose = nil
        focusView = nil
        focusClaimed = false
        detachWindowObservers()
        restoreChromeIfNeeded()
        isSuperseded = true
        finished = true
        previousResponder = nil
        previousCollectionBehavior = nil
        ownershipGeneration = 0
        window = nil
    }

    func setWindowCloseHandler(_ handler: @escaping @MainActor () -> Void) {
        guard !finished, !isSuperseded else { return }
        onWindowClose = handler
    }

    func installKeyMonitor(_ handler: @escaping @MainActor (MacPlayerShortcut) -> Void) {
        guard !finished, !isSuperseded else { return }
        removeKeyMonitor()
        keyHandler = handler
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event)
        }
    }

    /// Toggles the hosting window through AppKit's native full-screen
    /// transition. Playback and presentation identity stay untouched.
    func toggleFullScreen() {
        guard let window, !finished, !isSuperseded, !isSuspended, fullScreenAvailable else {
            return
        }
        window.toggleFullScreen(nil)
    }

    /// Escape exits native full screen before it can close the player.
    /// Returns true when this controller consumed it for the full-screen exit.
    @discardableResult
    func exitFullScreenForEscape() -> Bool {
        guard !finished, !isSuperseded, !isSuspended, let window,
              isFullScreen || window.styleMask.contains(.fullScreen),
              fullScreenAvailable
        else { return false }
        toggleFullScreen()
        return true
    }

    /// Ends controller activity, exits full screen only when this player
    /// entered it, restores the shell window chrome and returns focus to the
    /// previously focused responder.
    func finish(restoreWindow: Bool = true) {
        guard !finished, !isSuperseded else { return }
        finished = true
        removeKeyMonitor()
        detachCloseObserver()
        onWindowClose = nil
        focusView = nil
        let window = self.window
        let responder = previousResponder
        previousResponder = nil
        restoreChromeIfNeeded()
        guard restoreWindow, let window else {
            finishWithoutRestoration()
            return
        }
        if awaitingFullScreenExit {
            if pendingFocusRestore == nil, let responder {
                pendingFocusRestore = (window, responder)
            }
            if focusRestoreFallback == nil {
                scheduleFocusRestoreFallback()
            }
            return
        }
        let needsFullScreenExit = !wasFullScreen && window.styleMask.contains(.fullScreen)
        if needsFullScreenExit && fullScreenAvailable {
            awaitingFullScreenExit = true
            if let responder {
                pendingFocusRestore = (window, responder)
            }
            scheduleFocusRestoreFallback()
            window.toggleFullScreen(nil)
            return
        }
        detachFullScreenObservers()
        restoreCollectionBehaviorIfNeeded()
        if let responder {
            restoreFocus(responder, in: window)
        }
        releaseOwnership(for: window)
    }

    private func finishWithoutRestoration() {
        focusRestoreFallback?.cancel()
        focusRestoreFallback = nil
        awaitingFullScreenExit = false
        pendingFocusRestore = nil
        detachFullScreenObservers()
        restoreCollectionBehaviorIfNeeded()
        if let window {
            releaseOwnership(for: window)
        }
    }

    private func captureChromeIfNeeded(_ window: NSWindow) {
        guard !chromeCaptured else { return }
        previousToolbarVisible = window.toolbar?.isVisible ?? true
        previousTitleVisibility = window.titleVisibility
        previousTitlebarAppearsTransparent = window.titlebarAppearsTransparent
        previousBackgroundColor = window.backgroundColor
        chromeCaptured = true
    }

    private func applyChrome(_ window: NSWindow) {
        window.toolbar?.isVisible = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(MarinerPalette.mediaControlBacking)
    }

    private func restoreChromeIfNeeded() {
        defer { chromeCaptured = false }
        guard chromeCaptured, let window else { return }
        window.toolbar?.isVisible = previousToolbarVisible
        window.titleVisibility = previousTitleVisibility
        window.titlebarAppearsTransparent = previousTitlebarAppearsTransparent
        window.backgroundColor = previousBackgroundColor
    }

    private func restoreCollectionBehaviorIfNeeded() {
        guard let window, let previousCollectionBehavior else { return }
        if window.collectionBehavior != previousCollectionBehavior {
            window.collectionBehavior = previousCollectionBehavior
        }
        self.previousCollectionBehavior = nil
    }

    private func observeWindow(_ window: NSWindow) {
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.windowWillClose()
            }
        }
        let names: [Notification.Name] = [
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
        ]
        fullScreenObservers = names.map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.windowFullScreenChanged(name)
                }
            }
        }
    }

    private func claimFocusIfNeeded(in window: NSWindow) {
        guard !finished, !isSuperseded, !isSuspended, !focusClaimed,
              let focusView, focusView.window === window
        else { return }
        if window.firstResponder !== focusView {
            _ = window.makeFirstResponder(focusView)
        }
        if window.firstResponder === focusView {
            focusClaimed = true
        }
    }

    private func windowFullScreenChanged(_ name: Notification.Name) {
        guard !isSuperseded, let window else { return }
        guard MacPlayerWindowOwnership.isCurrentOwner(
            self,
            window: window,
            generation: ownershipGeneration
        ) else { return }
        if name == NSWindow.didEnterFullScreenNotification {
            isFullScreen = true
        } else if name == NSWindow.didExitFullScreenNotification {
            isFullScreen = false
        }
        if awaitingFullScreenExit, name == NSWindow.didExitFullScreenNotification {
            completeFullScreenExit()
        }
    }

    private func scheduleFocusRestoreFallback() {
        focusRestoreFallback?.cancel()
        // Keep the controller alive until the asynchronous full-screen exit
        // lands or the fallback completes; a successor cancels this task.
        focusRestoreFallback = Task { @MainActor [self] in
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            guard !isSuperseded, awaitingFullScreenExit else { return }
            completeFullScreenExit()
        }
    }

    private func completeFullScreenExit() {
        guard !isSuperseded, awaitingFullScreenExit else { return }
        awaitingFullScreenExit = false
        focusRestoreFallback?.cancel()
        focusRestoreFallback = nil
        detachFullScreenObservers()
        guard let window,
              MacPlayerWindowOwnership.isCurrentOwner(
                  self,
                  window: window,
                  generation: ownershipGeneration
              )
        else {
            pendingFocusRestore = nil
            return
        }
        restoreCollectionBehaviorIfNeeded()
        guard let pending = pendingFocusRestore else {
            releaseOwnership(for: window)
            return
        }
        pendingFocusRestore = nil
        restoreFocus(pending.responder, in: pending.window)
        releaseOwnership(for: window)
    }

    private func restoreFocus(_ responder: NSResponder, in window: NSWindow) {
        guard !isSuperseded else { return }
        guard window.firstResponder !== responder else { return }
        window.makeFirstResponder(responder)
        if window.firstResponder !== responder {
            let generation = ownershipGeneration
            Task { @MainActor [weak window] in
                guard let window, window.firstResponder !== responder else { return }
                guard !MacPlayerWindowOwnership.isSuperseded(
                    generation: generation,
                    window: window
                ) else { return }
                window.makeFirstResponder(responder)
            }
        }
    }

    /// Transport shortcuts belong to the player surface only. Focused native
    /// controls, sliders and SwiftUI focus bridges keep Space and arrows.
    private func playerOwnsKeyboardFocus(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return true }
        if let focusView {
            return responder === focusView
        }
        return responder === window
    }

    func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard !finished, !isSuperseded, !isSuspended,
              let window,
              event.window === window,
              window.attachedSheet == nil,
              playerOwnsKeyboardFocus(in: window)
        else { return event }
        if window.firstResponder is NSTextView || window.firstResponder is NSTextField {
            return event
        }
        guard let action = MacPlayerKeyboardMap.action(
            keyCode: event.keyCode,
            characters: event.charactersIgnoringModifiers,
            modifiers: event.modifierFlags
        ) else { return event }
        if event.isARepeat {
            switch action {
            case .togglePlayback, .close, .toggleFullScreen,
                 .toggleMute, .togglePictureInPicture, .skipMarker:
                return nil
            default:
                break
            }
        }
        if action == .close, exitFullScreenForEscape() {
            return nil
        }
        keyHandler?(action)
        return nil
    }

    private func windowWillClose() {
        guard !finished, !isSuperseded else { return }
        finished = true
        focusRestoreFallback?.cancel()
        focusRestoreFallback = nil
        awaitingFullScreenExit = false
        pendingFocusRestore = nil
        removeKeyMonitor()
        detachWindowObservers()
        let handler = onWindowClose
        onWindowClose = nil
        previousResponder = nil
        focusView = nil
        chromeCaptured = false
        if let window {
            releaseOwnership(for: window)
        }
        window = nil
        handler?()
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        keyHandler = nil
    }

    private func detachCloseObserver() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
    }

    private func detachFullScreenObservers() {
        for observer in fullScreenObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        fullScreenObservers.removeAll()
    }

    private func detachWindowObservers() {
        detachCloseObserver()
        detachFullScreenObservers()
    }

    isolated deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        for observer in fullScreenObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

/// Zero-size bridge that reports the hosting NSWindow to the controller and
/// acts as a focusable responder while the player owns the window.
struct MacPlayerWindowBridge: NSViewRepresentable {
    let controller: MacPlayerWindowController

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.controller = controller
        controller.attach(window: nsView.window, focusView: nsView)
    }

    final class BridgeView: NSView {
        weak var controller: MacPlayerWindowController? {
            didSet {
                controller?.attach(window: window, focusView: self)
            }
        }

        override var acceptsFirstResponder: Bool { true }

        /// The bridge is a transparent focus holder for transport shortcuts
        /// while the player window is already key, not a mouse target. Asking
        /// the panel to become key for clicks makes SwiftUI defer pointer
        /// gestures on non-key windows, swallowing single and double clicks.
        override var needsPanelToBecomeKey: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var focusRingType: NSFocusRingType {
            get { .none }
            set {}
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            controller?.attach(window: window, focusView: self)
        }
    }
}
