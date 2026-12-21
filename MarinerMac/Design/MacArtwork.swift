import AppKit
import CoreGraphics
import MarinerKit
import SwiftUI

/// Shared reference between the SwiftUI artwork view and its AppKit layer
/// host. Offscreen cells release the image through this handle without
/// retaining decoded bitmaps in SwiftUI state for every visited lazy cell.
@MainActor
private final class MacArtworkHandle {
    var key: MacArtworkKey?
    var image: CGImage?
}

/// How loaded artwork fills its proposed frame. Fill crops to cover the frame
/// (the default for cards and posters); fit preserves the source aspect ratio,
/// centers the complete image and leaves the matched surface visible around it.
enum MacArtworkContentMode: Sendable, Hashable {
    case fill
    case fit
}

/// Authenticated app artwork framed by its caller. Fill crop is the default;
/// fit renders the complete source image centered inside the proposed frame.
/// Paths resolve through `MarinerClient.fetchImageData`, so relative server
/// routes carry the session credential and third-party artwork stays
/// credential-free. Missing, loading and failed art shows the Port Light mark
/// on the maritime gradient. Callers frame and corner-clip this view; it never
/// assumes a size.
struct MacArtwork: View {
    let client: MarinerClient
    let path: String?
    let contentMode: MacArtworkContentMode
    private let currentKey: MacArtworkKey
    private let loader: MacArtworkLoader
    @State private var handle: MacArtworkHandle
    @State private var loadedKey: MacArtworkKey?
    @State private var loadGeneration = 0
    @Environment(\.marinerLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.macArtworkLoader) private var environmentLoader: MacArtworkLoader?

    @MainActor
    init(
        client: MarinerClient,
        path: String?,
        contentMode: MacArtworkContentMode = .fill,
        loader: MacArtworkLoader = .shared
    ) {
        self.init(
            client: client,
            path: path,
            rendition: .card,
            contentMode: contentMode,
            loader: loader
        )
    }

    @MainActor
    init(
        client: MarinerClient,
        path: String?,
        rendition: MacArtworkRendition,
        contentMode: MacArtworkContentMode = .fill,
        loader: MacArtworkLoader = .shared
    ) {
        self.client = client
        self.path = path
        self.contentMode = contentMode
        self.loader = loader
        let key = MacArtworkKey(
            namespace: client.cacheNamespace,
            path: path?.trimmedNonEmpty ?? "",
            rendition: rendition
        )
        currentKey = key
        let seed = MacArtworkHandle()
        if let cached = loader.cachedImage(for: key) {
            seed.key = key
            seed.image = cached
            _loadedKey = State(initialValue: key)
        } else {
            _loadedKey = State(initialValue: nil)
        }
        _handle = State(initialValue: seed)
    }

    private var activeLoader: MacArtworkLoader {
        environmentLoader ?? loader
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let loadedKey, loadedKey == currentKey {
                    MacArtworkSurface(
                        key: loadedKey,
                        loader: activeLoader,
                        handle: handle,
                        contentMode: contentMode,
                        onNeedsReload: {
                            guard self.loadedKey == currentKey else { return }
                            self.loadedKey = nil
                            self.handle.image = nil
                            self.loadGeneration &+= 1
                        }
                    )
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .transition(.opacity)
                } else {
                    MacArtworkPlaceholder()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .task(id: MacArtworkLoadRequest(key: currentKey, generation: loadGeneration)) {
            await load()
        }
        .onDisappear {
            loadedKey = nil
            handle.key = nil
            handle.image = nil
        }
    }

    @MainActor
    private func load() async {
        guard !Task.isCancelled else { return }
        let key = currentKey
        if handle.key != key {
            handle.key = nil
            handle.image = nil
        }
        if loadedKey != key {
            loadedKey = nil
        }
        guard let path = path?.trimmedNonEmpty else { return }
        guard loadedKey != key else { return }
        let imageLoader = activeLoader
        if let cached = imageLoader.cachedImage(for: key) {
            handle.key = key
            handle.image = cached
            loadedKey = key
            return
        }
        let loaded = await imageLoader.image(
            for: key,
            path: path,
            client: client
        )
        guard !Task.isCancelled, key == currentKey else { return }
        let animate = layout.motion.allowsMotion && !reduceMotion
        withAnimation(animate ? .easeOut(duration: 0.22) : nil) {
            guard let loaded else {
                handle.key = nil
                handle.image = nil
                loadedKey = nil
                return
            }
            handle.key = key
            handle.image = loaded
            loadedKey = key
        }
    }
}

private struct MacArtworkLoadRequest: Hashable {
    let key: MacArtworkKey
    let generation: Int
}

private struct MacArtworkSurface: NSViewRepresentable {
    let key: MacArtworkKey
    let loader: MacArtworkLoader
    let handle: MacArtworkHandle
    let contentMode: MacArtworkContentMode
    let onNeedsReload: @MainActor () -> Void

