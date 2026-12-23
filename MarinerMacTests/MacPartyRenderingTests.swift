import AVFoundation
import AVKit
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private let macPartyCaptureBurnableSubtitlesJSON = #"[{"id":"t1","media_item_id":"m1","format":"pgs","source":"embedded","servable":false,"burnable":true,"forced":false,"is_default":false,"hearing_impaired":false,"language":"ar","title":"Arabic"}]"#

private let macPartyCaptureMarkersJSON = #"{"markers":[{"id":"c1","kind":"chapter","start_seconds":0,"end_seconds":300,"title":"Opening","source":"embedded"},{"id":"i1","kind":"intro","start_seconds":10,"end_seconds":30,"source":"embedded"},{"id":"c2","kind":"chapter","start_seconds":300,"end_seconds":600,"title":"Arrival","source":"embedded"}],"analysis_status":"completed"}"#

private let macPartyCaptureTrickplayJSON = #"{"sprite_url":"/api/v1/items/m1/trickplay/sprite.jpg","thumb_width":32,"thumb_height":18,"tile_columns":2,"tile_rows":1,"interval_seconds":10,"frame_count":2,"frames":[{"t":0,"x":0,"y":0},{"t":10,"x":32,"y":0}]}"#

@MainActor
private final class MacPartyCapturePictureInPictureDriver: NSObject, MacPictureInPictureControlling {
    var isPictureInPictureActive = false
    weak var delegate: (any AVPictureInPictureControllerDelegate)?

    func startPictureInPicture() {
        isPictureInPictureActive = true
    }

    func stopPictureInPicture() {
        isPictureInPictureActive = false
    }
}

@MainActor
private final class MacPartyCaptureCloseBox {
    var count = 0
}

@MainActor
private func macPartyCapturePiPController() -> MacPictureInPictureController {
    let controller = MacPictureInPictureController(isSupported: true) { _ in
        MacPartyCapturePictureInPictureDriver()
    }
    controller.attach(layer: AVPlayerLayer())
    return controller
}

@MainActor
private func macPartyCaptureLiveHost(
    session: SessionStore.Session,
    sessionStore: SessionStore,
    model: MacPartyLivePlayerModel,
    pictureInPicture: MacPictureInPictureController,
    locale: AppLocale,
    easyReading: Bool,
    typeSize: DynamicTypeSize,
    size: CGSize,
    onClose: @escaping () -> Void
) -> MacPartyHost<AnyView> {
    let root = AnyView(
        MacPartyLivePlayerView(
            partyId: "p1",
            session: session,
            model: model,
            pictureInPicture: pictureInPicture,
            onClose: onClose
        )
        .environment(sessionStore)
        .environment(\.locale, locale.foundationLocale)
        .environment(\.layoutDirection, locale.direction == .rtl ? .rightToLeft : .leftToRight)
        .modifier(MacEasyReadingModifier(enabled: easyReading))
        .marinerThemeContext(.marinerDark)
        .environment(\.dynamicTypeSize, typeSize)
    )
    return MacPartyHost(root: root, size: size)
}

