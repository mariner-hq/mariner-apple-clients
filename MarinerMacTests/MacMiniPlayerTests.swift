import AVFoundation
import AVKit
import AppKit
import CoreGraphics
import Foundation
import MarinerKit
import MediaPlayer
import SwiftUI
import Testing
@testable import MarinerKit
@testable import MarinerMac

// MARK: - Fixtures

private func macMiniScreenIsLocked() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
        return false
    }
    return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
}

private enum MacMiniEvidenceAvailability: Equatable {
    case available
    case screenLocked
    case accessibilityUnavailable
}

private enum MacMiniEvidencePolicy {
    static func availability(
        screenLocked: Bool,
        accessibilityWindowPresent: Bool,
        snapshot: MacPartyAXSnapshot
    ) -> MacMiniEvidenceAvailability {
        if screenLocked { return .screenLocked }
        guard accessibilityWindowPresent, !snapshot.strings.isEmpty else {
            return .accessibilityUnavailable
        }
        return .available
    }

    static func failureMessage(
        for availability: MacMiniEvidenceAvailability,
        description: String
    ) -> String? {
        switch availability {
        case .available:
            return nil
        case .screenLocked:
            return screenLockedMessage(description)
        case .accessibilityUnavailable:
            return accessibilityUnavailableMessage(description)
        }
    }

    static func screenLockedMessage(_ description: String) -> String {
        """
        Required accessibility evidence unavailable for \(description): the macOS screen is locked. \
        Unlock the console session and rerun the hosted MarinerMac tests. \
        Bitmap captures alone do not cover controls, accessibility semantics or interactions.
        """
    }

    static func accessibilityUnavailableMessage(_ description: String) -> String {
        """
        Required accessibility evidence unavailable for \(description): the hosted window exposes no accessibility tree. \
        Rerun in an unlocked interactive macOS session. \
        Bitmap captures alone do not cover controls, accessibility semantics or interactions.
        """
    }
}

private struct MacMiniRequiredEvidenceError: Error, CustomStringConvertible, LocalizedError {
    let message: String

    var description: String { message }
    var errorDescription: String? { message }
}

@MainActor
private func macMiniWaitForAX(
    _ host: MacPartyHost<AnyView>,
    _ description: String,
    timeout: Duration = .seconds(5),
    _ condition: @escaping @MainActor (MacPartyAXSnapshot) -> Bool
) async throws {
    if macMiniScreenIsLocked() {
        throw MacMiniRequiredEvidenceError(
            message: MacMiniEvidencePolicy.screenLockedMessage(description)
        )
    }
    do {
        try await macPartyWait(description, timeout: timeout) {
            condition(host.accessibilitySnapshot())
        }
    } catch {
        let availability = MacMiniEvidencePolicy.availability(
            screenLocked: macMiniScreenIsLocked(),
            accessibilityWindowPresent: host.hasAccessibilityWindow,
            snapshot: host.accessibilitySnapshot()
        )
        if let message = MacMiniEvidencePolicy.failureMessage(
            for: availability,
            description: description
        ) {
            throw MacMiniRequiredEvidenceError(message: message)
        }
        throw error
    }
}

private func macMiniAssertBitmap(
    _ bitmap: MacPartyBitmap,
    width: CGFloat,
    height: CGFloat,
    minimumColors: Int = 6
) {
    #expect(bitmap.pixelWidth >= Int(width))
    #expect(bitmap.pixelHeight >= Int(height))
    #expect(!bitmap.png.isEmpty)
    #expect(bitmap.distinctColors >= minimumColors)
}

private final class MacMiniFocusView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor
private final class MacMiniPictureInPictureDriver: NSObject, MacPictureInPictureControlling {
    var isPictureInPictureActive = false
    weak var delegate: (any AVPictureInPictureControllerDelegate)?
    var startCalls = 0
    var stopCalls = 0

    func startPictureInPicture() {
        startCalls += 1
        isPictureInPictureActive = true
    }

    func stopPictureInPicture() {
        stopCalls += 1
        isPictureInPictureActive = false
    }
}

@MainActor
private final class MacMiniSessionQueue {
    struct Input {
        let model: MacPlayerModel
        let pictureInPicture: MacPictureInPictureController
    }

    private var inputs: [Input]
    private(set) var sessions: [MacPlayerSession] = []

    init(inputs: [Input] = []) {
        self.inputs = inputs
    }

    func build(
        request: MacPlayerRequest,
        windowController: MacPlayerWindowController,
        sessionID: UUID?
    ) -> MacPlayerSession {
        let input: Input
        if inputs.isEmpty {
            let model = MacPlayerModel(
                player: MacPlayerFakePlayer(),
                serviceOverride: MacPlayerFakeService(),
                systemIntegration: nil
            )
            input = Input(
                model: model,
                pictureInPicture: MacPictureInPictureController(isSupported: false)
            )
        } else {
            input = inputs.removeFirst()
        }
        let session = MacPlayerSession(
            request: request,
            windowController: windowController,
            sessionID: sessionID,
            model: input.model,
            pictureInPicture: input.pictureInPicture
        )
        sessions.append(session)
        return session
    }
}

@MainActor
private final class MacMiniInteractiveQueue {
    struct Built {
        let request: MacPlayerRequest
        let session: MacPlayerSession
        let model: MacPlayerModel
        let player: MacPlayerFakePlayer
        let service: MacPlayerFakeService
    }

    private let configure: @MainActor (MacPlayerRequest) -> (MacPlayerFakePlayer, MacPlayerFakeService)
    private(set) var built: [Built] = []

    init(
        configure: @escaping @MainActor (MacPlayerRequest) -> (
            MacPlayerFakePlayer, MacPlayerFakeService
        )
    ) {
        self.configure = configure
    }

    func build(
        request: MacPlayerRequest,
        windowController: MacPlayerWindowController,
        sessionID: UUID?
    ) -> MacPlayerSession {
        let (player, service) = configure(request)
        let model = MacPlayerModel(
            player: player,
            serviceOverride: service,
            systemIntegration: nil
        )
        let session = MacPlayerSession(
            request: request,
            windowController: windowController,
            sessionID: sessionID,
            model: model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        built.append(
            Built(
                request: request,
                session: session,
                model: model,
                player: player,
                service: service
            )
        )
        return session
    }
}

private func macMiniWAVData() throws -> Data {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
    let frameCount: AVAudioFrameCount = 3_200
    do {
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channel = try #require(buffer.floatChannelData)
        channel[0].update(repeating: 0, count: Int(buffer.frameLength))
        try file.write(from: buffer)
    }
    return try Data(contentsOf: url)
}

private let macMiniItem = MediaItem(
    id: "m1",
    libraryId: "movies",
    title: "Arrival",
    year: 2016,
    runtime: 116,
    favorited: false
)

private let macMiniPlaybackBundle = MediaItem(
    id: "play",
    libraryId: "movies",
    title: "Play Bundle",
    year: 2020,
    favorited: false
)

@MainActor
private func macMiniPreloadedModel(
    item: MediaItem = macMiniItem,
    position: Double = 30,
    duration: Double = 600,
    playing: Bool = true,
    systemIntegration: MacPlayerSystemIntegration? = nil
) async -> (player: MacPlayerFakePlayer, model: MacPlayerModel) {
    let player = MacPlayerFakePlayer()
    player.assetDuration = duration
    player.itemDurationSeconds = duration
    player.currentTimeSeconds = position
    let model = MacPlayerModel(
        player: player,
        serviceOverride: MacPlayerFakeService(),
        systemIntegration: systemIntegration
    )
    await model.loadOffline(
        item: item,
        localURL: URL(fileURLWithPath: "/dev/null")
    )
    await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
    if duration > 0 {
        await model.engine.handle(.timeMoved(position))
    }
    if playing {
        await model.engine.handle(.timeControl(.playing))
        model.startup.update(playing: model.isPlaying, buffering: model.isBuffering, outputReady: true)
    }
    return (player, model)
}

@MainActor
private func macMiniPiPController(
    driver: MacMiniPictureInPictureDriver = MacMiniPictureInPictureDriver()
) -> (controller: MacPictureInPictureController, driver: MacMiniPictureInPictureDriver) {
    let controller = MacPictureInPictureController(isSupported: true) { _ in driver }
    return (controller, driver)
}

private let macMiniThemeBootScript = """
(function(){var t={"schema":1,"id":"harbor","name":"Harbor","tokens":{"background":"#123456","color-scheme":"dark"},"layout":{"nav":"top","navSet":"full","targets":"standard","density":"comfortable","content":"wide","hero":"cinema","cards":"poster","motion":"full","chrome":"glass","focus":"subtle","typeScale":"standard"},"capabilities":{"showRatingText":true}};var r=document.documentElement;window.__MARINER_THEME_ENGINE__=true;window.__MARINER_THEME__=t;})();
"""

private func macMiniLocaleBootScript(locale: AppLocale) -> String {
    """
    window.__MARINER_LOCALE__={"serverDefault":"\(locale.rawValue)","acceptLanguage":"\(locale.rawValue)","profileLanguage":"\(locale.rawValue)"};
    """
}

private let macMiniHomeJSON = """
{
  "libraries": [
    {"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},
    {"id":"shows","name":"Shows","type":"tv","path":"/media/tv","scan_status":"idle","item_count":1}
  ],
  "featured": [
    {"kind":"movie","item":{"id":"featured","library_id":"movies","title":"Beacon","year":2019,"favorited":true}}
  ],
  "continue_watching": [
    {"id":"voyage","library_id":"movies","title":"The Long Voyage","year":2021,"overview":"A quiet crossing.","position_seconds":1500,"duration_seconds":3600,"favorited":false}
  ],
  "up_next": [
    {"id":"ep-2","library_id":"shows","title":"Episode 2","episode_number":2,"season_number":1,"show_title":"Harbor Lights","favorited":false}
  ],
  "favorites": [
    {"id":"favorite","library_id":"movies","title":"Beacon","year":2019,"favorited":true}
  ],
  "recently_added": [
    {"library":{"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},"recently_added":[
      {"kind":"movie","item":{"id":"beacon","library_id":"movies","title":"Beacon","year":2019,"favorited":false}}
    ]}
  ]
}
"""

private let macMiniPreferencesJSON = """
{"preferences":[
  {"key":"onboarding.tour_completed","value":true,"source":"profile","kind":"bool","section":"onboarding","options":[],"hidden":true,"min":null,"max":null},
  {"key":"playback.resume_behaviour","value":"resume","source":"profile","kind":"enum","section":"playback","options":[],"hidden":false},
  {"key":"playback.on_finish","value":"stay","source":"profile","kind":"enum","section":"playback","options":[],"hidden":false}
]}
"""

private let macMiniNextUpPreferencesJSON = """
{"preferences":[
  {"key":"onboarding.tour_completed","value":true,"source":"profile","kind":"bool","section":"onboarding","options":[],"hidden":true,"min":null,"max":null},
  {"key":"playback.resume_behaviour","value":"resume","source":"profile","kind":"enum","section":"playback","options":[],"hidden":false},
  {"key":"playback.on_finish","value":"stay","source":"profile","kind":"enum","section":"playback","options":[],"hidden":false},
  {"key":"playback.autoplay_next","value":true,"source":"profile","kind":"bool","section":"playback","options":[],"hidden":false,"min":null,"max":null},
  {"key":"playback.next_up_wait","value":1,"source":"profile","kind":"int","section":"playback","options":[],"hidden":false,"min":0,"max":30}
]}
"""

private let macMiniOnlineItemJSON = #"{"id":"m1","library_id":"movies","title":"Arrival","year":2016,"duration_seconds":600,"favorited":false}"#
private let macMiniNextUpItemJSON = #"{"id":"e2","library_id":"shows","title":"Episode 2","episode_number":2,"season_number":1,"show_title":"Harbor Lights","duration_seconds":600,"favorited":false}"#
private let macMiniVoyageItemJSON = #"{"id":"voyage","library_id":"movies","title":"The Long Voyage","year":2021,"duration_seconds":600,"favorited":false}"#
private let macMiniOnlineTechnicalJSON = #"{"probe_state":"ok","audio_tracks":[],"summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":600}}"#
private let macMiniOnlineHLSTechnicalJSON = #"{"probe_state":"ok","audio_tracks":[],"summary":{"container":"matroska","video_codec":"h264","audio_codec":"aac","duration_seconds":600}}"#
private let macMiniOfflineDownloadJSON = """
[{"id":"d1","user_id":"u1","media_item_id":"local-film","title":"Offline Film","status":"ready","tier_name":"720p","container":"wav","video_codec":"h264","audio_codec":"aac","estimated_bytes":12800,"file_size":12800,"created_at":1700000000,"device_label":"Mac","ready_at":1700000100}]
"""
private let macMiniOnlineStreamURL = URL(string: "http://mariner.mini.test:7797/api/v1/items/m1/stream")!

private final class MacMiniOrderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var values: [String] {
        lock.withLock { storage }
    }

    func append(_ value: String) {
        lock.withLock { storage.append(value) }
    }
}

