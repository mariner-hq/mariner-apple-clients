import AppKit
import SwiftUI

/// Owns the native window integration for one open player presentation:
/// focus capture and restore, native full-screen toggle, keyboard shortcuts
/// and window-close cleanup. The surface itself never reinstalls playback on
/// resize or full-screen changes.
@MainActor
final class MacPlayerWindowController {
    private(set) weak var window: NSWindow?
    private weak var previousResponder: NSResponder?
    private var wasFullScreen = false
    private var closeObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private var keyHandler: (@MainActor (MacPlayerShortcut) -> Void)?
    private var onWindowClose: (@MainActor () -> Void)?
    private var finished = false

    /// Captures the current key window and focused responder before the shell
    /// is disabled for the player overlay.
    func captureFromKeyWindow() {
        guard !finished, let window = NSApp.keyWindow else { return }
        adopt(window)
    }

    /// Attaches the hosting window when the player view appears (including
    /// offscreen hosts that are not the key window). Repeated calls for the
    /// same window keep the existing observer and responder capture.
    func attach(window: NSWindow?) {
        guard !finished, let window else { return }
        adopt(window)
    }

    private func adopt(_ window: NSWindow) {
        guard !finished else { return }
        if window !== self.window {
            detachWindowObserver()
            self.window = window
            if previousResponder == nil {
                previousResponder = window.firstResponder
            }
            wasFullScreen = window.styleMask.contains(.fullScreen)
        }
        guard closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.windowWillClose()
            }
        }
    }

    func setWindowCloseHandler(_ handler: @escaping @MainActor () -> Void) {
        onWindowClose = handler
    }

    func installKeyMonitor(_ handler: @escaping @MainActor (MacPlayerShortcut) -> Void) {
        removeKeyMonitor()
        keyHandler = handler
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event)
        }
    }

    func toggleFullScreen() {
        guard let window, !finished else { return }
        window.toggleFullScreen(nil)
    }

    /// Ends controller activity, exits full screen only when this player
    /// entered it, and restores the previously focused responder.
    func finish(restoreWindow: Bool = true) {
        guard !finished else { return }
        finished = true
        removeKeyMonitor()
        detachWindowObserver()
        onWindowClose = nil
        let window = self.window
        let responder = previousResponder
        previousResponder = nil
        guard restoreWindow, let window else { return }
        if !wasFullScreen, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        guard let responder, window.firstResponder !== responder else { return }
        window.makeFirstResponder(responder)
        if window.firstResponder !== responder {
            Task { @MainActor in
                guard window.firstResponder !== responder else { return }
                window.makeFirstResponder(responder)
            }
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard !finished,
              let window,
              event.window === window,
              window.attachedSheet == nil
        else { return event }
        guard let action = MacPlayerKeyboardMap.action(
            keyCode: event.keyCode,
            characters: event.charactersIgnoringModifiers,
            modifiers: event.modifierFlags
        ) else { return event }
        if event.isARepeat,
           action == .togglePlayback || action == .close || action == .toggleFullScreen {
            return nil
        }
        keyHandler?(action)
        return nil
    }

    private func windowWillClose() {
        guard !finished else { return }
        finished = true
        removeKeyMonitor()
        detachWindowObserver()
        let handler = onWindowClose
        onWindowClose = nil
        previousResponder = nil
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

    private func detachWindowObserver() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
    }

    isolated deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
    }
}

/// Zero-size bridge that reports the hosting NSWindow to the controller.
struct MacPlayerWindowBridge: NSViewRepresentable {
    let controller: MacPlayerWindowController

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.controller = controller
    }

    final class BridgeView: NSView {
        weak var controller: MacPlayerWindowController? {
            didSet { controller?.attach(window: window) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            controller?.attach(window: window)
        }
    }
}