private func macPartyCaptureDirectory() throws -> URL {
    // Hosted tests run inside the sandboxed MarinerMac host, so captures land
    // in its temporary directory before being copied to .build/excellence2/party.
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("mariner-party-captures", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func macPartyCaptureBackend(
    log: MacPartyRequestLog,
    detail: String
) -> MacPartyStubSession {
    MacPartyStubSession { request in
        log.append(request)
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        switch (method, path) {
        case ("GET", "/api/v1/parties/p1"):
            return .init(json: detail)
        case ("GET", "/api/v1/items/m1/subtitles"):
            return .init(json: macPartyCaptureBurnableSubtitlesJSON)
        case ("GET", "/api/v1/items/m1/markers"):
            return .init(json: macPartyCaptureMarkersJSON)
        case ("GET", "/api/v1/items/m1/trickplay"):
            return .init(json: macPartyCaptureTrickplayJSON)
        case ("GET", "/api/v1/parties/p1/events"):
            return .init(text: "")
        case ("POST", "/api/v1/parties/p1/control"), ("POST", "/api/v1/parties/p1/leave"):
            return .init(status: 204)
        default:
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
    }
}

private func macPartyLiveDetailJSONForCapture(
    itemTitle: String,
    seats: [[String: Any]] = [
        macPartySeatObject(userId: "u1", displayName: "Ada"),
        macPartySeatObject(userId: "u-host", displayName: "Nora"),
    ],
    transport: [String: Any]
) throws -> String {
    try macPartyDetailJSON(
        id: "p1",
        itemId: "m1",
        itemTitle: itemTitle,
        state: "live",
        seats: seats,
        transport: transport
    )
}

@MainActor
private func macPartyCaptureLive(
    locale: AppLocale,
    title: String,
    easyReading: Bool,
    typeSize: DynamicTypeSize,
    size: CGSize,
    name: String,
    directory: URL
) async throws -> MacPartyBitmap {
    let log = MacPartyRequestLog()
    let detail = try macPartyLiveDetailJSONForCapture(
        itemTitle: title,
        seats: [
            macPartySeatObject(userId: "u1", displayName: "Ada"),
            macPartySeatObject(userId: "u-host", displayName: "Nora"),
            macPartySeatObject(userId: "u2", displayName: "Miles"),
        ],
        transport: macPartyTransportObject(
            playing: true,
            positionSeconds: 15,
            session: macPartySessionObject(
                id: "s1",
                startSeconds: 0,
                tierNames: ["720p", "1080p"]
            )
        )
    )
    let stub = macPartyCaptureBackend(log: log, detail: detail)
    defer { await stub.invalidate() }
    let (sessionStore, session) = try macPartyMakeSession(stub: stub)
    let player = MacPartyFakePlayer()
    let model = MacPartyLivePlayerModel(
        partyId: "p1",
        client: session.client,
        player: player,
        serviceOverride: MacPartyFakeService(),
        systemIntegration: nil
    )
    defer { model.tearDown() }
    let closeBox = MacPartyCaptureCloseBox()
    let host = macPartyCaptureLiveHost(
        session: session,
        sessionStore: sessionStore,
        model: model,
        pictureInPicture: macPartyCapturePiPController(),
        locale: locale,
        easyReading: easyReading,
        typeSize: typeSize,
        size: size,
        onClose: { closeBox.count += 1 }
    )
    defer { host.tearDown() }

    try await macPartyWait("\(name) party live data loaded") {
        model.detail?.itemTitle == title && player.installed.count == 1
            && model.markers != nil && model.trickplay != nil
            && model.subtitleDiscoveryPhase == .loaded
    }
    await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
    await model.engine.handle(.timeControl(.playing))
    await model.engine.handle(.timeMoved(15))
    try await host.settle()
    try await host.settle()

    let strings = AppStrings.forLocale(locale)
    let snapshot = host.accessibilitySnapshot()
    #expect(snapshot.contains(title))
    #expect(!snapshot.contains(strings.player.volume))
    #expect(snapshot.contains(strings.player.mute))
    #expect(snapshot.contains(strings.player.skipIntro))
    #expect(snapshot.contains(strings.player.airPlay))
    #expect(snapshot.contains(strings.player.pictureInPicture))
    #expect(snapshot.contains(strings.player.enterFullScreen))
    let bitmap = try host.bitmap()
    #expect(bitmap.pixelWidth >= Int(size.width))
    #expect(bitmap.pixelHeight >= Int(size.height))
    #expect(bitmap.distinctColors >= 8)
    try bitmap.png.write(to: directory.appendingPathComponent(name))

    #expect(host.press(label: strings.party.leaveParty))
    try await macPartyWait("\(name) leave confirmation") {
        host.accessibilitySnapshot().contains(strings.party.leaveConfirmTitle)
    }
    try await host.settle()
    #expect(host.press(label: strings.party.leave))
    try await macPartyWait("\(name) closed") {
        closeBox.count == 1
    }
    return bitmap
}

@MainActor
private func macPartyCaptureSettings(
    locale: AppLocale,
    title: String,
    easyReading: Bool,
    typeSize: DynamicTypeSize,
    name: String,
    directory: URL
) async throws -> MacPartyBitmap {
    let log = MacPartyRequestLog()
    let detail = try macPartyLiveDetailJSONForCapture(
        itemTitle: title,
        transport: macPartyTransportObject(
            playing: true,
            positionSeconds: 15,
            session: macPartySessionObject(
                id: "s1",
                startSeconds: 0,
                tierNames: ["720p", "1080p"]
            )
        )
    )
    let stub = macPartyCaptureBackend(log: log, detail: detail)
    defer { await stub.invalidate() }
    let baseURL = try #require(URL(string: macPartyBaseURLString))
    let client = MarinerClient(baseURL: baseURL, session: stub.session)
    let model = MacPartyLivePlayerModel(
        partyId: "p1",
        client: client,
        player: MacPartyFakePlayer(),
        serviceOverride: MacPartyFakeService(),
        systemIntegration: nil
    )
    defer { model.tearDown() }
    await model.load(viewerId: "u1")
    try await macPartyWait("\(name) party settings data loaded") {
        model.markers != nil && model.subtitleDiscoveryPhase == .loaded
    }
    await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
    await model.engine.handle(.timeMoved(15))
    let image = try macPartyRender(
        MacPartySettingsView(model: model)
            .frame(height: 820),
        width: 560,
        locale: locale,
        easyReading: easyReading,
        typeSize: typeSize
    )
    let representation = NSBitmapImageRep(cgImage: image)
    let data = try #require(representation.representation(using: .png, properties: [:]))
    let bitmap = MacPartyBitmap(
        pixelWidth: image.width,
        pixelHeight: image.height,
        png: data,
        distinctColors: 1
    )
    try data.write(to: directory.appendingPathComponent(name))
    return bitmap
}

@MainActor
private func macPartySeededDiscovery(
    client: MarinerClient,
    itemTitle: String = "Arrival",
    posterUrl: String = "/api/v1/items/m1/images/poster"
) throws -> PartyDiscoveryStore {
    let discovery = PartyDiscoveryStore(client: client)
    let json = try macPartyDetailJSON(
        id: "p1",
        itemTitle: itemTitle,
        posterUrl: posterUrl,
        state: "live",
        seats: [
            macPartySeatObject(userId: "u1", displayName: "Ada"),
            macPartySeatObject(userId: "u-host", displayName: "Nora"),
        ]
    )
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let detail = try decoder.decode(PartyDetail.self, from: Data(json.utf8))
    discovery.apply(detail, client: client)
    return discovery
}

@MainActor
private func macPartyHomeSnapshot(
    _ json: String,
    locale: AppLocale = .en
) throws -> (snapshot: MacHomeFeedSnapshot, selection: HomeSpotlight) {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let feed = try decoder.decode(HomeResponse.self, from: Data(json.utf8))
    let now = Date(timeIntervalSince1970: 0)
    let snapshot = MacHomeFeedSnapshot(
        feed: feed,
        date: now,
        strings: AppStrings.forLocale(locale),
        locale: locale.foundationLocale,
        showsRating: true,
        showsSpotlight: true
    )
    return (snapshot, feed.videoFeed.spotlight(at: now))
}

private func macPartySyntheticPNG(width: Int, height: Int, seed: Int) -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let info = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: info
    ) else { return Data() }
    let palettes: [(CGFloat, CGFloat, CGFloat)] = [
        (0.09, 0.55, 0.52),
        (0.72, 0.36, 0.16),
        (0.32, 0.26, 0.68),
        (0.20, 0.48, 0.30),
    ]
    let base = palettes[abs(seed) % palettes.count]
    context.setFillColor(red: base.0 * 0.35, green: base.1 * 0.35, blue: base.2 * 0.35, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: base.0, green: base.1, blue: base.2, alpha: 1)
    context.fill(CGRect(
        x: CGFloat(width) / 10,
        y: CGFloat(height) / 6,
        width: CGFloat(width) * 4 / 5,
        height: CGFloat(height) * 2 / 3
    ))
    context.setFillColor(red: 0.95, green: 0.82, blue: 0.35, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: CGFloat(width) / 12, height: CGFloat(height)))
    context.fill(CGRect(
        x: CGFloat(width) - CGFloat(width) / 12,
        y: 0,
        width: CGFloat(width) / 12,
        height: CGFloat(height)
    ))
    guard let image = context.makeImage() else { return Data() }
    guard let data = CFDataCreateMutable(nil, 0) else { return Data() }
    guard let destination = CGImageDestinationCreateWithData(
        data,
        "public.png" as CFString,
        1,
        nil
    ) else { return Data() }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return Data() }
    return data as Data
}