@MainActor
private func macMiniRootHandler(
    log: MacPartyRequestLog,
    locale: AppLocale,
    voyageTechnicalJSON: String = macMiniOnlineTechnicalJSON,
    includeOfflineDownload: Bool = false,
    statsUnauthorized: Bool = false,
    preferencesJSON: String = macMiniPreferencesJSON,
    logoutObserver: (@Sendable () -> Void)? = nil
) -> MacPartyURLProtocol.Handler {
    { request in
        log.append(request)
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        switch (method, path) {
        case ("GET", "/api/v1/auth/me"):
            return .init(json: macPartyUserJSON())
        case ("GET", "/api/v1/theme/boot.js"):
            return .init(
                headers: ["Content-Type": "application/javascript"],
                json: macMiniThemeBootScript
            )
        case ("GET", "/api/v1/locale/boot.js"):
            return .init(
                headers: ["Content-Type": "application/javascript"],
                json: macMiniLocaleBootScript(locale: locale)
            )
        case ("GET", "/api/v1/home"):
            return .init(json: macMiniHomeJSON)
        case ("GET", "/api/v1/parties"):
            return .init(json: "[]")
        case ("GET", "/api/v1/me/preferences"):
            return .init(json: preferencesJSON)
        case ("GET", "/api/v1/downloads"):
            return .init(json: includeOfflineDownload ? macMiniOfflineDownloadJSON : "[]")
        case ("GET", "/api/v1/me/stats"):
            if statsUnauthorized {
                return .init(
                    status: 401,
                    json: #"{"code":"unauthorized","message":"authentication required"}"#
                )
            }
            return .init(
                json: #"{"total_completed_items":0,"total_plays":0,"total_watched_seconds":0,"monthly":[]}"#
            )
        case ("GET", "/api/v1/me/devices"):
            return .init(json: "[]")
        case ("GET", "/api/v1/themes"):
            return .init(json: "[]")
        case ("POST", "/api/v1/auth/logout"):
            logoutObserver?()
            return .init(status: 204)
        case ("GET", "/api/v1/items/m1"):
            return .init(json: macMiniOnlineItemJSON)
        case ("GET", "/api/v1/items/m1/technical-info"):
            return .init(json: macMiniOnlineTechnicalJSON)
        case ("GET", "/api/v1/items/m1/playback-state"):
            return .init(status: 404, json: #"{"code":"not_found","message":"no resume"}"#)
        case ("GET", "/api/v1/items/m1/markers"):
            return .init(json: #"{"markers":[],"analysis_status":"completed"}"#)
        case ("GET", "/api/v1/items/m1/trickplay"):
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        case ("GET", "/api/v1/items/m1/subtitles"):
            return .init(json: "[]")
        case ("GET", "/api/v1/items/m1/next-up"):
            return .init(status: 204, json: "")
        case ("GET", "/api/v1/items/e2"):
            return .init(json: macMiniNextUpItemJSON)
        case ("GET", "/api/v1/items/e2/technical-info"):
            return .init(json: macMiniOnlineTechnicalJSON)
        case ("GET", "/api/v1/items/e2/playback-state"):
            return .init(status: 404, json: #"{"code":"not_found","message":"no resume"}"#)
        case ("GET", "/api/v1/items/e2/markers"):
            return .init(json: #"{"markers":[],"analysis_status":"completed"}"#)
        case ("GET", "/api/v1/items/e2/trickplay"):
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        case ("GET", "/api/v1/items/e2/subtitles"):
            return .init(json: "[]")
        case ("GET", "/api/v1/items/e2/next-up"):
            return .init(status: 204, json: "")
        case ("GET", "/api/v1/items/voyage"):
            return .init(json: macMiniVoyageItemJSON)
        case ("GET", "/api/v1/items/voyage/technical-info"):
            return .init(json: voyageTechnicalJSON)
        case ("GET", "/api/v1/items/voyage/playback-state"):
            return .init(status: 404, json: #"{"code":"not_found","message":"no resume"}"#)
        case ("GET", "/api/v1/items/voyage/markers"):
            return .init(json: #"{"markers":[],"analysis_status":"completed"}"#)
        case ("GET", "/api/v1/items/voyage/trickplay"):
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        case ("GET", "/api/v1/items/voyage/subtitles"):
            return .init(json: "[]")
        case ("GET", "/api/v1/items/voyage/next-up"):
            return .init(status: 204, json: "")
        default:
            return .init(
                status: 404,
                json: #"{"code":"not_found","message":"Mini fixture has no route"}"#
            )
        }
    }
}

@MainActor
private func macMiniRootFixture(
    locale: AppLocale = .en,
    voyageTechnicalJSON: String = macMiniOnlineTechnicalJSON,
    includeOfflineDownload: Bool = false,
    statsUnauthorized: Bool = false,
    preferencesJSON: String = macMiniPreferencesJSON,
    logoutObserver: (@Sendable () -> Void)? = nil
) throws -> (
    stub: MacPartyStubSession,
    store: SessionStore,
    active: SessionStore.Session,
    app: MacAppModel,
    log: MacPartyRequestLog
) {
    let log = MacPartyRequestLog()
    let stub = MacPartyStubSession(
        handler: macMiniRootHandler(
            log: log,
            locale: locale,
            voyageTechnicalJSON: voyageTechnicalJSON,
            includeOfflineDownload: includeOfflineDownload,
            statsUnauthorized: statsUnauthorized,
            preferencesJSON: preferencesJSON,
            logoutObserver: logoutObserver
        )
    )
    let (store, active) = try macPartyMakeSession(stub: stub)
    let app = MacAppModel(
        session: store,
        theme: ThemeStore(),
        language: LanguageStore(deviceLanguage: locale.rawValue)
    )
    return (stub, store, active, app, log)
}

private func macMiniItemJSON(id: String) -> String {
    switch id {
    case "m1":
        return macMiniOnlineItemJSON
    case "e2":
        return macMiniNextUpItemJSON
    default:
        return #"{"id":"\#(id)","library_id":"movies","title":"Title \#(id)","duration_seconds":600,"favorited":false}"#
    }
}

@MainActor
private func macMiniOnlineStorage(
    log: MacPartyRequestLog,
    saved: MacPlayerSavedStateCursor,
    preferencesJSON: String = macMiniPreferencesJSON,
    technicalJSON: String = macMiniOnlineTechnicalJSON,
    nextUpJSON: String? = nil,
    token: String = "viewer-a"
) throws -> (stub: MacPartyStubSession, store: SessionStore, active: SessionStore.Session) {
    let stub = MacPartyStubSession { request in
        log.append(request)
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        if method == "GET", path == "/api/v1/me/preferences" {
            return .init(json: preferencesJSON)
        }
        guard method == "GET", path.hasPrefix("/api/v1/items/") else {
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 4 else {
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
        let itemId = parts[3]
        if parts.count == 4 {
            return .init(json: macMiniItemJSON(id: itemId))
        }
        switch parts[4] {
        case "technical-info":
            return .init(json: technicalJSON)
        case "playback-state":
            if let position = saved.position() {
                return .init(
                    json: #"{"media_item_id":"\#(itemId)","position_seconds":\#(position),"duration_seconds":600,"completed":false,"updated_at":1}"#
                )
            }
            return .init(status: 404, json: #"{"code":"not_found","message":"no resume"}"#)
        case "markers":
            return .init(json: #"{"markers":[],"analysis_status":"completed"}"#)
        case "subtitles":
            if parts.count == 6 {
                return .init(text: "WEBVTT\n\n")
            }
            return .init(json: "[]")
        case "trickplay":
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        case "next-up":
            if let nextUpJSON {
                return .init(json: nextUpJSON)
            }
            return .init(status: 204, headers: [:], json: "")
        default:
            return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
        }
    }
    let (store, active) = try macPartyMakeSession(stub: stub, token: token)
    return (stub, store, active)
}

@MainActor
private func macMiniDirectQueue() -> MacMiniInteractiveQueue {
    MacMiniInteractiveQueue { _ in
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        let service = MacPlayerFakeService()
        service.streamURLResult = macMiniOnlineStreamURL
        return (player, service)
    }
}

@MainActor
private func macMiniHLSQueue(
    sessionID: String = "hls-mini"
) -> MacMiniInteractiveQueue {
    MacMiniInteractiveQueue { _ in
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        player.itemDurationSeconds = 600
        let service = MacPlayerFakeService()
        service.resolvedBaseURL = URL(string: "http://mariner.mini.test")
        service.startResults = [
            .success(HlsSession(
                sessionId: sessionID,
                masterPlaylistUrl: "/api/v1/hls/\(sessionID)/master.m3u8",
                activeTiers: [],
                durationSeconds: 600,
                startSeconds: 0
            )),
        ]
        return (player, service)
    }
}

private func macMiniObserveRefresh(
    _ recorder: MacPlayerRefreshRecorder
) -> NSObjectProtocol {
    NotificationCenter.default.addObserver(
        forName: .homeFeedDidChange,
        object: nil,
        queue: nil
    ) { notification in
        recorder.record(notification)
    }
}

@MainActor
private func macMiniRootView(
    app: MacAppModel,
    route: MacPlayerRoute,
    easyReading: Bool,
    typeSize: DynamicTypeSize = .large
) -> AnyView {
    let resolution = app.language.current
    return AnyView(
        MacRootView(playerRoute: route)
            .environment(app.session)
            .environment(app.theme)
            .environment(app.language)
            .tint(MarinerPalette.accent)
            .environment(\.locale, Locale(identifier: resolution.locale.rawValue))
            .environment(
                \.layoutDirection,
                resolution.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: easyReading))
            .marinerThemeContext(app.theme.current)
            .environment(MacSettingsModel(language: app.language))
            .environment(\.dynamicTypeSize, typeSize)
            .frame(minWidth: MacWindowMetrics.minWidth, minHeight: MacWindowMetrics.minHeight)
    )
}

@MainActor
private func macMiniHostedView(
    playback: MacPlayerSession,
    locale: AppLocale,
    easyReading: Bool,
    typeSize: DynamicTypeSize,
    width: CGFloat,
    height: CGFloat,
    onExpand: @escaping () -> Void = {},
    onClose: @escaping () -> Void = {}
) -> AnyView {
    AnyView(
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            MacMiniPlayerView(
                playback: playback,
                onExpand: onExpand,
                onClose: onClose
            )
        }
        .frame(width: width, height: height)
        .background(MarinerPalette.background)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .modifier(MacEasyReadingModifier(enabled: easyReading))
        .marinerThemeContext(.marinerDark)
        .environment(\.dynamicTypeSize, typeSize)
    )
}

@MainActor
private func macMiniAssertEnabledControl(
    _ host: MacPartyHost<AnyView>,
    label: String
) throws {
    #expect(host.isEnabled(label: label) == true, "\(label) disabled")
    let frame = try #require(host.frame(label: label), "missing \(label)")
    #expect(frame.width >= 44, "\(label) width \(frame.width)")
    #expect(frame.height >= 44, "\(label) height \(frame.height)")
}

private func macMiniPlaybackNetworkRequests(_ log: MacPartyRequestLog) -> [String] {
    log.requests.compactMap { request in
        let path = request.path
        if path.hasPrefix("/api/v1/items/")
            || path.hasPrefix("/api/v1/hls/")
            || path.hasSuffix("/playback-state")
            || path.hasSuffix("/stream")
        {
            return "\(request.method) \(path)"
        }
        return nil
    }
}

// MARK: - Layout policy and session logic

@Suite("Mac mini-player", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct MacMiniPlayerTests {
    @Test("mini-player layout policy stacks for accessibility text and drops optional skips only when narrow")
    func layoutPolicy() {
        #expect(!MacMiniPlayerLayout.usesStackedLayout(availableWidth: 760, typeSize: .large))
        #expect(MacMiniPlayerLayout.usesStackedLayout(availableWidth: 615, typeSize: .large))
        #expect(MacMiniPlayerLayout.usesStackedLayout(availableWidth: 760, typeSize: .accessibility2))
        #expect(MacMiniPlayerLayout.usesStackedLayout(availableWidth: nil, typeSize: .accessibility2))
        #expect(!MacMiniPlayerLayout.usesStackedLayout(availableWidth: nil, typeSize: .large))
        #expect(MacMiniPlayerLayout.showsSkipControls(availableWidth: 760))
        #expect(MacMiniPlayerLayout.showsSkipControls(availableWidth: 380))
        #expect(MacMiniPlayerLayout.showsSkipControls(availableWidth: nil))
        #expect(!MacMiniPlayerLayout.showsSkipControls(availableWidth: 379))
        #expect(!MacMiniPlayerLayout.showsSkipControls(availableWidth: 0))
        #expect(MacMiniPlayerLayout.progressFraction(position: 30, duration: 600) == 0.05)
        #expect(MacMiniPlayerLayout.progressFraction(position: -5, duration: 600) == 0)
        #expect(MacMiniPlayerLayout.progressFraction(position: 900, duration: 600) == 1)
        #expect(MacMiniPlayerLayout.progressFraction(position: 30, duration: 0) == 0)
        #expect(MacMiniPlayerLayout.progressFraction(position: .nan, duration: 600) == 0)
        #expect(MacMiniPlayerLayout.progressFraction(position: 30, duration: .infinity) == 0)
        #expect(MacMiniPlayerLayout.animation(reduceMotion: true, allowsMotion: true) == nil)
        #expect(MacMiniPlayerLayout.animation(reduceMotion: false, allowsMotion: false) == nil)
        #expect(MacMiniPlayerLayout.animation(reduceMotion: false, allowsMotion: true) != nil)
    }

    @Test("locked screens and missing accessibility windows produce actionable required-evidence failures")
    func accessibilityUnavailablePolicy() {
        let emptySnapshot = MacPartyAXSnapshot(strings: [])
        let populatedSnapshot = MacPartyAXSnapshot(strings: ["Arrival"])

        let locked = MacMiniEvidencePolicy.availability(
            screenLocked: true,
            accessibilityWindowPresent: true,
            snapshot: populatedSnapshot
        )
        #expect(locked == .screenLocked)
        let lockedMessage = MacMiniEvidencePolicy.failureMessage(
            for: locked,
            description: "mini-player controls"
        )
        #expect(lockedMessage?.contains("mini-player controls") == true)
        #expect(lockedMessage?.contains("screen is locked") == true)
        #expect(lockedMessage?.contains("Unlock the console session") == true)
        #expect(lockedMessage?.contains("Bitmap captures alone") == true)
        #expect(
            MacMiniRequiredEvidenceError(message: lockedMessage ?? "").description
                == lockedMessage
        )

        let missingWindow = MacMiniEvidencePolicy.availability(
            screenLocked: false,
            accessibilityWindowPresent: false,
            snapshot: populatedSnapshot
        )
        #expect(missingWindow == .accessibilityUnavailable)
        let emptySnapshotState = MacMiniEvidencePolicy.availability(
            screenLocked: false,
            accessibilityWindowPresent: true,
            snapshot: emptySnapshot
        )
        #expect(emptySnapshotState == .accessibilityUnavailable)
        let unavailableMessage = MacMiniEvidencePolicy.failureMessage(
            for: missingWindow,
            description: "Arabic mini-player"
        )
        #expect(unavailableMessage?.contains("Arabic mini-player") == true)
        #expect(unavailableMessage?.contains("no accessibility tree") == true)
        #expect(unavailableMessage?.contains("unlocked interactive macOS session") == true)
        #expect(unavailableMessage?.contains("Bitmap captures alone") == true)

        let available = MacMiniEvidencePolicy.availability(
            screenLocked: false,
            accessibilityWindowPresent: true,
            snapshot: populatedSnapshot
        )
        #expect(available == .available)
        #expect(
            MacMiniEvidencePolicy.failureMessage(
                for: available,
                description: "mini-player controls"
            ) == nil
        )
    }

    @Test("one offline playback session survives minimize and expand without restarting and keeps PiP coherent")
    func offlineSessionSurvivesMinimize() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-mini-offline-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try macPlayerSeedDownload(
            root: root,
            downloadID: "d1",
            mediaItemID: "movie",
            title: "Arrival Copy",
            data: Data("offline-copy".utf8)
        )
        let downloads = DownloadsStore(directory: root, userID: "u1", playbackProbe: { _ in true })
        await downloads.restoreLocalCopies()
        let copy = try #require(downloads.localPlaybackCopy(for: "movie", downloadID: "d1"))

        let stub = MacPartyStubSession { _ in
            .init(status: 404, json: #"{"code":"not_found","message":"unused"}"#)
        }
        defer { await stub.invalidate() }
        let (store, active) = try macPartyMakeSession(stub: stub)

        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        let service = MacPlayerFakeService()
        let model = MacPlayerModel(
            player: player,
            serviceOverride: service,
            systemIntegration: nil
        )
        let pip = MacMiniPictureInPictureDriver()
        let pipController = MacPictureInPictureController(isSupported: true) { _ in pip }
        let controller = MacPlayerWindowController()
        let session = MacPlayerSession(
            request: .offline(itemId: "movie", downloadID: "d1"),
            windowController: controller,
            model: model,
            pictureInPicture: pipController
        )
        defer { _ = session.finish() }

        await session.start(
            session: active,
            downloads: downloads,
            sessionStore: store
        )
        #expect(model.item?.displayTitle == "Arrival Copy")
        #expect(model.isOfflinePlayback)
        #expect(!model.usedOnlineService)
        #expect(model.engine.sourceKind == .offline)
        #expect(player.assetDurationRequests == [copy.url])
        #expect(service.startCalls.isEmpty)
        #expect(service.savedStates.isEmpty)

        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(30))
        #expect(model.phase == .ready)
        let installCount = player.installed.count
        #expect(installCount == 1)

        let layer = AVPlayerLayer()
        pipController.attach(layer: layer)
        pipController.pictureInPictureDidStart()
        #expect(pipController.isActive)

        #expect(session.minimize())
        #expect(session.mode == .minimized)
        #expect(model.isNextUpSuspended)
        #expect(!session.minimize())
        #expect(!model.engine.isTornDown)
        #expect(player.installed.count == installCount)
        #expect(pip.stopCalls == 1)
        #expect(!pipController.isAvailable)
        #expect(!pipController.isActive)

        await model.skip(by: 10)
        #expect(player.seekCalls == [40])
        await model.engine.handle(.timeMoved(40))
        model.togglePlayback()
        #expect(player.pauseCalls == 1)
        #expect(service.startCalls.isEmpty)
        #expect(service.savedStates.isEmpty)

        #expect(session.expand())
        #expect(session.mode == .full)
        #expect(!model.isNextUpSuspended)
        #expect(!session.expand())
        #expect(model.engine.isTornDown == false)
        #expect(model.position == 40)
        #expect(player.installed.count == installCount)
        let secondLayer = AVPlayerLayer()
        pipController.attach(layer: secondLayer)
        #expect(pipController.isAvailable)
        pipController.toggle()
        #expect(pip.startCalls == 1)
        pipController.pictureInPictureDidStart()
        #expect(pipController.isActive)

        let notification = MacMiniNotificationBox()
        let token = NotificationCenter.default.addObserver(
            forName: .homeFeedDidChange,
            object: nil,
            queue: nil
        ) { _ in
            notification.increment()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let finish = session.finish()
        await finish?.value
        #expect(model.engine.isTornDown)
        #expect(pipController.isAvailable == false)
        #expect(pip.stopCalls == 2)
        #expect(service.savedStates.isEmpty)
        #expect(notification.value == 0)
        #expect(downloads.localResume(for: copy)?.positionSeconds == 40)
        #expect(session.finish() == nil)
        #expect(!session.minimize())
        #expect(!session.expand())
    }

    @Test("online session posts the home feed refresh once on close, not on minimize, and keeps Now Playing")
    func onlineSessionCloseNotificationAndNowPlaying() async throws {
        let log = MacPlayerRequestLog()
        let stub = MacPlayerStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/items/m1"):
                return .init(json: macMiniOnlineItemJSON)
            case ("GET", "/api/v1/items/m1/technical-info"):
                return .init(json: macMiniOnlineTechnicalJSON)
            case ("GET", "/api/v1/items/m1/playback-state"):
                return .init(status: 404, json: #"{"code":"not_found","message":"no resume"}"#)
            case ("GET", "/api/v1/me/preferences"):
                return .init(json: macMiniPreferencesJSON)
            case ("GET", "/api/v1/items/m1/markers"):
                return .init(json: #"{"markers":[],"analysis_status":"completed"}"#)
            case ("GET", "/api/v1/items/m1/trickplay"):
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            case ("GET", "/api/v1/items/m1/subtitles"):
                return .init(json: "[]")
            case ("GET", "/api/v1/items/m1/next-up"):
                return .init(status: 204, json: "")
            default:
                return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
            }
        }
        defer { await stub.invalidate() }
        let baseURL = try #require(URL(string: "http://mariner.mini.test:7797"))
        let persistence = InMemorySessionPersistence(
            initial: PersistedSession(
                serverURL: baseURL,
                token: "viewer-token",
                deviceToken: "viewer-device",
                user: macPartyUser()
            )
        )
        let store = MacSyntheticSessionFactory.makeStore(
            persistence: persistence,
            session: stub.session,
            userAgent: "MarinerMacMiniTests/1.0"
        )
        let active = try #require(store.currentSession)

        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        let service = MacPlayerFakeService()
        service.streamURLResult = macMiniOnlineStreamURL
        service.headers = ["Authorization": "Bearer viewer-token"]
        let integration = MacPlayerSystemIntegration()
        let model = MacPlayerModel(
            player: player,
            serviceOverride: service,
            systemIntegration: integration
        )
        let controller = MacPlayerWindowController()
        let session = MacPlayerSession(
            request: .online(macMiniItem),
            windowController: controller,
            model: model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        defer {
            _ = session.finish()
            integration.stop()
        }
        await session.start(session: active, downloads: nil, sessionStore: store)
        #expect(model.item?.displayTitle == "Arrival")
        #expect(model.plan?.mode == .direct)
        #expect(model.usedOnlineService)
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        await model.engine.handle(.timeMoved(30))
        #expect(integration.isRunning)
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Arrival")

        let notification = MacMiniNotificationBox()
        let token = NotificationCenter.default.addObserver(
            forName: .homeFeedDidChange,
            object: nil,
            queue: nil
        ) { _ in
            notification.increment()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        #expect(session.minimize())
        #expect(integration.isRunning)
        #expect(model.systemIntegration?.isRunning == true)
        await model.engine.handle(.timeMoved(45))
        #expect(model.position == 45)
        #expect(integration.isRunning)
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 45)
        #expect(notification.value == 0)

        let finish = session.finish()
        await finish?.value
        #expect(model.engine.isTornDown)
        #expect(!integration.isRunning)
        #expect(notification.value == 1)
        #expect(session.finish() == nil)
        #expect(notification.value == 1)
        #expect(log.count(path: "/api/v1/items/m1") == 1)
    }

    @Test("route minimize restores window chrome and focus, expand reclaims them and replacement tears down the old session")
    func routeWindowFocusAndReplacement() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let initial = MacMiniFocusView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let other = MacMiniFocusView(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
        container.addSubview(initial)
        container.addSubview(other)
        window.contentView = container
        let toolbar = NSToolbar(identifier: "mac-mini-route-test")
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

        let first = await macMiniPreloadedModel()
        let second = await macMiniPreloadedModel(item: macMiniPlaybackBundle, position: 12)
        let queue = MacMiniSessionQueue(
            inputs: [
                .init(
                    model: first.model,
                    pictureInPicture: MacPictureInPictureController(isSupported: false)
                ),
                .init(
                    model: second.model,
                    pictureInPicture: MacPictureInPictureController(isSupported: false)
                ),
            ]
        )
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        route.play(macMiniItem)
        let presentation = try #require(route.presentation)
        #expect(presentation.mode == .full)
        presentation.windowController.attach(window: window)
        #expect(!toolbar.isVisible)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(window.makeFirstResponder(other))

        route.minimize()
        #expect(route.isMinimized)
        #expect(presentation.mode == .minimized)
        #expect(toolbar.isVisible)
        #expect(window.titleVisibility == .visible)
        #expect(!window.titlebarAppearsTransparent)
        #expect(window.backgroundColor?.isEqual(originalBackground) == true)
        #expect(window.collectionBehavior == [])
        #expect(window.firstResponder === initial)

        route.expand()
        #expect(route.isFullPresentation)
        #expect(presentation.mode == .full)
        #expect(!toolbar.isVisible)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(window.makeFirstResponder(other))

        route.dismiss()
        #expect(route.presentation == nil)
        #expect(toolbar.isVisible)
        #expect(window.collectionBehavior == [])
        #expect(window.firstResponder === initial)
        #expect(first.model.engine.isTornDown)

        route.play(macMiniItem)
        let activeFirst = try #require(route.presentation)
        activeFirst.windowController.attach(window: window)
        #expect(!toolbar.isVisible)
        route.minimize()
        #expect(route.isMinimized)
        #expect(toolbar.isVisible)

        // Launching another play from the shell while minimized replaces the
        // old session cleanly with one full presentation.
        route.play(macMiniPlaybackBundle)
        let replacement = try #require(route.presentation)
        #expect(replacement !== activeFirst)
        #expect(replacement.id != activeFirst.id)
        #expect(replacement.mode == .full)
        #expect(activeFirst.model.engine.isTornDown)
        #expect(replacement.model.engine.isTornDown == false)
        #expect(queue.sessions.count == 3)
        replacement.windowController.attach(window: window)
        #expect(!toolbar.isVisible)
        route.reset()
        #expect(route.presentation == nil)
        #expect(toolbar.isVisible)
        #expect(replacement.model.engine.isTornDown)
    }

    @Test("window close while minimized notifies the route and tears down the session")
    func windowCloseWhileMinimized() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 280),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.orderFrontRegardless()
        let prepared = await macMiniPreloadedModel()
        let queue = MacMiniSessionQueue(
            inputs: [
                .init(
                    model: prepared.model,
                    pictureInPicture: MacPictureInPictureController(isSupported: false)
                ),
            ]
        )
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        route.play(macMiniItem)
        let presentation = try #require(route.presentation)
        presentation.windowController.attach(window: window)
        route.minimize()
        #expect(route.isMinimized)
        #expect(!prepared.model.engine.isTornDown)

        window.close()
        try await macPlayerWait("window close tears down minimized session") {
            route.presentation == nil && prepared.model.engine.isTornDown
        }
        #expect(route.presentation == nil)
        #expect(prepared.model.engine.isTornDown)
    }

    // MARK: Pending teardown lifecycle

    @Test("Mac Home refresh scopes match only the originating account")
    func homeRefreshScope() throws {
        let baseURL = try #require(URL(string: "http://mariner.mini.test:7797"))
        let clientA = MarinerClient(baseURL: baseURL, token: "viewer-a")
        let clientB = MarinerClient(baseURL: baseURL, token: "viewer-b")
        #expect(MacHomeFeedRefreshScope.matches(nil, client: clientA))
        #expect(MacHomeFeedRefreshScope.matches(clientA.cacheNamespace.uuidString, client: clientA))
        #expect(!MacHomeFeedRefreshScope.matches(clientA.cacheNamespace.uuidString, client: clientB))
        #expect(!MacHomeFeedRefreshScope.matches("another-scope", client: clientA))
        #expect(!MacHomeFeedRefreshScope.matches(42, client: clientA))
    }

    @Test("same-title online replacement waits for final progress before reading resume state")
    func sameTitleReplacementWaitsForFinalProgress() async throws {
        let log = MacPartyRequestLog()
        let saved = MacPlayerSavedStateCursor()
        let storage = try macMiniOnlineStorage(log: log, saved: saved)
        defer { Task { await storage.stub.invalidate() } }
        let queue = macMiniDirectQueue()
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let recorder = MacPlayerRefreshRecorder()
        let observer = macMiniObserveRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        route.play(macMiniItem, sessionID: storage.active.id)
        let first = try #require(queue.built.first)
        await first.session.start(
            session: storage.active,
            downloads: nil,
            sessionStore: storage.store
        )
        try await macPlayerWait("first online session loaded") {
            first.model.item?.id == "m1" && first.model.engine.sourceKind == .direct
        }
        await first.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await first.model.engine.handle(.timeControl(.playing))
        await first.model.engine.handle(.timeMoved(42))

        let gate = MacPlayerSuspension()
        first.service.saveSuspension = gate
        first.service.onSave = { _, position in saved.set(position) }
        route.play(macMiniItem, sessionID: storage.active.id)
        let second = try #require(queue.built.last)
        #expect(second.session !== first.session)
        await gate.waitUntilSuspended()
        #expect(first.model.engine.isTornDown)
        #expect(saved.position() == nil)

        let secondStart = Task {
            await second.session.start(
                session: storage.active,
                downloads: nil,
                sessionStore: storage.store
            )
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(second.model.item == nil)
        #expect(log.count(path: "/api/v1/items/m1/playback-state", method: "GET") == 1)
        #expect(recorder.count == 0)

        gate.release()
        await secondStart.value
        try await macPlayerWait("replacement resumes from saved state") {
            second.model.item?.id == "m1" && second.model.position == 42
        }
        #expect(log.count(path: "/api/v1/items/m1/playback-state", method: "GET") == 2)
        #expect(saved.position() == 42)
        #expect(first.service.savedStates.last?.itemId == "m1")
        #expect(abs((first.service.savedStates.last?.position ?? 0) - 42) < 0.001)
        try await macPlayerWait("old session refresh drained") { recorder.count == 1 }
        #expect(recorder.objects.compactMap { $0 } == [storage.active.id.uuidString])

        route.dismiss()
        try await macPlayerWait("replacement close refresh drained") { recorder.count == 2 }
        #expect(recorder.objects.compactMap { $0 } == [
            storage.active.id.uuidString,
            storage.active.id.uuidString,
        ])
    }

    @Test("unrelated online replacement stays unblocked while teardown drains")
    func unrelatedReplacementDoesNotWaitForTeardown() async throws {
        let log = MacPartyRequestLog()
        let saved = MacPlayerSavedStateCursor()
        let storage = try macMiniOnlineStorage(log: log, saved: saved)
        defer { Task { await storage.stub.invalidate() } }
        let queue = macMiniDirectQueue()
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let recorder = MacPlayerRefreshRecorder()
        let observer = macMiniObserveRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }
        let secondItem = MediaItem(
            id: "m2",
            libraryId: "movies",
            title: "Title m2",
            favorited: false
        )

        route.play(macMiniItem, sessionID: storage.active.id)
        let first = try #require(queue.built.first)
        await first.session.start(
            session: storage.active,
            downloads: nil,
            sessionStore: storage.store
        )
        try await macPlayerWait("first online session loaded") {
            first.model.item?.id == "m1" && first.model.engine.sourceKind == .direct
        }
        await first.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await first.model.engine.handle(.timeMoved(42))
        let gate = MacPlayerSuspension()
        first.service.saveSuspension = gate
        first.service.onSave = { _, position in saved.set(position) }
        route.play(secondItem, sessionID: storage.active.id)
        let second = try #require(queue.built.last)
        await gate.waitUntilSuspended()

        let secondStart = Task {
            await second.session.start(
                session: storage.active,
                downloads: nil,
                sessionStore: storage.store
            )
        }
        await secondStart.value
        try await macPlayerWait("unrelated item loads while teardown is gated") {
            second.model.item?.id == "m2" && second.model.engine.sourceKind == .direct
        }
        #expect(recorder.count == 0)
        #expect(saved.position() == nil)

        gate.release()
        try await macPlayerWait("old session refresh drained") { recorder.count == 1 }
        #expect(recorder.objects.compactMap { $0 } == [storage.active.id.uuidString])
        #expect(saved.position() == 42)

        route.dismiss()
        try await macPlayerWait("second session close refresh drained") { recorder.count == 2 }
    }

    @Test("stateful online replacement handles Next Up active episode barriers")
    func nextUpActiveItemKeysTeardownBarrier() async throws {
        let log = MacPartyRequestLog()
        let saved = MacPlayerSavedStateCursor()
        let storage = try macMiniOnlineStorage(log: log, saved: saved)
        defer { Task { await storage.stub.invalidate() } }
        let queue = macMiniDirectQueue()
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let recorder = MacPlayerRefreshRecorder()
        let observer = macMiniObserveRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }
        let originalItem = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            favorited: false
        )
        let nextItem = MediaItem(
            id: "m2",
            libraryId: "movies",
            title: "Title m2",
            favorited: false
        )

        route.play(macMiniItem, sessionID: storage.active.id)
        let first = try #require(queue.built.first)
        await first.session.start(
            session: storage.active,
            downloads: nil,
            sessionStore: storage.store
        )
        try await macPlayerWait("first online session loaded") {
            first.model.item?.id == "m1" && first.model.engine.sourceKind == .direct
        }
        #expect(first.session.request == MacPlayerRequest.online(macMiniItem))
        await first.model.load(itemId: "m2", client: storage.active.client)
        try await macPlayerWait("advanced episode loaded") {
            first.model.item?.id == "m2" && first.model.engine.sourceKind == .direct
        }
        #expect(first.session.request == MacPlayerRequest.online(macMiniItem))
        #expect(first.model.itemId == "m2")
        #expect(log.count(path: "/api/v1/items/m2/playback-state", method: "GET") == 1)
        await first.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await first.model.engine.handle(.timeMoved(42))

        let gate = MacPlayerSuspension()
        first.service.saveSuspension = gate
        first.service.onSave = { _, position in saved.set(position) }
        route.dismiss()
        await gate.waitUntilSuspended()
        #expect(recorder.count == 0)

        route.play(originalItem, sessionID: storage.active.id)
        let original = try #require(queue.built.last)
        await original.session.start(
            session: storage.active,
            downloads: nil,
            sessionStore: storage.store
        )
        try await macPlayerWait("original request stays unblocked") {
            original.model.item?.id == "m1" && original.model.engine.sourceKind == .direct
        }
        route.dismiss()
        try await macPlayerWait("original close refresh drained") { recorder.count == 1 }

        route.play(nextItem, sessionID: storage.active.id)
        let reopened = try #require(queue.built.last)
        let reopenedStart = Task {
            await reopened.session.start(
                session: storage.active,
                downloads: nil,
                sessionStore: storage.store
            )
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(reopened.model.item == nil)
        #expect(log.count(path: "/api/v1/items/m2/playback-state", method: "GET") == 1)

        gate.release()
        await reopenedStart.value
        try await macPlayerWait("advanced episode resumes from saved state") {
            reopened.model.item?.id == "m2" && reopened.model.position == 42
        }
        #expect(log.count(path: "/api/v1/items/m2/playback-state", method: "GET") == 2)
        #expect(saved.position() == 42)
        try await macPlayerWait("advanced episode refresh drained") { recorder.count == 2 }
        #expect(recorder.objects.compactMap { $0 } == [
            storage.active.id.uuidString,
            storage.active.id.uuidString,
        ])
        route.dismiss()
        try await macPlayerWait("reopened close refresh drained") { recorder.count == 3 }
    }

    @Test("closing a replacement while it waits cancels the pending start without late loads")
    func closeWhileWaitingCancelsPendingStart() async throws {
        let log = MacPartyRequestLog()
        let saved = MacPlayerSavedStateCursor()
        let storage = try macMiniOnlineStorage(log: log, saved: saved)
        defer { Task { await storage.stub.invalidate() } }
        let queue = macMiniDirectQueue()
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let recorder = MacPlayerRefreshRecorder()
        let observer = macMiniObserveRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        route.play(macMiniItem, sessionID: storage.active.id)
        let first = try #require(queue.built.first)
        await first.session.start(
            session: storage.active,
            downloads: nil,
            sessionStore: storage.store
        )
        try await macPlayerWait("first online session loaded") {
            first.model.item?.id == "m1" && first.model.engine.sourceKind == .direct
        }
        await first.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await first.model.engine.handle(.timeMoved(42))
        let gate = MacPlayerSuspension()
        first.service.saveSuspension = gate
        first.service.onSave = { _, position in saved.set(position) }
        route.play(macMiniItem, sessionID: storage.active.id)
        let second = try #require(queue.built.last)
        await gate.waitUntilSuspended()

        let secondStart = Task {
            await second.session.start(
                session: storage.active,
                downloads: nil,
                sessionStore: storage.store
            )
        }
        try await Task.sleep(for: .milliseconds(100))
        route.dismiss()
        secondStart.cancel()
        #expect(route.presentation == nil)
        #expect(second.model.engine.isTornDown)
        #expect(second.model.item == nil)

        gate.release()
        await secondStart.value
        try await Task.sleep(for: .milliseconds(150))
        #expect(second.model.item == nil)
        #expect(second.model.engine.isTornDown)
        #expect(log.count(path: "/api/v1/items/m1/playback-state", method: "GET") == 1)
        try await macPlayerWait("old teardown only refresh drained") { recorder.count == 1 }
    }

    @Test("online local-copy replacement stays unblocked while old HLS reader teardown drains")
    func localCopyReplacementDoesNotWaitForHLSRelease() async throws {
        let log = MacPartyRequestLog()
        let saved = MacPlayerSavedStateCursor()
        let storage = try macMiniOnlineStorage(
            log: log,
            saved: saved,
            technicalJSON: macMiniOnlineHLSTechnicalJSON
        )
        defer { Task { await storage.stub.invalidate() } }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-mini-hls-local-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try macPlayerSeedDownload(
            root: root,
            downloadID: "d1",
            mediaItemID: "m1",
            title: "Arrival Copy",
            data: Data("offline-copy".utf8)
        )
        let downloads = DownloadsStore(
            directory: root,
            userID: "u1",
            playbackProbe: { _ in true }
        )
        defer { downloads.stopMonitoring() }
        await downloads.restoreLocalCopies()
        let queue = macMiniHLSQueue(sessionID: "hls-mini")
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let recorder = MacPlayerRefreshRecorder()
        let observer = macMiniObserveRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        route.play(macMiniItem, sessionID: storage.active.id)
        let first = try #require(queue.built.first)
        await first.session.start(
            session: storage.active,
            downloads: nil,
            sessionStore: storage.store
        )
        try await macPlayerWait("HLS online session loaded") {
            first.model.item?.id == "m1" && first.model.engine.sourceKind == .hls
                && first.service.startCalls.count == 1
        }
        await first.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await first.model.engine.handle(.timeControl(.playing))
        await first.model.engine.handle(.timeMoved(30))
        let gate = MacPlayerSuspension()
        first.service.endSuspension = gate
        route.dismiss()
        await gate.waitUntilSuspended()
        #expect(first.model.engine.isTornDown)
        #expect(first.service.endCalls.count == 1)
        #expect(recorder.count == 0)

        route.play(macMiniItem, sessionID: storage.active.id)
        let second = try #require(queue.built.last)
        let secondStart = Task {
            await second.session.start(
                session: storage.active,
                downloads: downloads,
                sessionStore: storage.store
            )
        }
        await secondStart.value
        try await macPlayerWait("local copy plays while HLS release is gated") {
            second.model.isOfflinePlayback && second.model.item?.id == "m1"
                && second.model.engine.sourceKind == .offline
        }
        #expect(!second.model.usedOnlineService)
        #expect(second.service.startCalls.isEmpty)
        #expect(second.service.savedStates.isEmpty)
        #expect(recorder.count == 0)

        gate.release()
        try await macPlayerWait("old HLS session refresh drained") { recorder.count == 1 }
        #expect(recorder.objects.compactMap { $0 } == [storage.active.id.uuidString])
        #expect(first.service.endCalls.count == 1)
        route.dismiss()
        #expect(recorder.count == 1)
        #expect(downloads.localResume(for: "d1", itemID: "m1") == nil)
    }

    @Test("online server replacement waits even when a validated local copy exists")
    func onlineServerReplacementWaitsForPriorTeardown() async throws {
        let log = MacPartyRequestLog()
        let saved = MacPlayerSavedStateCursor()
        let storage = try macMiniOnlineStorage(log: log, saved: saved)
        defer { Task { await storage.stub.invalidate() } }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-mini-server-local-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try macPlayerSeedDownload(
            root: root,
            downloadID: "d1",
            mediaItemID: "m1",
            title: "Arrival Copy",
            data: Data("offline-copy".utf8)
        )
        let downloads = DownloadsStore(
            directory: root,
            userID: "u1",
            playbackProbe: { _ in true }
        )
        defer { downloads.stopMonitoring() }
        await downloads.restoreLocalCopies()
        let queue = macMiniDirectQueue()
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }

        route.play(macMiniItem, sessionID: storage.active.id)
        let first = try #require(queue.built.first)
        await first.session.start(
            session: storage.active,
            downloads: nil,
            sessionStore: storage.store
        )
        try await macPlayerWait("first online session loaded") {
            first.model.item?.id == "m1" && first.model.engine.sourceKind == .direct
        }
        await first.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await first.model.engine.handle(.timeMoved(42))
        let gate = MacPlayerSuspension()
        first.service.saveSuspension = gate
        first.service.onSave = { _, position in saved.set(position) }
        route.playOnline(macMiniItem, sessionID: storage.active.id)
        let second = try #require(queue.built.last)
        await gate.waitUntilSuspended()

        let secondStart = Task {
            await second.session.start(
                session: storage.active,
                downloads: downloads,
                sessionStore: storage.store
            )
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(second.model.item == nil)
        #expect(log.count(path: "/api/v1/items/m1/playback-state", method: "GET") == 1)

        gate.release()
        await secondStart.value
        try await macPlayerWait("online server route resumes from saved state") {
            second.model.item?.id == "m1" && second.model.engine.sourceKind == .direct
                && second.model.position == 42
        }
        #expect(second.model.usedOnlineService)
        #expect(!second.model.isOfflinePlayback)
        #expect(log.count(path: "/api/v1/items/m1/playback-state", method: "GET") == 2)
        route.dismiss()
    }

    @Test("cross-account replacement isolates pending teardown and refresh scopes")
    func crossAccountReplacementIsolation() async throws {
        let log = MacPartyRequestLog()
        let savedA = MacPlayerSavedStateCursor()
        let savedB = MacPlayerSavedStateCursor()
        let storageA = try macMiniOnlineStorage(
            log: log,
            saved: savedA,
            token: "viewer-a"
        )
        let storageB = try macMiniOnlineStorage(
            log: log,
            saved: savedB,
            token: "viewer-b"
        )
        defer {
            Task {
                await storageA.stub.invalidate()
                await storageB.stub.invalidate()
            }
        }
        let queue = macMiniDirectQueue()
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let recorder = MacPlayerRefreshRecorder()
        let observer = macMiniObserveRefresh(recorder)
        defer { NotificationCenter.default.removeObserver(observer) }

        route.play(macMiniItem, sessionID: storageA.active.id)
        let first = try #require(queue.built.first)
        await first.session.start(
            session: storageA.active,
            downloads: nil,
            sessionStore: storageA.store
        )
        try await macPlayerWait("account A session loaded") {
            first.model.item?.id == "m1" && first.model.engine.sourceKind == .direct
        }
        await first.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await first.model.engine.handle(.timeMoved(42))
        let gate = MacPlayerSuspension()
        first.service.saveSuspension = gate
        first.service.onSave = { _, position in savedA.set(position) }
        route.reset()
        await gate.waitUntilSuspended()

        route.play(macMiniItem, sessionID: storageB.active.id)
        let second = try #require(queue.built.last)
        let secondStart = Task {
            await second.session.start(
                session: storageB.active,
                downloads: nil,
                sessionStore: storageB.store
            )
        }
        await secondStart.value
        try await macPlayerWait("account B loads while account A teardown is gated") {
            second.model.item?.id == "m1" && second.model.engine.sourceKind == .direct
        }
        let playbackStateRequests = log.requests(
            path: "/api/v1/items/m1/playback-state",
            method: "GET"
        )
        #expect(playbackStateRequests.contains { request in
            request.header("Authorization") == "Bearer viewer-b"
        })
        #expect(playbackStateRequests.count == 2)
        #expect(recorder.count == 0)

        route.dismiss()
        try await macPlayerWait("account B close refresh drained") { recorder.count == 1 }
        let scopeB = try #require(recorder.objects.first.flatMap { $0 })
        #expect(scopeB == storageB.active.id.uuidString)
        #expect(MacHomeFeedRefreshScope.matches(scopeB, client: storageB.active.client))
        #expect(!MacHomeFeedRefreshScope.matches(scopeB, client: storageA.active.client))

        gate.release()
        try await macPlayerWait("account A teardown refresh drained") { recorder.count == 2 }
        let scopes = recorder.objects.compactMap { $0 }
        #expect(scopes == [storageB.active.id.uuidString, storageA.active.id.uuidString])
        #expect(MacHomeFeedRefreshScope.matches(scopes[1], client: storageA.active.client))
        #expect(!MacHomeFeedRefreshScope.matches(scopes[1], client: storageB.active.client))
        #expect(savedA.position() == 42)
        #expect(savedB.position() == nil)
        #expect(second.service.savedStates.isEmpty)
    }

    @Test("suspended full-player window controller ignores shortcuts until expanded again")
    func suspendedControllerIgnoresShortcuts() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 420, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        let controller = MacPlayerWindowController()
        controller.attach(window: window)
        var actions: [MacPlayerShortcut] = []
        controller.installKeyMonitor { actions.append($0) }
        let space = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 1,
                windowNumber: window.windowNumber,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: 49
            )
        )
        #expect(controller.handleKeyEvent(space) == nil)
        #expect(actions == [.togglePlayback])

        controller.suspendFullPresentation()
        #expect(controller.handleKeyEvent(space) === space)
        #expect(actions == [.togglePlayback])

        controller.resumeFullPresentation()
        controller.installKeyMonitor { actions.append($0) }
        #expect(controller.handleKeyEvent(space) == nil)
        #expect(actions == [.togglePlayback, .togglePlayback])
        controller.finish()
    }

    // MARK: Hosted mini-player

    @Test("Minimizing while the decoder is playing still waits for first output")
    func minimizedBeforeOutput() async throws {
        let player = MacPlayerFakePlayer()
        let model = MacPlayerModel(player: player)
        let session = MacPlayerSession(
            request: .online(macMiniItem),
            windowController: MacPlayerWindowController(),
            model: model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        defer { session.finish() }
        await model.loadOffline(item: macMiniItem, localURL: URL(fileURLWithPath: "/dev/null"))
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        #expect(model.phase == .ready)
        #expect(model.presentationPhase == .loading)
        try #require(session.minimize())
        let host = MacPartyHost(
            root: macMiniHostedView(
                playback: session, locale: .en, easyReading: false,
                typeSize: .large, width: 760, height: 150
            ),
            size: CGSize(width: 760, height: 150)
        )
        defer { host.tearDown() }
        let strings = AppStrings.english
        try await macMiniWaitForAX(host, "startup actions") { snapshot in
            snapshot.contains(strings.player.expandPlayer) && snapshot.contains(strings.player.closePlayer)
        }
        #expect(host.isEnabled(label: strings.common.pause) != true)
        #expect(host.isEnabled(label: strings.common.play) != true)
        #expect(host.isEnabled(label: strings.player.goForward10) == false)
        #expect(host.accessibilitySnapshot().contains(strings.player.starting))
        model.togglePlayback()
        await model.engine.handle(.timeControl(.paused))
        try await macMiniWaitForAX(host, "intentional pause") { _ in
            host.isEnabled(label: strings.common.play) == true
        }
        try #require(host.press(label: strings.common.play))
        try await macMiniWaitForAX(host, "resuming before output") { snapshot in
            snapshot.contains(strings.player.starting)
        }
        await model.engine.handle(.timeControl(.playing))
        model.startup.update(playing: model.isPlaying, buffering: model.isBuffering, outputReady: true)
        try await macMiniWaitForAX(host, "mini-player output") { _ in
            host.isEnabled(label: strings.common.pause) == true
                && host.isEnabled(label: strings.player.goForward10) == true
        }
        try #require(session.expand())
        #expect(model.presentationPhase == .ready)
    }

    @Test("mini-player exposes title, context, times, one progress bar, 44pt controls and transport actions")
    func hostedMiniPlayerControls() async throws {
        let prepared = await macMiniPreloadedModel()
        defer { prepared.model.tearDown() }
        let session = MacPlayerSession(
            request: .online(macMiniItem),
            windowController: MacPlayerWindowController(),
            model: prepared.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        let counter = MacMiniCounter()
        let host = MacPartyHost(
            root: macMiniHostedView(
                playback: session,
                locale: .en,
                easyReading: false,
                typeSize: .large,
                width: 760,
                height: 150,
                onExpand: { counter.expand += 1 },
                onClose: { counter.close += 1 }
            ),
            size: CGSize(width: 760, height: 150)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macMiniWaitForAX(host, "mini-player ready controls visible") { snapshot in
            snapshot.contains("Arrival")
                && snapshot.contains("2016")
                && snapshot.contains("0:30")
                && snapshot.contains("10:00")
                && snapshot.strings.contains(strings.player.playbackProgress)
        }
        try await host.settle()
        let bitmap = try host.bitmap()
        macMiniAssertBitmap(bitmap, width: 760, height: 150)

        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.strings.filter { $0 == strings.player.playbackProgress }.count == 1)
        #expect(snapshot.contains(strings.player.goBack10))
        #expect(snapshot.contains(strings.player.goForward10))
        #expect(snapshot.contains(strings.common.pause))
        #expect(snapshot.contains(strings.player.expandPlayer))
        #expect(snapshot.contains(strings.player.closePlayer))
        #expect(!snapshot.contains(strings.player.enterFullScreen))
        #expect(!snapshot.contains(strings.player.exitFullScreen))

        let bar = try #require(host.frame(identifier: MacMiniPlayerLayout.barIdentifier))
        let progress = try #require(host.frame(identifier: MacMiniPlayerLayout.progressIdentifier))
        #expect(abs(bar.width - 760) <= 2)
        #expect(bar.height > 44 && bar.height < 130)
        #expect(progress.width > 700)
        #expect(progress.height > 0 && progress.height <= 8)
        for label in [
            strings.player.goBack10,
            strings.common.pause,
            strings.player.goForward10,
            strings.player.expandPlayer,
            strings.player.closePlayer,
        ] {
            let frame = try #require(host.frame(label: label), "missing \(label)")
            #expect(frame.width >= 44, "\(label) width \(frame.width)")
            #expect(frame.height >= 44, "\(label) height \(frame.height)")
        }
        let back = try #require(host.frame(label: strings.player.goBack10))
        let pause = try #require(host.frame(label: strings.common.pause))
        let forward = try #require(host.frame(label: strings.player.goForward10))
        #expect(back.midX < pause.midX && pause.midX < forward.midX)

        #expect(host.press(label: strings.common.pause))
        try await macPlayerWait("pause transport reaches the player") {
            prepared.player.pauseCalls == 1
        }
        await prepared.model.engine.handle(.timeControl(.paused))
        try await macPartyWait("mini-player reflects paused state") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.strings.contains(strings.common.play)
                && host.isEnabled(label: strings.common.play) == true
        }
        let playCallsBeforePlay = prepared.player.playCalls
        #expect(host.press(label: strings.common.play))
        try await macPlayerWait("play transport reaches the player") {
            prepared.player.playCalls == playCallsBeforePlay + 1
        }
        await prepared.model.engine.handle(.timeControl(.playing))
        #expect(prepared.model.isPlaying)
        #expect(prepared.player.playCalls == playCallsBeforePlay + 1)
        try await macPartyWait("mini-player reflects playing state") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.strings.contains(strings.common.pause)
                && host.isEnabled(label: strings.common.pause) == true
        }

        #expect(host.press(label: strings.player.goBack10))
        try await macPlayerWait("skip back seeks ten seconds") {
            prepared.player.seekCalls.contains(20)
        }
        #expect(host.press(label: strings.player.goForward10))
        try await macPlayerWait("skip forward seeks ten seconds ahead of current position") {
            prepared.player.seekCalls.contains(30)
        }
        #expect(host.press(label: strings.player.expandPlayer))
        #expect(counter.expand == 1)
        #expect(host.press(label: strings.player.closePlayer))
        #expect(counter.close == 1)
    }

    @Test("mini-player mirrors Arabic RTL and stays usable with Easy Reading accessibility text")
    func hostedMiniPlayerArabicRTL() async throws {
        let prepared = await macMiniPreloadedModel()
        defer { prepared.model.tearDown() }
        let session = MacPlayerSession(
            request: .online(macMiniItem),
            windowController: MacPlayerWindowController(),
            model: prepared.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        let host = MacPartyHost(
            root: macMiniHostedView(
                playback: session,
                locale: .ar,
                easyReading: true,
                typeSize: .accessibility2,
                width: 760,
                height: 260
            ),
            size: CGSize(width: 760, height: 260)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.ar)
        let context = macMiniItem.contextLabel(locale: Locale(identifier: AppLocale.ar.rawValue))
        try await macMiniWaitForAX(host, "Arabic mini-player visible") { snapshot in
            snapshot.contains("Arrival")
                && (context.map { snapshot.contains($0) } ?? true)
                && snapshot.strings.contains(strings.player.playbackProgress)
        }
        try await host.settle()
        let bitmap = try host.bitmap()
        macMiniAssertBitmap(bitmap, width: 760, height: 260)

        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.player.goBack10))
        #expect(snapshot.contains(strings.player.goForward10))
        #expect(snapshot.contains(strings.common.pause))
        #expect(snapshot.contains(strings.player.expandPlayer))
        #expect(snapshot.contains(strings.player.closePlayer))
        #expect(!snapshot.contains(strings.player.enterFullScreen))
        #expect(!snapshot.contains(strings.player.exitFullScreen))
        #expect(snapshot.strings.filter { $0 == strings.player.playbackProgress }.count == 1)

        let window = try #require(host.windowAXFrame())
        let bar = try #require(host.frame(identifier: MacMiniPlayerLayout.barIdentifier))
        #expect(abs(bar.width - window.width) <= 2)
        #expect(bar.maxY <= window.maxY + 1)
        let back = try #require(host.frame(label: strings.player.goBack10))
        let pause = try #require(host.frame(label: strings.common.pause))
        let forward = try #require(host.frame(label: strings.player.goForward10))
        #expect(back.midX > pause.midX && pause.midX > forward.midX)
        for label in [
            strings.player.goBack10,
            strings.common.pause,
            strings.player.goForward10,
            strings.player.expandPlayer,
            strings.player.closePlayer,
        ] {
            let frame = try #require(host.frame(label: label), "missing \(label)")
            #expect(frame.width >= 44, "\(label) width \(frame.width)")
            #expect(frame.height >= 44, "\(label) height \(frame.height)")
        }
    }

    @Test("narrow mini-player drops optional skip controls while keeping transport, expand and close")
    func hostedMiniPlayerNarrowLayout() async throws {
        let prepared = await macMiniPreloadedModel()
        defer { prepared.model.tearDown() }
        let session = MacPlayerSession(
            request: .online(macMiniItem),
            windowController: MacPlayerWindowController(),
            model: prepared.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        let host = MacPartyHost(
            root: macMiniHostedView(
                playback: session,
                locale: .en,
                easyReading: false,
                typeSize: .large,
                width: 340,
                height: 180
            ),
            size: CGSize(width: 340, height: 180)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macMiniWaitForAX(host, "narrow mini-player hides optional skips") { snapshot in
            snapshot.contains("Arrival")
                && snapshot.contains(strings.common.pause)
                && !snapshot.contains(strings.player.goBack10)
                && !snapshot.contains(strings.player.goForward10)
        }
        try await host.settle()
        let bitmap = try host.bitmap()
        macMiniAssertBitmap(bitmap, width: 340, height: 180)
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.player.expandPlayer))
        #expect(snapshot.contains(strings.player.closePlayer))
        #expect(snapshot.strings.filter { $0 == strings.player.playbackProgress }.count == 1)
    }

    @Test("mini-player shows honest loading and failure states without fake transport")
    func hostedMiniPlayerLoadingAndFailure() async throws {
        let player = MacPlayerFakePlayer()
        let model = MacPlayerModel(
            player: player,
            serviceOverride: MacPlayerFakeService(),
            systemIntegration: nil
        )
        defer { model.tearDown() }
        let session = MacPlayerSession(
            request: .online(macMiniItem),
            windowController: MacPlayerWindowController(),
            model: model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        let loadingHost = MacPartyHost(
            root: macMiniHostedView(
                playback: session,
                locale: .en,
                easyReading: false,
                typeSize: .large,
                width: 760,
                height: 150
            ),
            size: CGSize(width: 760, height: 150)
        )
        defer { loadingHost.tearDown() }
        let strings = AppStrings.forLocale(.en)
        try await macMiniWaitForAX(loadingHost, "loading mini-player visible") { snapshot in
            snapshot.contains("Arrival")
                && snapshot.contains(strings.player.preparingAccessibility)
                && snapshot.contains(strings.player.expandPlayer)
                && snapshot.contains(strings.player.closePlayer)
        }
        try await loadingHost.settle()
        let loadingBitmap = try loadingHost.bitmap()
        macMiniAssertBitmap(loadingBitmap, width: 760, height: 150)
        #expect(loadingHost.isEnabled(label: strings.player.goBack10) == false)
        #expect(!loadingHost.accessibilitySnapshot().contains(strings.player.enterFullScreen))

        await model.loadOffline(
            item: macMiniItem,
            localURL: URL(fileURLWithPath: "/dev/null")
        )
        await model.engine.handle(.itemStatus(.failed, message: "decode failed"))
        try await macMiniWaitForAX(loadingHost, "failed mini-player visible") { snapshot in
            snapshot.contains("decode failed")
                && snapshot.contains(strings.player.couldNotPlay)
                && snapshot.contains(strings.player.expandPlayer)
                && snapshot.contains(strings.player.closePlayer)
        }
        try await loadingHost.settle()
        let failureBitmap = try loadingHost.bitmap()
        macMiniAssertBitmap(failureBitmap, width: 760, height: 150)
        #expect(failureBitmap.png != loadingBitmap.png)
    }

    @Test("mini-player renders localized, responsive and stateful variants distinctly")
    func miniPlayerRenderingMatrix() async throws {
        let prepared = await macMiniPreloadedModel()
        defer { prepared.model.tearDown() }
        let session = MacPlayerSession(
            request: .online(macMiniItem),
            windowController: MacPlayerWindowController(),
            model: prepared.model,
            pictureInPicture: MacPictureInPictureController(isSupported: false)
        )
        func render(
            locale: AppLocale,
            easyReading: Bool,
            typeSize: DynamicTypeSize,
            width: CGFloat,
            height: CGFloat
        ) async throws -> MacPartyBitmap {
            let host = MacPartyHost(
                root: macMiniHostedView(
                    playback: session,
                    locale: locale,
                    easyReading: easyReading,
                    typeSize: typeSize,
                    width: width,
                    height: height
                ),
                size: CGSize(width: width, height: height)
            )
            defer { host.tearDown() }
            try await host.settle()
            return try host.bitmap()
        }
        let english = try await render(
            locale: .en,
            easyReading: false,
            typeSize: .large,
            width: 760,
            height: 150
        )
        let arabic = try await render(
            locale: .ar,
            easyReading: true,
            typeSize: .accessibility2,
            width: 760,
            height: 260
        )
        let narrow = try await render(
            locale: .en,
            easyReading: false,
            typeSize: .large,
            width: 340,
            height: 180
        )
        macMiniAssertBitmap(english, width: 760, height: 150)
        macMiniAssertBitmap(arabic, width: 760, height: 260)
        macMiniAssertBitmap(narrow, width: 340, height: 180)
        #expect(english.png != arabic.png)
        #expect(english.png != narrow.png)
    }

    // MARK: Root integration

    @Test("full player minimizes to the shell mini-player, keeps the session, browsing works and expand returns without restarting")
    func rootMinimizeExpandAndBrowse() async throws {
        let fixture = try macMiniRootFixture()
        defer { Task { await fixture.stub.invalidate() } }
        let prepared = await macMiniPreloadedModel()
        let queue = MacMiniSessionQueue(
            inputs: [
                .init(
                    model: prepared.model,
                    pictureInPicture: macMiniPiPController().controller
                ),
            ]
        )
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        route.play(macMiniItem)
        let presentation = try #require(route.presentation)
        let app = fixture.app
        let host = MacPartyHost(
            root: macMiniRootView(app: app, route: route, easyReading: false),
            size: CGSize(width: 1280, height: 820)
        )
        defer {
            route.reset()
            host.tearDown()
        }
        let strings = AppStrings.forLocale(.en)
        try await macMiniWaitForAX(host, "full player overlay visible") { snapshot in
            snapshot.contains("Arrival")
                && snapshot.contains(strings.player.minimizePlayer)
                && snapshot.contains(strings.player.mute)
        }
        try await macPartyWait("full root loaded home, theme and locale") {
            fixture.log.count(path: "/api/v1/home") == 1
                && app.theme.isBootSettled
                && app.language.current.locale == .en
        }
        try await host.settle()
        let fullBitmap = try host.bitmap()
        macMiniAssertBitmap(fullBitmap, width: 1280, height: 820, minimumColors: 8)
        #expect(route.isFullPresentation)
        let installsBefore = prepared.player.installed.count
        #expect(installsBefore == 1)
        let clearsBefore = prepared.player.clearCalls
        let fullSnapshot = host.accessibilitySnapshot()
        #expect(fullSnapshot.contains(strings.player.enterFullScreen))
        #expect(fullSnapshot.contains(strings.player.goBack10))
        #expect(!fullSnapshot.contains(strings.player.expandPlayer))
        #expect(host.press(label: strings.player.minimizePlayer))
        try await macPartyWait("minimized mini-player and shell visible") {
            route.isMinimized
                && host.accessibilitySnapshot().contains(strings.player.expandPlayer)
                && host.accessibilitySnapshot().contains(strings.player.closePlayer)
        }
        try await host.settle()
        #expect(route.isMinimized)
        #expect(route.presentation === presentation)
        #expect(presentation.mode == .minimized)
        #expect(prepared.model.engine.isTornDown == false)
        #expect(prepared.model.phase == .ready)
        #expect(prepared.model.position == 30)
        #expect(prepared.player.installed.count == installsBefore)
        #expect(prepared.player.clearCalls == clearsBefore)
        let miniBitmap = try host.bitmap()
        macMiniAssertBitmap(miniBitmap, width: 1280, height: 820, minimumColors: 8)
        #expect(miniBitmap.png != fullBitmap.png)
        try await macPartyWait("shell home loaded while minimized") {
            host.accessibilitySnapshot().contains(strings.welcome("Ada"))
        }
        let miniSnapshot = host.accessibilitySnapshot()
        #expect(miniSnapshot.contains("Arrival"))
        #expect(miniSnapshot.contains("2016"))
        #expect(miniSnapshot.contains("0:30"))
        #expect(miniSnapshot.contains("10:00"))
        #expect(miniSnapshot.contains(strings.player.expandPlayer))
        #expect(miniSnapshot.contains(strings.common.pause))
        #expect(!miniSnapshot.contains(strings.player.enterFullScreen))
        #expect(!miniSnapshot.contains(strings.player.exitFullScreen))
        #expect(!miniSnapshot.contains(strings.player.minimizePlayer))
        #expect(!miniSnapshot.contains(strings.player.mute))
        #expect(miniSnapshot.contains(strings.welcome("Ada")))
        #expect(miniSnapshot.contains(strings.tabs.home))
        #expect(miniSnapshot.contains(strings.libraries.title))

        #expect(host.press(label: strings.libraries.title))
        try await macPartyWait("sidebar navigation works with mini-player visible") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.libraries.title)
                && snapshot.contains(strings.player.expandPlayer)
                && !snapshot.contains(strings.welcome("Ada"))
        }
        try await host.settle()
        let bar = try #require(host.frame(identifier: MacMiniPlayerLayout.barIdentifier))
        let window = try #require(host.windowAXFrame())
        #expect(bar.maxY <= window.maxY + 1)
        #expect(bar.minY > window.minY)
        if let homeFrame = host.frame(label: strings.tabs.home) {
            #expect(homeFrame.maxY <= bar.minY + 1)
        }
        #expect(host.press(label: strings.tabs.home))
        try await macPartyWait("Home destination returns while mini-player persists") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.welcome("Ada"))
                && snapshot.contains(strings.player.expandPlayer)
        }
        #expect(host.press(label: strings.player.expandPlayer))
        try await macPartyWait("full overlay returns") {
            route.isFullPresentation
                && host.accessibilitySnapshot().contains(strings.player.minimizePlayer)
        }
        try await host.settle()
        #expect(route.isFullPresentation)
        #expect(route.presentation === presentation)
        #expect(presentation.mode == .full)
        #expect(prepared.model.engine.isTornDown == false)
        #expect(prepared.model.phase == .ready)
        #expect(prepared.model.position == 30)
        #expect(prepared.player.installed.count == installsBefore)
        let expandedBitmap = try host.bitmap()
        macMiniAssertBitmap(expandedBitmap, width: 1280, height: 820, minimumColors: 8)
        let expandedSnapshot = host.accessibilitySnapshot()
        #expect(expandedSnapshot.contains(strings.player.enterFullScreen))
        #expect(expandedSnapshot.contains(strings.player.minimizePlayer))
        #expect(!expandedSnapshot.contains(strings.player.expandPlayer))
        #expect(!expandedSnapshot.contains(strings.welcome("Ada")))
        #expect(host.press(label: strings.player.closePlayer))
        try await macPartyWait("full close ends session and reveals shell") {
            route.presentation == nil && prepared.model.engine.isTornDown
        }
        try await host.settle()
        #expect(host.accessibilitySnapshot().contains(strings.welcome("Ada")))
        #expect(!host.accessibilitySnapshot().contains(strings.player.expandPlayer))
    }

    @Test("direct playback minimizes from the full overlay, browses with enabled transport, expands on one stream and closes from the mini-player")
    func rootDirectMiniPlayerInteraction() async throws {
        let fixture = try macMiniRootFixture()
        defer { Task { await fixture.stub.invalidate() } }
        let queue = MacMiniInteractiveQueue { _ in
            let player = MacPlayerFakePlayer()
            player.assetDuration = 600
            let service = MacPlayerFakeService()
            service.streamURLResult = URL(
                string: "http://mariner.mini.test/api/v1/items/voyage/stream"
            )
            return (player, service)
        }
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let host = MacPartyHost(
            root: macMiniRootView(app: fixture.app, route: route, easyReading: false),
            size: CGSize(width: 1280, height: 820)
        )
        defer {
            route.reset()
            host.tearDown()
            fixture.store.downloads?.stopMonitoring()
        }
        let strings = AppStrings.forLocale(.en)
        let resumeLabel = "\(strings.home.resume), The Long Voyage"
        try await macMiniWaitForAX(host, "direct host home ready") { snapshot in
            snapshot.contains("The Long Voyage")
                && host.isEnabled(label: resumeLabel) == true
        }
        try await macPartyWait("direct host initial loads settled") {
            fixture.log.count(path: "/api/v1/home") == 1 && fixture.app.theme.isBootSettled
        }
        #expect(host.press(label: resumeLabel))
        try await macPartyWait("full direct session built") { queue.built.count == 1 }
        let built = queue.built[0]
        let expectedVoyage = MediaItem(
            id: "voyage",
            libraryId: "movies",
            title: "The Long Voyage",
            year: 2021,
            overview: "A quiet crossing.",
            positionSeconds: 1500,
            durationSeconds: 3600,
            favorited: false
        )
        #expect(built.request == .onlineServer(expectedVoyage))
        try await macPartyWait("direct source loaded") {
            built.model.item?.id == "voyage"
                && built.model.plan?.mode == .direct
                && built.model.engine.sourceKind == .direct
        }
        await built.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await built.model.engine.handle(.timeControl(.playing))
        built.model.startup.update(playing: built.model.isPlaying, buffering: built.model.isBuffering, outputReady: true)
        await built.model.engine.handle(.timeMoved(30))
        try await macMiniWaitForAX(host, "direct full player visible") { snapshot in
            snapshot.contains("The Long Voyage")
                && snapshot.contains(strings.player.minimizePlayer)
                && snapshot.contains(strings.player.adaptiveStream) == false
                && snapshot.contains(strings.common.pause)
        }
        let installsBefore = built.player.installed.count
        let clearsBefore = built.player.clearCalls
        #expect(installsBefore == 1)
        #expect(route.isFullPresentation)
        #expect(host.press(label: strings.player.minimizePlayer))
        try await macPartyWait("direct session minimized") {
            route.isMinimized
                && host.accessibilitySnapshot().contains(strings.player.expandPlayer)
                && host.accessibilitySnapshot().contains("The Long Voyage")
                && host.accessibilitySnapshot().contains("0:30")
        }
        try await host.settle()
        #expect(built.session.mode == .minimized)
        #expect(!built.model.engine.isTornDown)
        #expect(built.model.position == 30)
        #expect(built.player.installed.count == installsBefore)
        #expect(built.player.clearCalls == clearsBefore)
        #expect(built.service.streamRequests == ["voyage"])
        #expect(built.service.startCalls.isEmpty)
        #expect(fixture.log.count(path: "/api/v1/items/voyage") == 1)
        #expect(fixture.log.count(path: "/api/v1/items/voyage/technical-info") == 1)
        #expect(fixture.log.count(path: "/api/v1/items/voyage/playback-state") == 1)
        #expect(host.accessibilitySnapshot().strings.filter {
            $0 == strings.player.playbackProgress
        }.count == 1)
        for label in [
            strings.common.pause,
            strings.player.goBack10,
            strings.player.goForward10,
            strings.player.expandPlayer,
            strings.player.closePlayer,
        ] {
            try macMiniAssertEnabledControl(host, label: label)
        }

        #expect(host.press(label: strings.common.pause))
        try await macPlayerWait("mini pause reaches player") { built.player.pauseCalls == 1 }
        await built.model.engine.handle(.timeControl(.paused))
        try await macPartyWait("mini reflects paused state") {
            host.isEnabled(label: strings.common.play) == true
        }
        let playCallsBefore = built.player.playCalls
        #expect(host.press(label: strings.common.play))
        try await macPlayerWait("mini play reaches player") {
            built.player.playCalls == playCallsBefore + 1
        }
        await built.model.engine.handle(.timeControl(.playing))
        try await macPartyWait("mini reflects playing state") {
            host.isEnabled(label: strings.common.pause) == true
        }
        #expect(host.press(label: strings.player.goBack10))
        try await macPlayerWait("mini back skip reaches player") {
            built.player.seekCalls.contains(20)
        }
        await built.model.engine.handle(.timeMoved(20))
        #expect(host.press(label: strings.player.goForward10))
        try await macPlayerWait("mini forward skip reaches player") {
            built.player.seekCalls.contains(30)
        }
        await built.model.engine.handle(.timeMoved(30))
        #expect(built.model.position == 30)
        #expect(built.service.savedStates.contains { $0.itemId == "voyage" && $0.position == 30 })

        #expect(host.press(label: strings.libraries.title))
        try await macPartyWait("browsing keeps direct mini-player") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.libraries.title)
                && snapshot.contains(strings.player.expandPlayer)
                && !snapshot.contains(strings.welcome("Ada"))
        }
        #expect(host.press(label: strings.tabs.home))
        try await macPartyWait("Home keeps direct mini-player") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.welcome("Ada"))
                && snapshot.contains(strings.player.expandPlayer)
        }
        #expect(built.model.position == 30)
        #expect(built.player.installed.count == installsBefore)

        #expect(host.press(label: strings.player.expandPlayer))
        try await macPartyWait("direct full overlay returns") {
            route.isFullPresentation
                && host.accessibilitySnapshot().contains(strings.player.minimizePlayer)
        }
        try await host.settle()
        #expect(route.presentation === built.session)
        #expect(built.session.mode == .full)
        #expect(built.model.position == 30)
        #expect(!built.model.engine.isTornDown)
        #expect(built.player.installed.count == installsBefore)
        try macMiniAssertEnabledControl(host, label: strings.player.minimizePlayer)
        #expect(fixture.log.count(path: "/api/v1/items/voyage") == 1)
        #expect(fixture.log.count(path: "/api/v1/items/voyage/technical-info") == 1)
        #expect(fixture.log.count(path: "/api/v1/items/voyage/playback-state") == 1)
        #expect(built.service.streamRequests == ["voyage"])

        #expect(host.press(label: strings.player.minimizePlayer))
        try await macPartyWait("direct minimized again") {
            route.isMinimized && host.isEnabled(label: strings.player.closePlayer) == true
        }
        #expect(host.press(label: strings.player.closePlayer))
        try await macPartyWait("direct close cleans up once") {
            route.presentation == nil
                && built.model.engine.isTornDown
                && fixture.log.count(path: "/api/v1/home") >= 2
        }
        try await host.settle()
        #expect(!host.accessibilitySnapshot().contains(strings.player.expandPlayer))
        #expect(host.accessibilitySnapshot().contains(strings.welcome("Ada")))
        #expect(fixture.log.count(path: "/api/v1/items/voyage") == 1)
        #expect(built.service.startCalls.isEmpty)
    }

    @Test("HLS playback keeps one reader across minimize, browse and expand, then releases it on close")
    func rootHLSMiniPlayerSingleReader() async throws {
        let fixture = try macMiniRootFixture(
            voyageTechnicalJSON: macMiniOnlineHLSTechnicalJSON
        )
        defer { Task { await fixture.stub.invalidate() } }
        let queue = MacMiniInteractiveQueue { _ in
            let player = MacPlayerFakePlayer()
            player.assetDuration = 600
            let service = MacPlayerFakeService()
            service.resolvedBaseURL = URL(string: "http://mariner.mini.test")
            service.startResults = [
                .success(HlsSession(
                    sessionId: "hls-mini",
                    masterPlaylistUrl: "/api/v1/hls/hls-mini/master.m3u8",
                    activeTiers: [],
                    durationSeconds: 600,
                    startSeconds: 0
                )),
            ]
            return (player, service)
        }
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let host = MacPartyHost(
            root: macMiniRootView(app: fixture.app, route: route, easyReading: false),
            size: CGSize(width: 1280, height: 820)
        )
        defer {
            route.reset()
            host.tearDown()
            fixture.store.downloads?.stopMonitoring()
        }
        let strings = AppStrings.forLocale(.en)
        let resumeLabel = "\(strings.home.resume), The Long Voyage"
        try await macMiniWaitForAX(host, "HLS host home ready") { snapshot in
            snapshot.contains("The Long Voyage")
                && host.isEnabled(label: resumeLabel) == true
        }
        try await macPartyWait("HLS host initial loads settled") {
            fixture.log.count(path: "/api/v1/home") == 1 && fixture.app.theme.isBootSettled
        }
        #expect(host.press(label: resumeLabel))
        try await macPartyWait("full HLS session built") { queue.built.count == 1 }
        let built = queue.built[0]
        try await macPartyWait("single HLS reader started") {
            built.model.item?.id == "voyage"
                && built.model.plan?.mode == .hls
                && built.model.engine.sourceKind == .hls
                && built.service.startCalls.count == 1
        }
        await built.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await built.model.engine.handle(.timeControl(.playing))
        built.model.startup.update(playing: built.model.isPlaying, buffering: built.model.isBuffering, outputReady: true)
        await built.model.engine.handle(.timeMoved(30))
        try await macMiniWaitForAX(host, "HLS full player visible") { snapshot in
            snapshot.contains("The Long Voyage")
                && snapshot.contains(strings.player.minimizePlayer)
                && snapshot.contains(strings.player.adaptiveStream)
                && snapshot.contains(strings.common.pause)
        }
        let installsBefore = built.player.installed.count
        let clearsBefore = built.player.clearCalls
        let reader = try #require(built.service.startCalls.first)
        #expect(installsBefore == 1)
        #expect(built.player.installed.last?.url.path == "/api/v1/hls/hls-mini/master.m3u8")
        #expect(host.press(label: strings.player.minimizePlayer))
        try await macPartyWait("HLS session minimized") {
            route.isMinimized
                && host.accessibilitySnapshot().contains(strings.player.expandPlayer)
                && host.accessibilitySnapshot().contains("The Long Voyage")
        }
        try await host.settle()
        #expect(built.session.mode == .minimized)
        #expect(!built.model.engine.isTornDown)
        #expect(built.model.position == 30)
        #expect(built.service.startCalls.count == 1)
        #expect(built.service.endCalls.isEmpty)
        #expect(built.player.installed.count == installsBefore)
        #expect(built.player.clearCalls == clearsBefore)
        for label in [
            strings.common.pause,
            strings.player.goBack10,
            strings.player.goForward10,
            strings.player.expandPlayer,
            strings.player.closePlayer,
        ] {
            try macMiniAssertEnabledControl(host, label: label)
        }
        #expect(host.press(label: strings.player.goBack10))
        try await macPlayerWait("HLS mini back skip seeks") {
            built.player.seekCalls.contains(20)
        }
        await built.model.engine.handle(.timeMoved(20))
        #expect(host.press(label: strings.player.goForward10))
        try await macPlayerWait("HLS mini forward skip seeks") {
            built.player.seekCalls.contains(30)
        }
        await built.model.engine.handle(.timeMoved(30))
        #expect(built.service.startCalls.count == 1)
        #expect(host.press(label: strings.libraries.title))
        try await macPartyWait("browsing keeps HLS mini-player") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.libraries.title)
                && snapshot.contains(strings.player.expandPlayer)
                && !snapshot.contains(strings.welcome("Ada"))
        }
        #expect(host.press(label: strings.tabs.home))
        try await macPartyWait("Home keeps HLS mini-player") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.welcome("Ada"))
                && snapshot.contains(strings.player.expandPlayer)
        }
        #expect(built.service.startCalls.count == 1)
        #expect(built.player.installed.count == installsBefore)

        #expect(host.press(label: strings.player.expandPlayer))
        try await macPartyWait("HLS full overlay returns") {
            route.isFullPresentation
                && host.accessibilitySnapshot().contains(strings.player.minimizePlayer)
        }
        try await host.settle()
        #expect(route.presentation === built.session)
        #expect(built.model.position == 30)
        #expect(!built.model.engine.isTornDown)
        #expect(built.service.startCalls.count == 1)
        #expect(built.service.endCalls.isEmpty)
        #expect(built.player.installed.count == installsBefore)
        #expect(fixture.log.count(path: "/api/v1/items/voyage") == 1)
        #expect(fixture.log.count(path: "/api/v1/items/voyage/technical-info") == 1)
        #expect(fixture.log.count(path: "/api/v1/items/voyage/playback-state") == 1)

        #expect(host.press(label: strings.player.closePlayer))
        try await macPartyWait("HLS close releases the single reader") {
            route.presentation == nil
                && built.model.engine.isTornDown
                && built.service.endCalls.count == 1
                && fixture.log.count(path: "/api/v1/home") >= 2
        }
        try await host.settle()
        let release = try #require(built.service.endCalls.first)
        #expect(release.sessionId == "hls-mini")
        #expect(release.clientSessionId == reader.clientSessionId)
        #expect(built.service.startCalls.count == 1)
        #expect(!host.accessibilitySnapshot().contains(strings.player.expandPlayer))
        #expect(host.accessibilitySnapshot().contains(strings.welcome("Ada")))
        #expect(fixture.log.count(path: "/api/v1/items/voyage") == 1)
    }

    @Test("signing out from Account while HLS is minimized releases the reader before remote logout")
    func rootHLSSignOutOrdersReleaseBeforeLogout() async throws {
        let order = MacMiniOrderLog()
        let fixture = try macMiniRootFixture(
            voyageTechnicalJSON: macMiniOnlineHLSTechnicalJSON,
            logoutObserver: { order.append("logout") }
        )
        defer { Task { await fixture.stub.invalidate() } }
        let queue = MacMiniInteractiveQueue { _ in
            let player = MacPlayerFakePlayer()
            player.assetDuration = 600
            let service = MacPlayerFakeService()
            service.resolvedBaseURL = URL(string: "http://mariner.mini.test")
            service.startResults = [
                .success(HlsSession(
                    sessionId: "hls-mini",
                    masterPlaylistUrl: "/api/v1/hls/hls-mini/master.m3u8",
                    activeTiers: [],
                    durationSeconds: 600,
                    startSeconds: 0
                )),
            ]
            service.onEndHlsSession = { sessionId, _ in
                order.append("release:\(sessionId)")
            }
            return (player, service)
        }
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let host = MacPartyHost(
            root: macMiniRootView(app: fixture.app, route: route, easyReading: false),
            size: CGSize(width: 760, height: 520)
        )
        defer {
            route.reset()
            host.tearDown()
            fixture.store.downloads?.stopMonitoring()
        }
        let strings = AppStrings.forLocale(.en)
        let resumeLabel = "\(strings.home.resume), The Long Voyage"
        try await macMiniWaitForAX(host, "HLS sign-out host home ready") { snapshot in
            snapshot.contains("The Long Voyage")
                && host.isEnabled(label: resumeLabel) == true
        }
        try await macPartyWait("HLS sign-out initial loads settled") {
            fixture.log.count(path: "/api/v1/home") == 1 && fixture.app.theme.isBootSettled
        }
        #expect(host.press(label: resumeLabel))
        try await macPartyWait("HLS sign-out session built") { queue.built.count == 1 }
        let built = queue.built[0]
        try await macPartyWait("HLS sign-out reader started") {
            built.model.plan?.mode == .hls
                && built.model.engine.sourceKind == .hls
                && built.service.startCalls.count == 1
        }
        await built.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await built.model.engine.handle(.timeControl(.playing))
        built.model.startup.update(playing: built.model.isPlaying, buffering: built.model.isBuffering, outputReady: true)
        await built.model.engine.handle(.timeMoved(30))
        try await macMiniWaitForAX(host, "HLS sign-out full player ready") { snapshot in
            snapshot.contains(strings.player.minimizePlayer)
                && snapshot.contains(strings.player.adaptiveStream)
        }
        let reader = try #require(built.service.startCalls.first)
        #expect(host.press(label: strings.player.minimizePlayer))
        try await macMiniWaitForAX(host, "HLS sign-out minimized") { snapshot in
            snapshot.contains(strings.player.expandPlayer)
                && snapshot.contains("The Long Voyage")
        }
        #expect(host.press(label: "\(strings.tabs.account), Ada"))
        try await macPartyWait("HLS sign-out Account stats requested") {
            fixture.log.count(path: "/api/v1/me/stats") >= 1
        }
        for _ in 0..<4 {
            _ = host.scrollVertically(toFraction: 1)
            try await host.settle()
        }
        try await macPartyWait("HLS sign-out control ready") {
            host.isEnabledInApplication(label: strings.account.signOut) == true
        }
        #expect(host.pressInApplication(label: strings.account.signOut))
        try await macPartyWait("HLS sign-out confirmation visible") {
            host.accessibilitySnapshotIncludingSheets()
                .contains(strings.account.signOutConfirmMessage)
        }
        #expect(host.pressInConfirmation(label: strings.account.signOutConfirmAction))
        try await macPartyWait("HLS sign-out releases reader before logout") {
            route.presentation == nil
                && built.model.engine.isTornDown
                && fixture.store.currentSession == nil
                && fixture.log.count(path: "/api/v1/auth/logout", method: "POST") == 1
                && built.service.endCalls.count == 1
        }
        #expect(order.values == ["release:hls-mini", "logout"])
        let release = try #require(built.service.endCalls.first)
        #expect(release.sessionId == "hls-mini")
        #expect(release.clientSessionId == reader.clientSessionId)
        #expect(built.service.startCalls.count == 1)
        try await macPartyWait("HLS sign-out returns to sign-in") {
            let snapshot = host.accessibilitySnapshot()
            return !snapshot.contains(strings.player.expandPlayer)
                && !host.exists(identifier: MacMiniPlayerLayout.barIdentifier)
                && snapshot.contains(strings.login.connect)
        }
    }

    @Test("offline copy minimizes from Downloads, browses, expands and closes with local cleanup and no network playback")
    func rootOfflineMiniPlayerInteraction() async throws {
        let fixture = try macMiniRootFixture(includeOfflineDownload: true)
        defer { Task { await fixture.stub.invalidate() } }
        let downloads = try #require(fixture.store.downloads)
        defer { downloads.stopMonitoring() }
        try macPlayerSeedDownload(
            root: downloads.directory,
            downloadID: "d1",
            mediaItemID: "local-film",
            title: "Offline Film",
            container: "wav",
            data: try macMiniWAVData()
        )
        let queue = MacMiniInteractiveQueue { _ in
            let player = MacPlayerFakePlayer()
            player.assetDuration = 600
            return (player, MacPlayerFakeService())
        }
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let host = MacPartyHost(
            root: macMiniRootView(app: fixture.app, route: route, easyReading: false),
            size: CGSize(width: 1280, height: 820)
        )
        defer {
            route.reset()
            host.tearDown()
            fixture.store.downloads?.stopMonitoring()
        }
        let strings = AppStrings.forLocale(.en)
        try await macMiniWaitForAX(host, "offline host home ready") { snapshot in
            snapshot.contains("The Long Voyage")
                && host.isEnabled(label: strings.downloads.title) == true
        }
        try await macPartyWait("offline host initial loads settled") {
            fixture.log.count(path: "/api/v1/home") == 1 && fixture.app.theme.isBootSettled
        }
        #expect(host.press(label: strings.downloads.title))
        let playLabel = "\(strings.downloads.playOffline), Offline Film"
        try await macPartyWait("offline copy validated in Downloads") {
            host.accessibilitySnapshot().contains("Offline Film")
                && host.isEnabled(label: playLabel) == true
        }
        #expect(host.press(label: playLabel))
        try await macPartyWait("offline session built") { queue.built.count == 1 }
        let built = queue.built[0]
        if case let .offline(itemId, downloadID) = built.request {
            #expect(itemId == "local-film")
            #expect(downloadID == "d1")
        } else {
            Issue.record("Expected an explicit offline playback request")
        }
        try await macPartyWait("offline source loaded") {
            built.model.item?.displayTitle == "Offline Film"
                && built.model.engine.sourceKind == .offline
        }
        await built.model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await built.model.engine.handle(.timeControl(.playing))
        built.model.startup.update(playing: built.model.isPlaying, buffering: built.model.isBuffering, outputReady: true)
        await built.model.engine.handle(.timeMoved(40))
        try await macMiniWaitForAX(host, "offline full player visible") { snapshot in
            snapshot.contains("Offline Film")
                && snapshot.contains(strings.player.minimizePlayer)
                && snapshot.contains("0:40")
        }
        let installsBefore = built.player.installed.count
        let clearsBefore = built.player.clearCalls
        #expect(installsBefore == 1)
        #expect(built.model.isOfflinePlayback)
        #expect(!built.model.usedOnlineService)
        #expect(built.service.startCalls.isEmpty)
        #expect(built.service.savedStates.isEmpty)
        #expect(host.press(label: strings.player.minimizePlayer))
        try await macPartyWait("offline session minimized") {
            route.isMinimized
                && host.accessibilitySnapshot().contains(strings.player.expandPlayer)
                && host.accessibilitySnapshot().contains("Offline Film")
                && host.accessibilitySnapshot().contains("0:40")
        }
        try await host.settle()
        #expect(built.session.mode == .minimized)
        #expect(!built.model.engine.isTornDown)
        #expect(built.model.position == 40)
        #expect(built.player.installed.count == installsBefore)
        #expect(built.player.clearCalls == clearsBefore)
        for label in [
            strings.common.pause,
            strings.player.goBack10,
            strings.player.goForward10,
            strings.player.expandPlayer,
            strings.player.closePlayer,
        ] {
            try macMiniAssertEnabledControl(host, label: label)
        }
        #expect(host.press(label: strings.common.pause))
        try await macPlayerWait("offline mini pause reaches player") {
            built.player.pauseCalls == 1
        }
        await built.model.engine.handle(.timeControl(.paused))
        try await macPartyWait("offline mini shows play") {
            host.isEnabled(label: strings.common.play) == true
        }
        let playCallsBefore = built.player.playCalls
        #expect(host.press(label: strings.common.play))
        try await macPartyWait("offline mini play reaches player") {
            built.player.playCalls == playCallsBefore + 1
        }
        await built.model.engine.handle(.timeControl(.playing))
        #expect(host.press(label: strings.libraries.title))
        try await macPartyWait("browsing keeps offline mini-player") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.libraries.title)
                && snapshot.contains(strings.player.expandPlayer)
                && !snapshot.contains(strings.welcome("Ada"))
        }
        #expect(host.press(label: strings.downloads.title))
        try await macPartyWait("Downloads keeps offline mini-player") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Offline Film")
                && snapshot.contains(strings.player.expandPlayer)
        }
        #expect(built.model.position == 40)
        #expect(built.player.installed.count == installsBefore)

        #expect(host.press(label: strings.player.expandPlayer))
        try await macPartyWait("offline full overlay returns") {
            route.isFullPresentation
                && host.accessibilitySnapshot().contains(strings.player.minimizePlayer)
        }
        try await host.settle()
        #expect(route.presentation === built.session)
        #expect(built.model.position == 40)
        #expect(!built.model.engine.isTornDown)
        #expect(built.player.installed.count == installsBefore)
        #expect(macMiniPlaybackNetworkRequests(fixture.log).isEmpty)
        #expect(built.service.startCalls.isEmpty)
        #expect(built.service.savedStates.isEmpty)

        #expect(host.press(label: strings.player.minimizePlayer))
        try await macPartyWait("offline minimized again") {
            route.isMinimized && host.isEnabled(label: strings.player.closePlayer) == true
        }
        #expect(host.press(label: strings.player.closePlayer))
        try await macPartyWait("offline close saves local resume and cleans up") {
            route.presentation == nil
                && built.model.engine.isTornDown
                && (downloads.localResume(for: "d1", itemID: "local-film")?.positionSeconds ?? 0) > 30
        }
        try await host.settle()
        #expect(downloads.localResume(for: "d1", itemID: "local-film")?.positionSeconds == 40)
        #expect(fixture.log.count(path: "/api/v1/home") == 1)
        #expect(macMiniPlaybackNetworkRequests(fixture.log).isEmpty)
        #expect(!host.accessibilitySnapshot().contains(strings.player.expandPlayer))
        #expect(host.accessibilitySnapshot().contains("Offline Film"))
    }

    @Test("mini-player close ends playback, hides the bar and keeps the shell usable")
    func rootMiniClose() async throws {
        let fixture = try macMiniRootFixture()
        defer { Task { await fixture.stub.invalidate() } }
        let prepared = await macMiniPreloadedModel()
        let queue = MacMiniSessionQueue(
            inputs: [
                .init(
                    model: prepared.model,
                    pictureInPicture: MacPictureInPictureController(isSupported: false)
                ),
            ]
        )
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        route.play(macMiniItem)
        route.minimize()
        let host = MacPartyHost(
            root: macMiniRootView(app: fixture.app, route: route, easyReading: false),
            size: CGSize(width: 760, height: 520)
        )
        defer {
            route.reset()
            host.tearDown()
        }
        let strings = AppStrings.forLocale(.en)
        try await macMiniWaitForAX(host, "minimized root ready") {
            $0.contains(strings.player.closePlayer) && $0.contains(strings.welcome("Ada"))
        }
        try await macPartyWait("mini root loaded home and theme") {
            fixture.log.count(path: "/api/v1/home") == 1 && fixture.app.theme.isBootSettled
        }
        try await host.settle()
        let minimizedBitmap = try host.bitmap()
        macMiniAssertBitmap(minimizedBitmap, width: 760, height: 520, minimumColors: 8)
        let closeFrame = try #require(host.frame(label: strings.player.closePlayer))
        let pauseFrame = try #require(host.frame(label: strings.common.pause))
        #expect(closeFrame.width >= 44 && closeFrame.height >= 44)
        #expect(pauseFrame.width >= 44 && pauseFrame.height >= 44)
        #expect(host.press(label: strings.player.closePlayer))
        try await macPartyWait("mini close ends session and hides bar") {
            route.presentation == nil && prepared.model.engine.isTornDown
        }
        try await host.settle()
        let shellBitmap = try host.bitmap()
        macMiniAssertBitmap(shellBitmap, width: 760, height: 520, minimumColors: 8)
        #expect(shellBitmap.png != minimizedBitmap.png)
        #expect(!host.accessibilitySnapshot().contains(strings.player.expandPlayer))
        #expect(host.accessibilitySnapshot().contains(strings.welcome("Ada")))
    }

    @Test("auth expiry and sign-out from Account while minimized tear down the session and hide the mini-player")
    func rootAuthExpiryAndSignOut() async throws {
        for mode in ["expire", "signOut"] {
            let fixture = try macMiniRootFixture(statsUnauthorized: mode == "expire")
            let prepared = await macMiniPreloadedModel()
            let queue = MacMiniSessionQueue(
                inputs: [
                    .init(
                        model: prepared.model,
                        pictureInPicture: MacPictureInPictureController(isSupported: false)
                    ),
                ]
            )
            let route = MacPlayerRoute { request, controller, sessionID in
                queue.build(request: request, windowController: controller, sessionID: sessionID)
            }
            let host = MacPartyHost(
                root: macMiniRootView(app: fixture.app, route: route, easyReading: false),
                size: CGSize(width: 760, height: 520)
            )
            defer {
                route.reset()
                host.tearDown()
                Task { await fixture.stub.invalidate() }
                fixture.store.downloads?.stopMonitoring()
            }
            let strings = AppStrings.forLocale(.en)
            let resumeLabel = "\(strings.home.resume), The Long Voyage"
            try await macMiniWaitForAX(host, "\(mode) host ready") { snapshot in
                snapshot.contains("The Long Voyage")
                    && host.isEnabled(label: resumeLabel) == true
            }
            try await macPartyWait("\(mode) root data loaded") {
                fixture.log.count(path: "/api/v1/home") == 1 && fixture.app.theme.isBootSettled
            }
            #expect(host.press(label: resumeLabel))
            try await macMiniWaitForAX(host, "\(mode) full player ready") { snapshot in
                snapshot.contains(strings.player.minimizePlayer) && snapshot.contains("Arrival")
            }
            try macMiniAssertEnabledControl(host, label: strings.player.minimizePlayer)
            #expect(host.press(label: strings.player.minimizePlayer))
            try await macMiniWaitForAX(host, "\(mode) minimized root ready") { snapshot in
                snapshot.contains(strings.player.expandPlayer)
                    && snapshot.contains(strings.welcome("Ada"))
            }
            try await host.settle()
            let before = try host.bitmap()
            macMiniAssertBitmap(before, width: 760, height: 520, minimumColors: 8)
            let accountLabel = "\(strings.tabs.account), Ada"
            #expect(host.isEnabled(label: strings.player.expandPlayer) == true)
            #expect(host.press(label: accountLabel))
            try await macPartyWait("\(mode) Account requested stats") {
                fixture.log.count(path: "/api/v1/me/stats") >= 1
            }
            if mode == "signOut" {
                for _ in 0..<4 {
                    _ = host.scrollVertically(toFraction: 1)
                    try await host.settle()
                }
                try await macPartyWait("\(mode) sign-out control ready") {
                    host.isEnabledInApplication(label: strings.account.signOut) == true
                }
                #expect(host.pressInApplication(label: strings.account.signOut))
                try await macPartyWait("\(mode) confirmation dialog visible") {
                    host.accessibilitySnapshotIncludingSheets()
                        .contains(strings.account.signOutConfirmMessage)
                }
                #expect(
                    host.pressInConfirmation(label: strings.account.signOutConfirmAction)
                )
            }
            try await macPartyWait("\(mode) tears down and hides mini-player") {
                route.presentation == nil
                    && prepared.model.engine.isTornDown
                    && fixture.store.currentSession == nil
            }
            try await macPartyWait("\(mode) returns to sign-in") {
                let snapshot = host.accessibilitySnapshot()
                return !snapshot.contains(strings.player.expandPlayer)
                    && !host.exists(identifier: MacMiniPlayerLayout.barIdentifier)
                    && snapshot.contains(strings.login.connect)
                    && snapshot.contains(
                        mode == "expire" ? strings.errors.unauthorized : strings.login.connect
                    )
            }
            if mode == "expire" {
                #expect(fixture.log.count(path: "/api/v1/me/stats") == 1)
                #expect(fixture.log.count(path: "/api/v1/auth/logout", method: "POST") == 0)
            } else {
                try await macPartyWait("\(mode) logout request reached server") {
                    fixture.log.count(path: "/api/v1/auth/logout", method: "POST") == 1
                }
                #expect(fixture.log.count(path: "/api/v1/me/stats") == 1)
            }
            try await host.settle()
            let after = try host.bitmap()
            macMiniAssertBitmap(after, width: 760, height: 520, minimumColors: 8)
            #expect(after.png != before.png)
        }
    }

    @Test("app termination tears down and hides an active mini-player")
    func rootTermination() async throws {
        let fixture = try macMiniRootFixture()
        defer { Task { await fixture.stub.invalidate() } }
        let prepared = await macMiniPreloadedModel()
        let queue = MacMiniSessionQueue(
            inputs: [
                .init(
                    model: prepared.model,
                    pictureInPicture: MacPictureInPictureController(isSupported: false)
                ),
            ]
        )
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        route.play(macMiniItem)
        route.minimize()
        let host = MacPartyHost(
            root: macMiniRootView(app: fixture.app, route: route, easyReading: false),
            size: CGSize(width: 760, height: 520)
        )
        defer {
            route.reset()
            host.tearDown()
        }
        let strings = AppStrings.forLocale(.en)
        try await macMiniWaitForAX(host, "termination fixture ready") {
            $0.contains(strings.player.expandPlayer)
        }
        try await macPartyWait("termination root data loaded") {
            fixture.log.count(path: "/api/v1/home") == 1 && fixture.app.theme.isBootSettled
        }
        try await host.settle()
        _ = try host.bitmap()
        NotificationCenter.default.post(
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        try await macPartyWait("termination hides mini-player and tears down") {
            route.presentation == nil && prepared.model.engine.isTornDown
        }
        try await host.settle()
        macMiniAssertBitmap(try host.bitmap(), width: 760, height: 520, minimumColors: 8)
        #expect(fixture.store.currentSession != nil)
        try await macPartyWait("shell remains after termination cleanup") {
            !host.accessibilitySnapshot().contains(strings.player.expandPlayer)
                && host.accessibilitySnapshot().contains(strings.welcome("Ada"))
        }
    }

    @Test("next-up offers while minimized wait without advancing, then expand resumes the same offer once")
    func rootNextUpWhileMinimized() async throws {
        let fixture = try macMiniRootFixture(preferencesJSON: macMiniNextUpPreferencesJSON)
        defer { Task { await fixture.stub.invalidate() } }
        let player = MacPlayerFakePlayer()
        player.assetDuration = 600
        let service = MacPlayerFakeService()
        service.streamURLResult = macMiniOnlineStreamURL
        let model = MacPlayerModel(
            player: player,
            serviceOverride: service,
            systemIntegration: nil
        )
        await model.load(itemId: "m1", client: fixture.active.client)
        try await macPlayerWait("next-up lookup settled") {
            fixture.log.count(path: "/api/v1/items/m1/next-up") == 1
                && !model.awaitingNextUp
        }
        await model.engine.handle(.itemStatus(.readyToPlay, message: nil))
        await model.engine.handle(.timeControl(.playing))
        model.startup.update(playing: model.isPlaying, buffering: model.isBuffering, outputReady: true)
        await model.engine.handle(.timeMoved(30))
        model.nextUp = MediaItem(
            id: "e2",
            libraryId: "shows",
            title: "Episode 2",
            episodeNumber: 2,
            seasonNumber: 1,
            showTitle: "Harbor Lights",
            favorited: false
        )
        model.awaitingNextUp = false

        let queue = MacMiniSessionQueue(
            inputs: [
                .init(
                    model: model,
                    pictureInPicture: MacPictureInPictureController(isSupported: false)
                ),
            ]
        )
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        route.play(macMiniItem)
        route.minimize()
        let host = MacPartyHost(
            root: macMiniRootView(app: fixture.app, route: route, easyReading: false),
            size: CGSize(width: 760, height: 520)
        )
        defer {
            route.reset()
            host.tearDown()
        }
        let strings = AppStrings.forLocale(.en)
        try await macMiniWaitForAX(host, "online minimized root ready") {
            $0.contains(strings.player.expandPlayer) && $0.contains("Arrival")
        }
        try await macPartyWait("next-up root data loaded") {
            fixture.log.count(path: "/api/v1/home") == 1 && fixture.app.theme.isBootSettled
        }
        try await host.settle()
        let before = try host.bitmap()
        macMiniAssertBitmap(before, width: 760, height: 520, minimumColors: 8)
        model.playbackEnded()
        try await macPartyWait("next-up offer created while minimized") {
            model.nextOffer != nil
        }
        let offer = try #require(model.nextOffer)
        #expect(offer.item.id == "e2")
        #expect(offer.remaining == 1)
        #expect(model.item?.id == "m1")
        try await Task.sleep(for: .milliseconds(1_250))
        try await host.settle()
        #expect(route.isMinimized)
        #expect(route.presentation?.mode == .minimized)
        #expect(model.item?.id == "m1")
        #expect(model.nextOffer === offer)
        #expect(offer.remaining == 1)
        #expect(fixture.log.count(path: "/api/v1/items/e2") == 0)
        #expect(!model.engine.isTornDown)
        let after = try host.bitmap()
        macMiniAssertBitmap(after, width: 760, height: 520, minimumColors: 8)
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains("Arrival"))
        #expect(snapshot.contains(strings.player.expandPlayer))
        #expect(snapshot.contains(strings.player.closePlayer))
        #expect(!snapshot.contains(strings.player.nextUp.uppercased()))
        #expect(!snapshot.contains(strings.player.playNext))
        #expect(!snapshot.contains(strings.player.minimizePlayer))

        #expect(host.press(label: strings.player.expandPlayer))
        try await macPartyWait("next-up expand restores full player") {
            route.isFullPresentation
        }
        #expect(model.item?.id == "m1")
        #expect(model.nextOffer === offer)
        #expect(fixture.log.count(path: "/api/v1/items/e2") == 0)
        try await macPartyWait("next episode advances after expand") {
            model.item?.id == "e2" && model.nextOffer == nil
        }
        #expect(fixture.log.count(path: "/api/v1/items/e2") == 1)
        #expect(route.presentation?.model === model)
    }

    @Test("launching another play from Home while minimized replaces the root session cleanly")
    func rootReplacementFromMiniPlayer() async throws {
        let fixture = try macMiniRootFixture()
        defer { Task { await fixture.stub.invalidate() } }
        let first = await macMiniPreloadedModel()
        let second = await macMiniPreloadedModel(item: macMiniPlaybackBundle, position: 12)
        let queue = MacMiniSessionQueue(
            inputs: [
                .init(
                    model: first.model,
                    pictureInPicture: MacPictureInPictureController(isSupported: false)
                ),
                .init(
                    model: second.model,
                    pictureInPicture: MacPictureInPictureController(isSupported: false)
                ),
            ]
        )
        let route = MacPlayerRoute { request, controller, sessionID in
            queue.build(request: request, windowController: controller, sessionID: sessionID)
        }
        let host = MacPartyHost(
            root: macMiniRootView(app: fixture.app, route: route, easyReading: false),
            size: CGSize(width: 760, height: 520)
        )
        defer {
            route.reset()
            host.tearDown()
            fixture.store.downloads?.stopMonitoring()
        }
        let strings = AppStrings.forLocale(.en)
        let resumeLabel = "\(strings.home.resume), The Long Voyage"
        try await macMiniWaitForAX(host, "replacement host ready") { snapshot in
            snapshot.contains("The Long Voyage")
                && host.isEnabled(label: resumeLabel) == true
        }
        try await macPartyWait("replacement root data loaded") {
            fixture.log.count(path: "/api/v1/home") == 1 && fixture.app.theme.isBootSettled
        }
        #expect(host.press(label: resumeLabel))
        try await macMiniWaitForAX(host, "first full session ready") { snapshot in
            snapshot.contains(strings.player.minimizePlayer) && snapshot.contains("Arrival")
        }
        let original = try #require(route.presentation)
        #expect(host.press(label: strings.player.minimizePlayer))
        try await macMiniWaitForAX(host, "first minimized session ready") {
            $0.contains(strings.player.expandPlayer) && $0.contains("Arrival")
        }
        try await host.settle()
        let before = try host.bitmap()
        #expect(host.press(label: resumeLabel))
        try await macPartyWait("second session replaces the first") {
            queue.sessions.count == 2 && route.presentation !== original
        }
        let replacement = try #require(route.presentation)
        #expect(replacement !== original)
        #expect(replacement.mode == .full)
        #expect(original.model.engine.isTornDown)
        #expect(!second.model.engine.isTornDown)
        try await host.settle()
        let after = try host.bitmap()
        macMiniAssertBitmap(after, width: 760, height: 520, minimumColors: 8)
        #expect(before.png != after.png)
        try await macMiniWaitForAX(host, "replacement full overlay visible") { snapshot in
            snapshot.contains(strings.player.minimizePlayer)
                && snapshot.contains("Play Bundle")
        }
        route.reset()
        #expect(route.presentation == nil)
        #expect(second.model.engine.isTornDown)
    }

    // MARK: Hosted captures

    @Test("export hosted full, minimized, and Arabic RTL Easy Reading captures")
    func hostedCaptures() async throws {
        let directory = try macMiniCaptureDirectory()
        let full = try await macMiniCaptureRoot(
            locale: .en,
            easyReading: false,
            typeSize: .large,
            minimized: false,
            size: CGSize(width: 1280, height: 820),
            name: "full-en.png",
            directory: directory
        )
        let mini = try await macMiniCaptureRoot(
            locale: .en,
            easyReading: false,
            typeSize: .large,
            minimized: true,
            size: CGSize(width: 760, height: 520),
            name: "mini-en.png",
            directory: directory
        )
        let miniArabic = try await macMiniCaptureRoot(
            locale: .ar,
            easyReading: true,
            typeSize: .accessibility2,
            minimized: true,
            size: CGSize(width: 760, height: 520),
            name: "mini-ar-rtl-easy.png",
            directory: directory
        )
        let fullArabic = try await macMiniCaptureRoot(
            locale: .ar,
            easyReading: true,
            typeSize: .accessibility2,
            minimized: false,
            size: CGSize(width: 1280, height: 820),
            name: "full-ar-rtl-easy.png",
            directory: directory
        )
        macMiniAssertBitmap(full, width: 1280, height: 820, minimumColors: 8)
        macMiniAssertBitmap(mini, width: 760, height: 520, minimumColors: 8)
        macMiniAssertBitmap(miniArabic, width: 760, height: 520, minimumColors: 8)
        macMiniAssertBitmap(fullArabic, width: 1280, height: 820, minimumColors: 8)
        #expect(full.png != mini.png)
        #expect(mini.png != miniArabic.png)
        #expect(full.png != fullArabic.png)
        for name in [
            "full-en.png",
            "mini-en.png",
            "mini-ar-rtl-easy.png",
            "full-ar-rtl-easy.png",
        ] {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            #expect(data.count > 1000, "missing capture \(name)")
        }
    }
}