    func makeNSView(context: Context) -> MacArtworkLayerView {
        let view = MacArtworkLayerView()
        view.apply(
            key: key,
            loader: loader,
            handle: handle,
            contentMode: contentMode,
            onNeedsReload: onNeedsReload
        )
        return view
    }

    func updateNSView(_ nsView: MacArtworkLayerView, context: Context) {
        nsView.apply(
            key: key,
            loader: loader,
            handle: handle,
            contentMode: contentMode,
            onNeedsReload: onNeedsReload
        )
    }

    static func dismantleNSView(_ nsView: MacArtworkLayerView, coordinator: ()) {
        nsView.tearDown()
    }
}

/// One main-actor observer fans clip-view scroll notifications to the artwork
/// layers registered with that clip. Each layer checks `visibleRect` instead
/// of subscribing to every ancestor clip or walking the view tree on every
/// scroll event.
@MainActor
private final class MacArtworkViewportCoordinator: NSObject {
    static let shared = MacArtworkViewportCoordinator()

    private struct WeakArtworkView {
        weak var view: MacArtworkLayerView?
    }

    private struct ClipEntry {
        weak var clip: NSClipView?
        var views: [WeakArtworkView]
    }

    private var entries: [ObjectIdentifier: ClipEntry] = [:]

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: nil
        )
    }

    func register(view: MacArtworkLayerView, clips: [NSClipView]) {
        pruneEmptyEntries()
        for clip in clips {
            clip.postsBoundsChangedNotifications = true
            let id = ObjectIdentifier(clip)
            var entry = entries[id] ?? ClipEntry(clip: clip, views: [])
            entry.clip = clip
            entry.views.removeAll { $0.view == nil || $0.view === view }
            entry.views.append(WeakArtworkView(view: view))
            entries[id] = entry
        }
    }

    func unregister(view: MacArtworkLayerView) {
        for (id, var entry) in entries {
            entry.views.removeAll { $0.view == nil || $0.view === view }
            entries[id] = entry.views.isEmpty ? nil : entry
        }
    }

    @objc private func clipBoundsDidChange(_ notification: Notification) {
        guard let clip = notification.object as? NSClipView else { return }
        let id = ObjectIdentifier(clip)
        guard var entry = entries[id] else { return }
        let liveViews = entry.views.compactMap(\.view)
        entry.views = liveViews.map { WeakArtworkView(view: $0) }
        entries[id] = entry.views.isEmpty ? nil : entry
        for view in liveViews {
            view.viewportVisibilityMayHaveChanged()
        }
    }

    private func pruneEmptyEntries() {
        for (id, var entry) in entries {
            if entry.clip == nil {
                entries[id] = nil
                continue
            }
            entry.views.removeAll { $0.view == nil }
            entries[id] = entry.views.isEmpty ? nil : entry
        }
    }
}

