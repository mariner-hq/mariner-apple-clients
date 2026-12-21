import MarinerKit
import Observation
import SwiftUI

/// Shared auto-hide rules for solo and party player chrome. Chrome only fades
/// while ready, playing, not buffering or scrubbing, with no pinned sheet or
/// overlay and while accessibility focus aids do not need persistent controls.
enum MacPlayerChromePolicy {
    static let autoHideDelay: Duration = .seconds(4)
    static let pointerActivityThrottle: TimeInterval = 0.2
    static let fadeDuration: Double = 0.2

    static func canAutoHide(
        isReady: Bool,
        isPlaying: Bool,
        isBuffering: Bool,
        isScrubbing: Bool,
        isChromePinned: Bool,
        isVoiceOverEnabled: Bool,
        isSwitchControlEnabled: Bool,
        isSceneActive: Bool
    ) -> Bool {
        isReady && isPlaying && !isBuffering && !isScrubbing && !isChromePinned
            && !isVoiceOverEnabled && !isSwitchControlEnabled && isSceneActive
    }

    static func animation(reduceMotion: Bool, allowsMotion: Bool) -> Animation? {
        guard allowsMotion, !reduceMotion else { return nil }
        return .easeOut(duration: fadeDuration)
    }
}

/// One auto-hide timer shared by both player surfaces. Interactions reveal
/// chrome and restart the four-second timer; pointer activity is throttled so
/// continuous hover does not churn view updates.
@MainActor
@Observable
final class MacPlayerChromeVisibility {
    private(set) var isHidden = false
    @ObservationIgnored private(set) var canAutoHide = false
    @ObservationIgnored private(set) var lastPointerActivity = Date.distantPast
    @ObservationIgnored private let autoHideDelay: Duration
    @ObservationIgnored private var autoHideTask: Task<Void, Never>?

    init(autoHideDelay: Duration = MacPlayerChromePolicy.autoHideDelay) {
        self.autoHideDelay = autoHideDelay
    }

    func setCanAutoHide(_ allowed: Bool) {
        guard allowed != canAutoHide else { return }
        canAutoHide = allowed
        if allowed {
            if isHidden {
                isHidden = false
            }
            scheduleAutoHide()
        } else {
            cancelAutoHide()
            if isHidden {
                isHidden = false
            }
        }
    }

    func noteInteraction() {
        cancelAutoHide()
        if isHidden {
            isHidden = false
        }
        if canAutoHide {
            scheduleAutoHide()
        }
    }

    func notePointerActivity(now: Date = Date()) {
        guard now.timeIntervalSince(lastPointerActivity) > MacPlayerChromePolicy.pointerActivityThrottle
        else { return }
        lastPointerActivity = now
        noteInteraction()
    }

    func toggle() {
        guard canAutoHide else {
            noteInteraction()
            return
        }
        cancelAutoHide()
        isHidden.toggle()
        if !isHidden {
            scheduleAutoHide()
        }
    }

    func reveal() {
        noteInteraction()
    }

    func stop() {
        cancelAutoHide()
        canAutoHide = false
        if isHidden {
            isHidden = false
        }
    }

    private func scheduleAutoHide() {
        cancelAutoHide()
        guard canAutoHide, !isHidden else { return }
        let delay = autoHideDelay
        autoHideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.canAutoHide, !self.isHidden else { return }
            self.autoHideTask = nil
            self.isHidden = true
        }
    }

    private func cancelAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = nil
    }

    isolated deinit {
        autoHideTask?.cancel()
    }
}

/// Shared full-area chrome surface: a clear hit area toggles or reveals hidden
/// chrome, pointer movement resets the timer, and an optional double-click
/// toggles native full screen. The backdrop is accessibility-hidden so the
/// explicit full-screen button remains the accessible path.
struct MacPlayerChromeSurface<Content: View>: View {
    let visibility: MacPlayerChromeVisibility
    let canAutoHide: Bool
    let onToggleFullScreen: (() -> Void)?
    private let content: (Bool) -> Content

    init(
        visibility: MacPlayerChromeVisibility,
        canAutoHide: Bool,
        onToggleFullScreen: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Bool) -> Content
    ) {
        self.visibility = visibility
        self.canAutoHide = canAutoHide
        self.onToggleFullScreen = onToggleFullScreen
        self.content = content
    }

    private var isChromeHidden: Bool {
        canAutoHide && visibility.isHidden
    }

    var body: some View {
        ZStack {
            if canAutoHide {
                backdrop
            }
            content(isChromeHidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onContinuousHover { phase in
            if case .active = phase {
                visibility.notePointerActivity()
            }
        }
        .onAppear {
            visibility.setCanAutoHide(canAutoHide)
        }
        .onChange(of: canAutoHide) { _, allowed in
            visibility.setCanAutoHide(allowed)
        }
        .onDisappear {
            visibility.stop()
        }
    }

    @ViewBuilder
    private var backdrop: some View {
        let singleTap = TapGesture().onEnded {
            visibility.toggle()
        }
        if let onToggleFullScreen {
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    TapGesture(count: 2)
                        .onEnded { onToggleFullScreen() }
                        .exclusively(before: singleTap)
                )
                .accessibilityHidden(true)
        } else {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    visibility.toggle()
                }
                .accessibilityHidden(true)
        }
    }
}

/// Applies hidden chrome semantics in one place: hidden controls fade out,
/// stop hit-testing, disable keyboard activation and leave the accessibility
/// tree. Reduce Motion skips the fade transition.
private struct MacPlayerChromeHiddenModifier: ViewModifier {
    let isHidden: Bool
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            .disabled(isHidden)
            .accessibilityHidden(isHidden)
            .animation(
                MacPlayerChromePolicy.animation(
                    reduceMotion: reduceMotion,
                    allowsMotion: layout.motion.allowsMotion
                ),
                value: isHidden
            )
    }
}

extension View {
    func macPlayerChromeHidden(_ isHidden: Bool) -> some View {
        modifier(MacPlayerChromeHiddenModifier(isHidden: isHidden))
    }
}