private func macMiniCaptureDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("mariner-miniplayer-captures", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@MainActor
private func macMiniCaptureRoot(
    locale: AppLocale,
    easyReading: Bool,
    typeSize: DynamicTypeSize,
    minimized: Bool,
    size: CGSize,
    name: String,
    directory: URL
) async throws -> MacPartyBitmap {
    let fixture = try macMiniRootFixture(locale: locale)
    defer { Task { await fixture.stub.invalidate() } }
    let prepared = await macMiniPreloadedModel()
    let queue = MacMiniSessionQueue(
        inputs: [
            .init(
                model: prepared.model,
                pictureInPicture: macMiniPiPController().controller
            ),
        ]
    )
    let route = MacPlayerRoute { request, controller, sessionID in
        queue.build(request: request, windowController: controller, sessionID: sessionID)
    }
    route.play(macMiniItem)
    if minimized {
        route.minimize()
    }
    let host = MacPartyHost(
        root: macMiniRootView(
            app: fixture.app,
            route: route,
            easyReading: easyReading,
            typeSize: typeSize
        ),
        size: size
    )
    defer {
        route.reset()
        host.tearDown()
    }
    try await macPartyWait("\(name) root data loaded") {
        fixture.log.count(path: "/api/v1/home") == 1
            && fixture.app.theme.isBootSettled
            && fixture.app.language.current.locale == locale
    }
    try await host.settle()
    try await host.settle()
    let bitmap = try host.bitmap()
    try bitmap.png.write(to: directory.appendingPathComponent(name))
    return bitmap
}

@MainActor
private final class MacMiniCounter {
    var expand = 0
    var close = 0
}

private final class MacMiniNotificationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}