/// AppKit layer host for decoded art. The layer owns the rendered bitmap while
/// the view is visible in its enclosing scroll viewports; offscreen layers
/// release their contents and shared image handle and recover from the loader
/// cache or a fenced reload when they become visible again. Decorative art
/// never intercepts pointer hit testing.
@MainActor
private final class MacArtworkLayerView: NSView {
    private var key: MacArtworkKey?
    private var loader: MacArtworkLoader?
    private var handle: MacArtworkHandle?
    private var contentMode: MacArtworkContentMode = .fill
    private var onNeedsReload: (@MainActor () -> Void)?
    private var registeredClipIDs: [ObjectIdentifier] = []
    private var hasBeenInWindow = false
    private var hasReceivedImage = false
    private var reloadRequested = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.contentsGravity = CALayerContentsGravity.resizeAspectFill
        layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
    }

    /// Decorative artwork passes clicks through to the surrounding SwiftUI
    /// card, button or list row.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func apply(
        key: MacArtworkKey,
        loader: MacArtworkLoader,
        handle: MacArtworkHandle,
        contentMode: MacArtworkContentMode,
        onNeedsReload: @escaping @MainActor () -> Void
    ) {
        if self.key != key {
            if let previousKey = self.key, self.handle?.key == previousKey {
                self.handle?.image = nil
            }
            self.key = key
            layer?.contents = nil
            reloadRequested = false
        }
        self.loader = loader
        self.handle = handle
        self.contentMode = contentMode
        self.onNeedsReload = onNeedsReload
        hasReceivedImage = true
        refreshVisibility()
    }

    func tearDown() {
        unregisterFromViewport()
        if let key, handle?.key == key {
            handle?.image = nil
        }
        key = nil
        loader = nil
        handle = nil
        layer?.contents = nil
        onNeedsReload = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            hasBeenInWindow = true
            updateViewportRegistration()
            refreshVisibility()
        } else if hasBeenInWindow {
            unregisterFromViewport()
            releaseDisplayedImage()
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if window != nil {
            updateViewportRegistration()
            refreshVisibility()
        } else if superview == nil, hasBeenInWindow {
            unregisterFromViewport()
            releaseDisplayedImage()
        }
    }

    override func layout() {
        super.layout()
        if window != nil, registeredClipIDs.isEmpty {
            updateViewportRegistration()
        }
        refreshVisibility()
    }

    func viewportVisibilityMayHaveChanged() {
        refreshVisibility()
    }

    private func updateViewportRegistration() {
        let clips = ancestorClipViews()
        let ids = clips.map { ObjectIdentifier($0) }
        if ids != registeredClipIDs {
            unregisterFromViewport()
            if !clips.isEmpty {
                for clip in clips where !clip.postsBoundsChangedNotifications {
                    clip.postsBoundsChangedNotifications = true
                }
                MacArtworkViewportCoordinator.shared.register(view: self, clips: clips)
            }
            registeredClipIDs = ids
        } else {
            for clip in clips where !clip.postsBoundsChangedNotifications {
                clip.postsBoundsChangedNotifications = true
            }
        }
    }

    private func unregisterFromViewport() {
        guard !registeredClipIDs.isEmpty else { return }
        MacArtworkViewportCoordinator.shared.unregister(view: self)
        registeredClipIDs.removeAll()
    }

    private func ancestorClipViews() -> [NSClipView] {
        var clips: [NSClipView] = []
        var ancestor = superview
        while let view = ancestor {
            if let clip = view as? NSClipView {
                clips.append(clip)
            }
            ancestor = view.superview
        }
        return clips
    }

    private func releaseDisplayedImage() {
        layer?.contents = nil
        if let key, handle?.key == key {
            handle?.image = nil
        }
    }

    private func refreshVisibility() {
        guard let key else {
            layer?.contents = nil
            return
        }
        if isVisibleInViewport(), handle?.key == key {
            guard let layer else { return }
            if layer.contents != nil {
                applyGravity(to: layer)
                return
            }
            let resolved = handle?.image ?? loader?.cachedImage(for: key)
            if let resolved {
                reloadRequested = false
                layer.contents = resolved
                applyGravity(to: layer)
            } else if hasReceivedImage, !reloadRequested, let onNeedsReload {
                reloadRequested = true
                Task { @MainActor in
                    onNeedsReload()
                }
            }
        } else {
            layer?.contents = nil
            if handle?.key == key {
                handle?.image = nil
            }
        }
    }

    private func applyGravity(to layer: CALayer) {
        layer.contentsGravity = contentMode == .fit
            ? CALayerContentsGravity.resizeAspect
            : CALayerContentsGravity.resizeAspectFill
        layer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    private func isVisibleInViewport() -> Bool {
        guard window != nil else { return true }
        if isHiddenOrHasHiddenAncestor { return false }
        let visible = visibleRect
        return !visible.isNull && !visible.isEmpty
    }
}

/// Missing or unavailable artwork: the shipped Port Light mark over a fixed
/// dark maritime backing so the mark keeps readable contrast on light themes.
struct MacArtworkPlaceholder: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let mark = min(max(side * 0.34, 20), 72)
            ZStack {
                MarinerPalette.maritimeGradient
                MarinerPalette.mediaControlBacking.opacity(0.72)
                Image("PortLight")
                    .resizable()
                    .scaledToFit()
                    .frame(width: mark, height: mark)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }
}