@MainActor
private func macPartyPreloadArtwork(
    loader: MacArtworkLoader,
    namespace: UUID,
    paths: [String]
) async {
    for (index, path) in paths.enumerated() {
        let backdrop = macPartySyntheticPNG(width: 640, height: 360, seed: index)
        let card = path.contains("backdrop")
            ? macPartySyntheticPNG(width: 640, height: 360, seed: index + 1)
            : macPartySyntheticPNG(width: 240, height: 360, seed: index + 1)
        _ = await loader.image(
            for: MacArtworkKey(namespace: namespace, path: path, rendition: .backdrop)
        ) { backdrop }
        _ = await loader.image(
            for: MacArtworkKey(namespace: namespace, path: path, rendition: .card)
        ) { card }
        _ = await loader.image(
            for: MacArtworkKey(namespace: namespace, path: path, rendition: .poster)
        ) { card }
    }
}

private func macPartySyntheticHomeJSON(locale: AppLocale) throws -> String {
    let arabic = locale == .ar
    let library: [String: Any] = [
        "id": "movies",
        "name": arabic ? "أفلام" : "Movies",
        "type": "movie",
        "path": "/media/movies",
        "scan_status": "idle",
        "item_count": 5,
    ]
    func film(
        _ id: String,
        _ title: String,
        year: Int,
        position: Double? = nil,
        duration: Double? = nil,
        poster: String,
        backdrop: String?
    ) -> [String: Any] {
        var object = macPartyMovieObject(
            id: id,
            title: title,
            year: year,
            position: position,
            duration: duration
        )
        object["overview"] = arabic
            ? "رحلة هادئة عبر الميناء عند الفجر."
            : "A quiet crossing at dawn."
        object["content_rating"] = "PG-13"
        object["runtime"] = 116
        object["poster_url"] = poster
        if let backdrop { object["backdrop_url"] = backdrop }
        return object
    }
    let resume = film(
        "m1",
        arabic ? "الرحلة الطويلة" : "The Long Voyage",
        year: 2021,
        position: 1500,
        duration: 3600,
        poster: "/synthetic/poster.jpg",
        backdrop: "/synthetic/backdrop.jpg"
    )
    let second = film(
        "m2",
        arabic ? "الثاني" : "Second",
        year: 2020,
        position: 30,
        duration: 120,
        poster: "/synthetic/poster2.jpg",
        backdrop: "/synthetic/backdrop2.jpg"
    )
    let featured = film(
        "m3",
        arabic ? "منارة" : "Beacon",
        year: 2019,
        poster: "/synthetic/poster3.jpg",
        backdrop: nil
    )
    let favorite = film(
        "m4",
        arabic ? "الوصول" : "Arrival",
        year: 2018,
        poster: "/synthetic/poster4.jpg",
        backdrop: nil
    )
    let recent = film(
        "m5",
        arabic ? "شاطئ" : "Shore Leave",
        year: 2022,
        poster: "/synthetic/poster3.jpg",
        backdrop: nil
    )
    var episode = macPartyMovieObject(
        id: "e1",
        title: arabic ? "الحلقة الثانية" : "Episode 2",
        libraryId: "shows",
        year: 2020
    )
    episode["episode_number"] = 2
    episode["season_number"] = 1
    episode["show_title"] = arabic ? "أضواء الميناء" : "Harbor Lights"
    episode["overview"] = arabic ? "عودة إلى الميناء." : "A return to the harbor."
    episode["poster_url"] = "/synthetic/poster4.jpg"
    episode["backdrop_url"] = "/synthetic/backdrop.jpg"
    return try macPartyHomeJSON(
        libraries: [library],
        featured: [["kind": "movie", "item": featured]],
        continueWatching: [resume, second],
        upNext: [episode],
        favorites: [favorite],
        recentlyAdded: [
            ["library": library, "recently_added": [["kind": "movie", "item": recent]]],
        ]
    )
}

@MainActor
private struct MacPartyHomeFixture {
    let stub: MacPartyStubSession
    let sessionStore: SessionStore
    let session: SessionStore.Session
    let home: HomeStore
    let discovery: PartyDiscoveryStore
    let loader: MacArtworkLoader
    let snapshot: MacHomeFeedSnapshot
    let selection: HomeSpotlight
    let displayName: String
    let roomItemTitle: String
}

@MainActor
private final class MacPartyHomeActionRecorder {
    private(set) var played: [MediaItem] = []
    private(set) var playedOnline: [MediaItem] = []
    private(set) var playedOffline: [(itemID: String, downloadID: String)] = []

    func recordPlay(_ item: MediaItem) {
        played.append(item)
    }

