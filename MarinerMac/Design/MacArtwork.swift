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
            if handle.key == currentKey {
                handle.image = nil
            }
        }
    }

    @MainActor
    private func load() async {
        guard !Task.isCancelled, let path = path?.trimmedNonEmpty else { return }
        let key = currentKey
        if handle.key != key {
            handle.key = nil
            handle.image = nil
        }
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

/// AppKit layer host for decoded art. The layer owns the rendered bitmap while
/// the view is inside an enclosing scroll viewport; when a lazy cell is kept
/// offscreen, the layer contents and image reference are released until it is
/// visible again. That keeps large grids and rails bounded by what is on screen
/// plus the loader's own cost-limited cache instead of every visited cell.
@MainActor
private final class MacArtworkLayerView: NSView {
    private struct ObservedClip {
        weak var view: NSClipView?
    }

    private var key: MacArtworkKey?
    private var loader: MacArtworkLoader?
    private var handle: MacArtworkHandle?
    private var contentMode: MacArtworkContentMode = .fill
    private var onNeedsReload: (@MainActor () -> Void)?
    private var observedClips: [ObservedClip] = []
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
        removeClipObservers()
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
        installClipObservers()
        refreshVisibility()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        installClipObservers()
        refreshVisibility()
    }

    override func layout() {
        super.layout()
        refreshVisibility()
    }

    private func installClipObservers() {
        removeClipObservers()
        var ancestor = superview
        while let view = ancestor {
            if let clip = view as? NSClipView {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(clipBoundsDidChange(_:)),
                    name: NSView.boundsDidChangeNotification,
                    object: clip
                )
                observedClips.append(ObservedClip(view: clip))
            }
            ancestor = view.superview
        }
    }

    private func removeClipObservers() {
        for observed in observedClips {
            if let clip = observed.view {
                NotificationCenter.default.removeObserver(
                    self,
                    name: NSView.boundsDidChangeNotification,
                    object: clip
                )
            }
        }
        observedClips.removeAll()
    }

    @objc private func clipBoundsDidChange(_ notification: Notification) {
        refreshVisibility()
    }

    private func refreshVisibility() {
        let visible = isVisibleInScrollAncestors()
        if visible {
            guard let layer, let key else { return }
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
            if let key, handle?.key == key {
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

    private func isVisibleInScrollAncestors() -> Bool {
        guard let window else { return true }
        if isHiddenOrHasHiddenAncestor { return false }
        var rect = convert(bounds, to: nil)
        var foundClip = false
        var ancestor = superview
        while let view = ancestor {
            if let clip = view as? NSClipView {
                foundClip = true
                let clipRect = clip.convert(clip.bounds, to: nil)
                rect = rect.intersection(clipRect)
                if rect.isNull || rect.isEmpty { return false }
            }
            ancestor = view.superview
        }
        if !foundClip, let content = window.contentView {
            let contentRect = content.convert(content.bounds, to: nil)
            rect = rect.intersection(contentRect)
            return !rect.isNull && !rect.isEmpty
        }
        return true
    }
}

/// Decorative raster artwork in a fixed frame. Fill covers and clips the
/// frame; fit preserves aspect ratio and centers the entire image.
struct MacArtworkImage: View {
    let image: CGImage
    var contentMode: MacArtworkContentMode = .fill

    var body: some View {
        GeometryReader { proxy in
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: contentMode == .fit ? .fit : .fill)
                .frame(
                    width: proxy.size.width,
                    height: proxy.size.height,
                    alignment: .center
                )
                .clipped()
        }
        .accessibilityHidden(true)
    }
}

/// Missing or unavailable artwork: the shipped Port Light mark over the
/// theme's maritime gradient.
struct MacArtworkPlaceholder: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let mark = min(max(side * 0.34, 20), 72)
            ZStack {
                MarinerPalette.maritimeGradient
                Image("PortLight")
                    .resizable()
                    .scaledToFit()
                    .frame(width: mark, height: mark)
                    .opacity(side < 44 ? 0.8 : 0.55)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }
}