    func recordPlayOnline(_ item: MediaItem) {
        playedOnline.append(item)
    }

    func recordOffline(_ itemID: String, _ downloadID: String) {
        playedOffline.append((itemID, downloadID))
    }
}

@MainActor
private func macPartyLoadHomeFixture(locale: AppLocale) async throws -> MacPartyHomeFixture {
    let json = try macPartySyntheticHomeJSON(locale: locale)
    let stub = MacPartyStubSession { request in
        if request.url?.path == "/api/v1/home" {
            return .init(json: json)
        }
        return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
    }
    let displayName = locale == .ar ? "آدا" : "Ada"
    let (sessionStore, session) = try macPartyMakeSession(
        stub: stub,
        user: macPartyUser(displayName: displayName)
    )
    let loader = MacArtworkLoader(
        namespace: session.client.cacheNamespace,
        waitForRetry: { _ in }
    )
    let paths = [
        "/synthetic/backdrop.jpg",
        "/synthetic/backdrop2.jpg",
        "/synthetic/poster.jpg",
        "/synthetic/poster2.jpg",
        "/synthetic/poster3.jpg",
        "/synthetic/poster4.jpg",
    ]
    await macPartyPreloadArtwork(
        loader: loader,
        namespace: session.client.cacheNamespace,
        paths: paths
    )
    let home = HomeStore()
    await home.load(client: session.client)
    let roomItemTitle = locale == .ar ? "الوصول" : "Arrival"
    let discovery = try macPartySeededDiscovery(
        client: session.client,
        itemTitle: roomItemTitle,
        posterUrl: "/synthetic/poster.jpg"
    )
    let (snapshot, selection) = try macPartyHomeSnapshot(json, locale: locale)
    return MacPartyHomeFixture(
        stub: stub,
        sessionStore: sessionStore,
        session: session,
        home: home,
        discovery: discovery,
        loader: loader,
        snapshot: snapshot,
        selection: selection,
        displayName: displayName,
        roomItemTitle: roomItemTitle
    )
}

@MainActor
private func macPartyHomeRoot(
    _ fixture: MacPartyHomeFixture,
    locale: AppLocale,
    viewport: CGSize,
    actions: MacPartyHomeActionRecorder
) -> some View {
    MacHomeView(
        store: fixture.home,
        session: fixture.session,
        isVisible: false,
        fullNavigation: true,
        onOpen: { _ in }
    )
    .environment(fixture.sessionStore)
    .environment(fixture.discovery)
    .environment(\.macOpenParty, { _ in })
    .environment(\.macPlay, { item in actions.recordPlay(item) })
    .environment(\.macPlayOnline, { item in actions.recordPlayOnline(item) })
    .environment(\.macPlayOffline, { itemID, downloadID in
        actions.recordOffline(itemID, downloadID)
    })
    .environment(\.marinerLayout, MarinerThemeLayout())
    .environment(\.locale, locale.foundationLocale)
    .environment(\.layoutDirection, locale.direction == .rtl ? .rightToLeft : .leftToRight)
    .environment(\.dynamicTypeSize, .large)
    .environment(\.macArtworkLoader, fixture.loader)
    .marinerThemeContext(.marinerDark)
    .frame(width: viewport.width, height: viewport.height)
}

private func macPartyCardLabel(title: String, subtitle: String?) -> String {
    guard let subtitle, !subtitle.isEmpty else { return title }
    return "\(title), \(subtitle)"
}

private func macPartyBitmapHasWarmArtwork(
    _ bitmap: MacPartyBitmap,
    frame: CGRect,
    window: CGRect
) throws -> Bool {
    guard window.width > 0, window.height > 0 else { return false }
    let rep = try #require(NSBitmapImageRep(data: bitmap.png))
    let relX = (frame.minX - window.minX) / window.width
    let relY = (frame.minY - window.minY) / window.height
    let relW = frame.width / window.width
    let relH = frame.height / window.height
    let minX = max(0, Int(relX * CGFloat(rep.pixelsWide)))
    let maxX = min(rep.pixelsWide - 1, Int((relX + relW) * CGFloat(rep.pixelsWide)))
    let minY = max(0, Int(relY * CGFloat(rep.pixelsHigh)))
    let maxY = min(rep.pixelsHigh - 1, Int((relY + relH) * CGFloat(rep.pixelsHigh)))
    guard minX < maxX, minY < maxY else { return false }
    let stepsX = min(32, max(1, maxX - minX))
    let stepsY = min(24, max(1, maxY - minY))
    for stepY in 0...stepsY {
        let y = minY + (maxY - minY) * stepY / stepsY
        for stepX in 0...stepsX {
            let x = minX + (maxX - minX) * stepX / stepsX
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            if color.redComponent > 0.8,
               color.greenComponent > 0.7,
               color.blueComponent < 0.65 {
                return true
            }
        }
    }
    return false
}

@MainActor
private func macPartyHomeCompositionRoot(
    snapshot: MacHomeFeedSnapshot,
    selection: HomeSpotlight,
    client: MarinerClient,
    discovery: PartyDiscoveryStore,
    metrics: MacHomeLayoutMetrics,
    locale: AppLocale = .en,
    loader: MacArtworkLoader? = nil
) -> some View {
    MacHomeLoadedContent(
        snapshot: snapshot,
        togetherSelection: selection,
        refreshError: nil,
        client: client,
        metrics: metrics,
        fullNavigation: true,
        onOpen: { _ in },
        retry: {}
    )
    .environment(discovery)
    .environment(\.macOpenParty, { _ in })
    .environment(\.marinerLayout, MarinerThemeLayout())
    .environment(\.locale, locale.foundationLocale)
    .environment(\.layoutDirection, locale.direction == .rtl ? .rightToLeft : .leftToRight)
    .environment(\.macArtworkLoader, loader)
    .marinerThemeContext(.marinerDark)
    .frame(width: metrics.viewport.width, alignment: .leading)
    .padding(.vertical, 20)
    .frame(width: metrics.viewport.width, height: metrics.viewport.height, alignment: .topLeading)
    .background(MarinerPalette.background)
}

private func macTogetherLayoutAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macTogetherLayoutAXFind(
    _ element: AXUIElement,
    label: String,
    depth: Int = 0
) -> AXUIElement? {
    guard depth < 18 else { return nil }
    let attributes = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
    for attribute in attributes {
        if let text = macTogetherLayoutAXAttribute(element, attribute) as? String,
           text.trimmingCharacters(in: .whitespacesAndNewlines) == label
        {
            return element
        }
    }
    if let children = macTogetherLayoutAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macTogetherLayoutAXFind(child, label: label, depth: depth + 1) {
                return found
            }
        }
    }
    return nil
}

@MainActor
private final class MacTogetherLayoutHost<Content: View> {
    private let window: NSWindow
    private let hosting: NSHostingView<Content>
    private let identifier: String

    init(root: Content, size: CGSize) {
        let identifier = "MarinerMacTogetherLayout-\(UUID().uuidString)"
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = identifier
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.alphaValue = 0
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        self.hosting = hosting
        self.window = window
        self.identifier = identifier
        window.orderFrontRegardless()
        layout()
    }

    func layout() {
        hosting.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(120))
        layout()
    }

    func screenFrame() -> CGRect {
        window.convertToScreen(hosting.convert(hosting.bounds, to: nil))
    }

    private func applicationWindow() -> AXUIElement? {
        let application = AXUIElementCreateApplication(getpid())
        guard let windows = macTogetherLayoutAXAttribute(
            application,
            kAXWindowsAttribute
        ) as? [AXUIElement] else { return nil }
        for window in windows {
            let windowIdentifier = macTogetherLayoutAXAttribute(
                window,
                kAXIdentifierAttribute
            ) as? String
            let windowTitle = macTogetherLayoutAXAttribute(window, kAXTitleAttribute) as? String
            if windowIdentifier == identifier || windowTitle == identifier {
                return window
            }
        }
        return nil
    }

    func frame(ofLabel label: String) -> CGRect? {
        guard let window = applicationWindow(),
              let element = macTogetherLayoutAXFind(window, label: label),
              let positionValue = macTogetherLayoutAXAttribute(element, kAXPositionAttribute),
              let sizeValue = macTogetherLayoutAXAttribute(element, kAXSizeAttribute)
        else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func bitmap() throws -> MacPartyBitmap {
        layout()
        hosting.displayIfNeeded()
        let representation = try #require(
            hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        )
        hosting.cacheDisplay(in: hosting.bounds, to: representation)
        let png = try #require(representation.representation(using: .png, properties: [:]))
        var colors = Set<UInt32>()
        let stepX = max(1, representation.pixelsWide / 64)
        let stepY = max(1, representation.pixelsHigh / 64)
        var y = 0
        while y < representation.pixelsHigh {
            var x = 0
            while x < representation.pixelsWide {
                if let color = representation.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                    let red = UInt32(max(0, min(255, color.redComponent * 255)))
                    let green = UInt32(max(0, min(255, color.greenComponent * 255)))
                    let blue = UInt32(max(0, min(255, color.blueComponent * 255)))
                    colors.insert((red << 16) | (green << 8) | blue)
                }
                x += stepX
            }
            y += stepY
        }
        return MacPartyBitmap(
            pixelWidth: representation.pixelsWide,
            pixelHeight: representation.pixelsHigh,
            png: png,
            distinctColors: colors.count
        )
    }

    func accessibilitySnapshot() -> MacPartyAXSnapshot {
        guard let window = applicationWindow() else {
            return MacPartyAXSnapshot(strings: [])
        }
        var strings: [String] = []
        collect(window, into: &strings)
        return MacPartyAXSnapshot(strings: strings)
    }

    private func collect(_ element: AXUIElement, depth: Int = 0, into strings: inout [String]) {
        guard depth < 18 else { return }
        let attributes = [
            kAXIdentifierAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXValueAttribute,
            kAXHelpAttribute,
        ]
        for attribute in attributes {
            if let text = macTogetherLayoutAXAttribute(element, attribute) as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    strings.append(trimmed)
                }
            }
        }
        if let children = macTogetherLayoutAXAttribute(
            element,
            kAXChildrenAttribute
        ) as? [AXUIElement] {
            for child in children {
                collect(child, depth: depth + 1, into: &strings)
            }
        }
    }

    func tearDown() {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

@Suite("Mac party rendering and localization", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacPartyRenderingTests {
    @Test("together card renders across six locales, RTL, Easy Reading and accessibility sizes")
    func togetherCardRendering() async throws {
        let stub = MacPartyStubSession { _ in
            .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let baseURL = try #require(URL(string: macPartyBaseURLString))
        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        let discovery = try macPartySeededDiscovery(client: client)
        let selection = HomeSpotlight.resume(
            MediaItem(id: "m1", libraryId: "movies", title: "Arrival")
        )
        let card = MacPartyHomeTogetherView(
            selection: selection,
            client: client,
            fullNavigation: true
        )
        .environment(discovery)
        .environment(\.macOpenParty, { _ in })

        var standardHeight: CGFloat = 0
        for locale in AppLocale.allCases {
            let image = try macPartyRender(card, width: 560, locale: locale)
            #expect(image.width == 560, "\(locale.rawValue)")
            #expect(image.height > 120, "\(locale.rawValue)")
            if locale == .en { standardHeight = CGFloat(image.height) }
        }

        let easy = try macPartyRender(card, width: 560, locale: .en, easyReading: true)
        #expect(easy.width == 560)
        #expect(easy.height >= Int(standardHeight))
        let accessible = try macPartyRender(
            card,
            width: 560,
            locale: .en,
            typeSize: .accessibility3
        )
        #expect(accessible.width == 560)
        #expect(accessible.height > Int(standardHeight))
        let arabicAccessible = try macPartyRender(
            card,
            width: 560,
            locale: .ar,
            typeSize: .accessibility3
        )
        #expect(arabicAccessible.width == 560)
        #expect(arabicAccessible.height > 120)
        let compact = try macPartyRender(card, width: 300, locale: .en)
        #expect(compact.width == 300)
        #expect(compact.height > 120)
    }

    @Test("Home top composition places Together in a wide side column and stacks narrow windows")
    func homeTogetherTopCompositionLayout() async throws {
        let stub = MacPartyStubSession { request in
            if request.url?.path == "/api/v1/parties" {
                return .init(json: "[]")
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let baseURL = try #require(URL(string: macPartyBaseURLString))
        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        let strings = AppStrings.forLocale(.en)
        let homeJSON = try macPartyHomeJSON(
            continueWatching: [macPartyMovieObject(title: "Arrival", position: 60, duration: 600)]
        )
        let (snapshot, selection) = try macPartyHomeSnapshot(homeJSON)
        let openRoomLabel = "\(strings.home.openRoom), Arrival"
        let detailsLabel = strings.openDetails("Arrival")
        let liveDiscovery = try macPartySeededDiscovery(client: client)

        let wideMetrics = MacHomeLayoutMetrics(
            viewport: CGSize(width: 1200, height: 800),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        #expect(!wideMetrics.stacksTogether)
        #expect(
            MacHomeLayoutMetrics.togetherColumnWidthRange.contains(wideMetrics.togetherColumnWidth)
        )
        let wideHost = MacTogetherLayoutHost(
            root: macPartyHomeCompositionRoot(
                snapshot: snapshot,
                selection: selection,
                client: client,
                discovery: liveDiscovery,
                metrics: wideMetrics
            ),
            size: wideMetrics.viewport
        )
        defer { wideHost.tearDown() }
        try await macPartyWait("wide Home Together card rendered") {
            wideHost.frame(ofLabel: openRoomLabel) != nil
        }
        try await wideHost.settle()
        let wideOpenRoom = try #require(wideHost.frame(ofLabel: openRoomLabel))
        let wideDetails = try #require(wideHost.frame(ofLabel: detailsLabel))
        let wideRoot = wideHost.screenFrame()
        #expect(wideOpenRoom.minX > wideDetails.maxX)
        #expect(
            wideOpenRoom.minX - wideRoot.minX
                > wideMetrics.viewport.width - wideMetrics.togetherColumnWidth - 100
        )
        #expect(wideOpenRoom.maxX < wideRoot.maxX - 8)
        #expect(wideOpenRoom.width >= 44)
        #expect(wideOpenRoom.width < 220)
        #expect(wideOpenRoom.width < wideMetrics.viewport.width * 0.4)

        let narrowMetrics = MacHomeLayoutMetrics(
            viewport: CGSize(width: 700, height: 800),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        #expect(narrowMetrics.stacksTogether)
        let narrowHost = MacTogetherLayoutHost(
            root: macPartyHomeCompositionRoot(
                snapshot: snapshot,
                selection: selection,
                client: client,
                discovery: liveDiscovery,
                metrics: narrowMetrics
            ),
            size: narrowMetrics.viewport
        )
        defer { narrowHost.tearDown() }
        try await macPartyWait("narrow Home Together card rendered") {
            narrowHost.frame(ofLabel: openRoomLabel) != nil
        }
        try await narrowHost.settle()
        let narrowOpenRoom = try #require(narrowHost.frame(ofLabel: openRoomLabel))
        let narrowDetails = try #require(narrowHost.frame(ofLabel: detailsLabel))
        #expect(narrowOpenRoom.minY > narrowDetails.maxY)
        #expect(narrowOpenRoom.width >= 44)
        #expect(narrowOpenRoom.width < 220)

        let inviteDiscovery = PartyDiscoveryStore(client: client)
        await inviteDiscovery.refresh(client: client)
        #expect(inviteDiscovery.isAvailable)
        #expect(inviteDiscovery.summaries.isEmpty)
        let inviteHost = MacTogetherLayoutHost(
            root: macPartyHomeCompositionRoot(
                snapshot: snapshot,
                selection: selection,
                client: client,
                discovery: inviteDiscovery,
                metrics: wideMetrics
            ),
            size: wideMetrics.viewport
        )
        defer { inviteHost.tearDown() }
        try await macPartyWait("wide Home invitation rendered") {
            inviteHost.frame(ofLabel: strings.party.start) != nil
        }
        try await inviteHost.settle()
        let start = try #require(inviteHost.frame(ofLabel: strings.party.start))
        #expect(start.width >= 44)
        #expect(start.width < 220)
        #expect(start.width < wideMetrics.viewport.width * 0.4)

        let hiddenHost = MacTogetherLayoutHost(
            root: MacHomeLoadedContent(
                snapshot: snapshot,
                togetherSelection: selection,
                refreshError: nil,
                client: client,
                metrics: wideMetrics,
                fullNavigation: true,
                onOpen: { _ in },
                retry: {}
            )
            .environment(liveDiscovery)
            .environment(\.marinerLayout, MarinerThemeLayout())
            .environment(\.locale, Locale(identifier: "en"))
            .marinerThemeContext(.marinerDark)
            .frame(width: wideMetrics.viewport.width, height: wideMetrics.viewport.height),
            size: wideMetrics.viewport
        )
        defer { hiddenHost.tearDown() }
        try await macPartyWait("Home spotlight without Together rendered") {
            hiddenHost.frame(ofLabel: detailsLabel) != nil
        }
        try await hiddenHost.settle()
        #expect(!hiddenHost.accessibilitySnapshot().contains(strings.home.watchTogether.uppercased()))
        #expect(hiddenHost.accessibilitySnapshot().contains(detailsLabel))
    }

    @Test("Arabic Home mirrors spotlight actions and the Together column while keeping Play first")
    func arabicHomeMirrorsSpotlightAndTogether() async throws {
        let fixture = try await macPartyLoadHomeFixture(locale: .ar)
        defer { await fixture.stub.invalidate() }
        let strings = AppStrings.forLocale(.ar)
        let resumeID = try #require(fixture.snapshot.spotlight?.id)
        let resumeTitle = try #require(fixture.snapshot.spotlight?.title)
        let openRoomLabel = "\(strings.home.openRoom), \(fixture.roomItemTitle)"
        let playLabel = MacHomeFormatting.playAccessibilityLabel(
            kind: .resume,
            title: resumeTitle,
            strings: strings
        )
        let detailsLabel = strings.openDetails(resumeTitle)
        let viewport = CGSize(width: 1200, height: 800)
        let actions = MacPartyHomeActionRecorder()
        let host = MacHostedAXHost(
            root: macPartyHomeRoot(fixture, locale: .ar, viewport: viewport, actions: actions),
            size: viewport
        )
        defer { host.tearDown() }
        try await macHostedAXWait("Arabic Home spotlight and Together laid out") {
            host.frame(label: openRoomLabel) != nil
                && host.frame(label: playLabel) != nil
                && host.frame(label: detailsLabel) != nil
        }
        try await host.settle()
        let openRoom = try #require(host.frame(label: openRoomLabel))
        let play = try #require(host.frame(label: playLabel))
        let details = try #require(host.frame(label: detailsLabel))
        let root = try #require(host.windowFrame())
        #expect(openRoom.maxX < play.minX)
        #expect(play.maxX > details.maxX)
        #expect(abs(play.minY - details.minY) <= 2)
        #expect(play.height >= 44)
        #expect(details.height >= 44)
        #expect(openRoom.width >= 44)
        #expect(openRoom.maxX < root.maxX - 8)
        #expect(play.maxX <= root.maxX + 1)
        #expect(host.press(label: playLabel, identifier: "home.spotlight.play"))
        try await macHostedAXWait("Arabic Home resume uses explicit server action") {
            actions.playedOnline.map(\.id) == [resumeID]
        }
        #expect(actions.played.isEmpty)
        #expect(actions.playedOffline.isEmpty)
    }

    @Test("populated English and Arabic Home render with synthetic artwork")
    func populatedHomeRendering() async throws {
        let viewport = CGSize(width: 1180, height: 1600)
        var englishBitmap: MacPartyBitmap?
        var arabicBitmap: MacPartyBitmap?
        for locale in [AppLocale.en, .ar] {
            let fixture = try await macPartyLoadHomeFixture(locale: locale)
            defer { await fixture.stub.invalidate() }
            let strings = AppStrings.forLocale(locale)
            let snapshot = fixture.snapshot
            let actions = MacPartyHomeActionRecorder()
            let host = MacHostedAXHost(
                root: macPartyHomeRoot(
                    fixture,
                    locale: locale,
                    viewport: viewport,
                    actions: actions
                ),
                size: viewport
            )
            defer { host.tearDown() }
            let resumeID = try #require(snapshot.spotlight?.id)
            let resumeTitle = try #require(snapshot.spotlight?.title)
            let resumeLabel = MacHomeFormatting.playAccessibilityLabel(
                kind: .resume,
                title: resumeTitle,
                strings: strings
            )
            let detailsLabel = strings.openDetails(resumeTitle)
            let openRoomLabel = "\(strings.home.openRoom), \(fixture.roomItemTitle)"
            try await macHostedAXWait("\(locale.rawValue) populated Home rendered") {
                let ax = host.accessibilitySnapshot()
                return ax.contains(strings.welcome(fixture.displayName))
                    && ax.contains(resumeLabel)
                    && ax.contains(detailsLabel)
                    && ax.contains(openRoomLabel)
            }
            try await host.settle()
            try await host.settle()
            let ax = host.accessibilitySnapshot()
            #expect(ax.contains(strings.home.continueWatching))
            #expect(ax.contains(strings.home.watchTogether.uppercased()))
            #expect(ax.contains(strings.home.myFavorites))
            #expect(ax.contains(resumeLabel))
            #expect(ax.contains(openRoomLabel))

            let window = try #require(host.windowFrame())
            let resume = try #require(host.frame(label: resumeLabel))
            let details = try #require(host.frame(label: detailsLabel))
            let openRoom = try #require(host.frame(label: openRoomLabel))
            #expect(resume.width >= 44)
            #expect(resume.height >= 44)
            #expect(resume.minX >= window.minX - 1)
            #expect(resume.maxX <= window.maxX + 1)
            #expect(resume.minY >= window.minY - 1)
            #expect(resume.maxY <= window.maxY + 1)
            #expect(abs(resume.minY - details.minY) <= 2)
            if locale == .ar {
                #expect(resume.maxX > details.maxX)
            } else {
                #expect(resume.minX < details.minX)
            }
            #expect(openRoom.width >= 44)
            #expect(openRoom.height >= 44)

            let second = try #require(snapshot.continueWatching.first { $0.id == "m2" })
            let upNext = try #require(snapshot.upNext.first)
            let featured = try #require(snapshot.featured.first)
            let cards = [
                (title: second.title, label: strings.openDetails(second.title)),
                (title: upNext.title, label: macPartyCardLabel(title: upNext.title, subtitle: upNext.subtitle)),
                (title: featured.title, label: macPartyCardLabel(title: featured.title, subtitle: featured.subtitle)),
            ]
            let bitmap = try host.bitmap()
            #expect(bitmap.pixelWidth >= Int(viewport.width))
            #expect(bitmap.pixelHeight >= Int(viewport.height))
            #expect(bitmap.distinctColors >= 16)
            for card in cards {
                let frame = try #require(host.frame(label: card.label), "Missing rail card \(card.label)")
                #expect(frame.width >= 100, "\(locale.rawValue) \(card.title)")
                #expect(frame.height >= 100, "\(locale.rawValue) \(card.title)")
                #expect(frame.minX >= window.minX - 1)
                #expect(frame.maxX <= window.maxX + 1)
                #expect(frame.minY >= window.minY - 1, "\(locale.rawValue) \(card.title) above window")
                #expect(
                    frame.maxY <= window.maxY + 1,
                    "\(locale.rawValue) \(card.title) below window \(frame) in \(window)"
                )
                let hasArtwork = try macPartyBitmapHasWarmArtwork(
                    bitmap,
                    frame: frame,
                    window: window
                )
                #expect(
                    hasArtwork,
                    "\(locale.rawValue) rail card artwork missing for \(card.title)"
                )
            }
            #expect(host.press(label: resumeLabel, identifier: "home.spotlight.play"))
            try await macHostedAXWait("\(locale.rawValue) Home resume uses explicit server action") {
                actions.playedOnline.map(\.id) == [resumeID]
            }
            #expect(actions.played.isEmpty)
            #expect(actions.playedOffline.isEmpty)
            if locale == .en {
                englishBitmap = bitmap
            } else {
                arabicBitmap = bitmap
            }
        }
        let exportedEnglish = try #require(englishBitmap)
        let exportedArabic = try #require(arabicBitmap)
        #expect(exportedEnglish.png != exportedArabic.png)
    }

    @Test("chat and settings sheets render localized RTL accessibility layouts with existing labels")
    func sheetsRendering() async throws {
        let stub = MacPartyStubSession { _ in
            .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        defer { await stub.invalidate() }
        let baseURL = try #require(URL(string: macPartyBaseURLString))
        let client = MarinerClient(baseURL: baseURL, session: stub.session)
        let model = MacPartyLivePlayerModel(
            partyId: "p1",
            client: client,
            player: MacPartyFakePlayer(),
            serviceOverride: MacPartyFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }
        let strings = AppStrings.forLocale(.ar)

        let chatHost = MacPartyHost(
            root: MacPartyChatView(model: model, myUserId: "u1")
                .environment(\.locale, AppLocale.ar.foundationLocale)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.dynamicTypeSize, .accessibility2)
                .modifier(MacEasyReadingModifier(enabled: true))
                .marinerThemeContext(.marinerDark)
                .frame(width: 560, height: 680),
            size: CGSize(width: 560, height: 680)
        )
        defer { chatHost.tearDown() }
        try await chatHost.settle()
        let chatSnapshot = chatHost.accessibilitySnapshot()
        #expect(chatSnapshot.contains(strings.party.chatTitle))
        #expect(chatSnapshot.contains(strings.party.chatEmptyRoom))
        #expect(chatSnapshot.contains(strings.party.chatPlaceholder))
        #expect(chatSnapshot.contains(strings.party.send))
        #expect(chatSnapshot.contains(strings.partyChatReactWith("🔥")))
        let chatBitmap = try chatHost.bitmap()
        #expect(chatBitmap.pixelWidth >= 560)
        #expect(chatBitmap.distinctColors >= 8)

        let settings = MacPartySettingsView(model: model)
        let standard = try macPartyRender(settings, width: 520, locale: .en)
        #expect(standard.width == 520)
        #expect(standard.height > 300)
        for locale in AppLocale.allCases {
            let image = try macPartyRender(
                settings,
                width: 520,
                locale: locale,
                easyReading: locale == .en,
                typeSize: locale == .ar ? .accessibility2 : .large
            )
            #expect(image.width == 520)
            #expect(image.height > 300)
        }
    }

    @Test("populated party live player and settings render localized captures")
    func populatedPartyLiveAndSettingsCaptures() async throws {
        let directory = try macPartyCaptureDirectory()
        let englishLive = try await macPartyCaptureLive(
            locale: .en,
            title: "Arrival",
            easyReading: false,
            typeSize: .large,
            size: CGSize(width: 1280, height: 720),
            name: "party-live-en-dark.png",
            directory: directory
        )
        let arabicLive = try await macPartyCaptureLive(
            locale: .ar,
            title: "الوصول",
            easyReading: true,
            typeSize: .accessibility2,
            size: CGSize(width: 1024, height: 720),
            name: "party-live-ar-rtl-easy-accessibility.png",
            directory: directory
        )
        let englishSettings = try await macPartyCaptureSettings(
            locale: .en,
            title: "Arrival",
            easyReading: false,
            typeSize: .large,
            name: "party-settings-en-dark.png",
            directory: directory
        )
        let arabicSettings = try await macPartyCaptureSettings(
            locale: .ar,
            title: "الوصول",
            easyReading: true,
            typeSize: .accessibility2,
            name: "party-settings-ar-rtl-easy-accessibility.png",
            directory: directory
        )

        #expect(englishLive.png != arabicLive.png)
        #expect(englishLive.pixelWidth >= 1280)
        #expect(arabicLive.pixelWidth >= 1024)
        #expect(englishSettings.pixelHeight > 300)
        #expect(arabicSettings.pixelHeight > 300)
        for name in [
            "party-live-en-dark.png",
            "party-live-ar-rtl-easy-accessibility.png",
            "party-settings-en-dark.png",
            "party-settings-ar-rtl-easy-accessibility.png",
        ] {
            let url = directory.appendingPathComponent(name)
            let data = try Data(contentsOf: url)
            #expect(data.count > 1000, "missing capture \(name)")
        }
    }
}
