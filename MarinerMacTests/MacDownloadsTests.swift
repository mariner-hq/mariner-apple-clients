import Foundation
import SwiftUI
import Testing
@testable import MarinerKit
@testable import MarinerMac

// MARK: - Fixtures and isolated transport

private func macDownloadsBaseURL() throws -> URL {
    try #require(URL(string: "http://mariner.test:7797"))
}

private func macDownloadsDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return decoder
}

private func macDownloadsItemObject(
    id: String = "d1",
    userId: String = "u1",
    mediaItemId: String = "m1",
    title: String = "Arrival",
    status: String = "ready",
    tierName: String = "720p",
    container: String = "mp4",
    videoCodec: String = "h264",
    audioCodec: String = "aac",
    estimatedBytes: Int = 1_000_000,
    createdAt: Int = 1_700_000_000,
    deviceLabel: String? = nil,
    error: String? = nil,
    expiresAt: Int? = nil,
    fileSize: Int? = nil,
    progress: [String: Any]? = nil,
    waitingReason: String? = nil,
    readyAt: Int? = nil
) -> [String: Any] {
    var object: [String: Any] = [
        "id": id,
        "user_id": userId,
        "media_item_id": mediaItemId,
        "title": title,
        "status": status,
        "tier_name": tierName,
        "container": container,
        "video_codec": videoCodec,
        "audio_codec": audioCodec,
        "estimated_bytes": estimatedBytes,
        "created_at": createdAt,
    ]
    if let deviceLabel { object["device_label"] = deviceLabel }
    if let error { object["error"] = error }
    if let expiresAt { object["expires_at"] = expiresAt }
    if let fileSize { object["file_size"] = fileSize }
    if let progress { object["progress"] = progress }
    if let waitingReason { object["waiting_reason"] = waitingReason }
    if let readyAt { object["ready_at"] = readyAt }
    return object
}

private func macDownloadsItem(
    id: String = "d1",
    userId: String = "u1",
    mediaItemId: String = "m1",
    title: String = "Arrival",
    status: String = "ready",
    tierName: String = "720p",
    container: String = "mp4",
    videoCodec: String = "h264",
    audioCodec: String = "aac",
    estimatedBytes: Int = 1_000_000,
    createdAt: Int = 1_700_000_000,
    deviceLabel: String? = nil,
    error: String? = nil,
    expiresAt: Int? = nil,
    fileSize: Int? = nil,
    progress: [String: Any]? = nil,
    waitingReason: String? = nil,
    readyAt: Int? = nil
) throws -> DownloadItem {
    let object = macDownloadsItemObject(
        id: id,
        userId: userId,
        mediaItemId: mediaItemId,
        title: title,
        status: status,
        tierName: tierName,
        container: container,
        videoCodec: videoCodec,
        audioCodec: audioCodec,
        estimatedBytes: estimatedBytes,
        createdAt: createdAt,
        deviceLabel: deviceLabel,
        error: error,
        expiresAt: expiresAt,
        fileSize: fileSize,
        progress: progress,
        waitingReason: waitingReason,
        readyAt: readyAt
    )
    let data = try JSONSerialization.data(withJSONObject: object)
    return try macDownloadsDecoder().decode(DownloadItem.self, from: data)
}

private func macDownloadsItemJSON(
    id: String = "d1",
    userId: String = "u1",
    mediaItemId: String = "m1",
    title: String = "Arrival",
    status: String = "ready",
    tierName: String = "720p",
    container: String = "mp4",
    videoCodec: String = "h264",
    audioCodec: String = "aac",
    estimatedBytes: Int = 1_000_000,
    createdAt: Int = 1_700_000_000,
    deviceLabel: String? = nil,
    error: String? = nil,
    expiresAt: Int? = nil,
    fileSize: Int? = nil,
    progress: [String: Any]? = nil,
    waitingReason: String? = nil,
    readyAt: Int? = nil
) throws -> String {
    let object = macDownloadsItemObject(
        id: id,
        userId: userId,
        mediaItemId: mediaItemId,
        title: title,
        status: status,
        tierName: tierName,
        container: container,
        videoCodec: videoCodec,
        audioCodec: audioCodec,
        estimatedBytes: estimatedBytes,
        createdAt: createdAt,
        deviceLabel: deviceLabel,
        error: error,
        expiresAt: expiresAt,
        fileSize: fileSize,
        progress: progress,
        waitingReason: waitingReason,
        readyAt: readyAt
    )
    let data = try JSONSerialization.data(withJSONObject: object)
    return String(decoding: data, as: UTF8.self)
}

private func macDownloadsOptions(preferred: Bool = true) throws -> DownloadOptions {
    let tiers: [[String: Any]] = preferred
        ? [
            ["name": "1080p", "width": 1920, "height": 1080, "video_bitrate_kbps": 5800],
            ["name": "720p", "width": 1280, "height": 720, "video_bitrate_kbps": 3300],
        ]
        : [
            ["name": "480p", "width": 854, "height": 480, "video_bitrate_kbps": 1700],
        ]
    let codecs: [[String: Any]] = preferred
        ? [
            ["video_codec": "hevc", "container": "mp4", "label": "HEVC", "hardware": true],
            ["video_codec": "h264", "container": "mp4", "label": "H.264", "hardware": true],
        ]
        : [
            ["video_codec": "av1", "container": "mkv", "label": "AV1", "hardware": false],
        ]
    let object: [String: Any] = [
        "tiers": tiers,
        "codecs": codecs,
        "hdr_available": true,
    ]
    let data = try JSONSerialization.data(withJSONObject: object)
    return try macDownloadsDecoder().decode(DownloadOptions.self, from: data)
}

private func macDownloadsSubtitleTracks() -> [SubtitleTrack] {
    [
        SubtitleTrack(
            id: "t1",
            mediaItemId: "m1",
            format: "srt",
            source: "embedded",
            servable: true,
            language: "en"
        ),
        SubtitleTrack(
            id: "t2",
            mediaItemId: "m1",
            format: "pgs",
            source: "embedded",
            servable: false,
            burnable: true,
            language: "ar"
        ),
        SubtitleTrack(
            id: "t3",
            mediaItemId: "m1",
            format: "ass",
            source: "external",
            servable: false,
            burnable: false
        ),
    ]
}

private func macDownloadsUser(id: String = "u1") -> User {
    User(
        id: id,
        username: "ada",
        displayName: "Ada",
        isAdmin: false,
        profile: UserProfile(id: "p-\(id)", displayName: "Ada", kind: "standard")
    )
}

private func macDownloadsPersistedSession(
    baseURL: URL,
    token: String = "token-1",
    userID: String = "u1"
) -> PersistedSession {
    PersistedSession(
        serverURL: baseURL,
        token: token,
        deviceToken: nil,
        user: macDownloadsUser(id: userID)
    )
}

private func macDownloadsTemporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("MarinerMacDownloadsTests-\(UUID().uuidString)", isDirectory: true)
}

@MainActor
private func macDownloadsWaitForLocalSave(
    _ store: DownloadsStore,
    item: DownloadItem
) async throws {
    try await macPartyWait("automatic local save of \(item.id)") {
        store.isSaved(item)
            && store.localTransfers[item.id] == nil
            && !store.downloadingIds.contains(item.id)
    }
}

@MainActor
private func macDownloadsWaitForLocalSaveFailure(
    _ store: DownloadsStore,
    downloadID: String
) async throws {
    try await macPartyWait("automatic local save failure of \(downloadID)") {
        store.localTransfers[downloadID]?.phase == .failed
            && store.errorMessage != nil
            && !store.downloadingIds.contains(downloadID)
    }
}

private final class MacDownloadsBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        storage = value
    }

    func get() -> Value {
        lock.withLock { storage }
    }

    func set(_ value: Value) {
        lock.withLock { storage = value }
    }

    func update(_ body: (inout Value) -> Void) {
        lock.withLock { body(&storage) }
    }
}

private struct MacDownloadsRequestRecord: Sendable {
    let method: String
    let path: String
    let authorization: String?
    let device: String?
    let body: Data
}

private final class MacDownloadsRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MacDownloadsRequestRecord] = []

    var requests: [MacDownloadsRequestRecord] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        let record = MacDownloadsRequestRecord(
            method: request.httpMethod ?? "GET",
            path: request.url?.path ?? "",
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            device: request.value(forHTTPHeaderField: "X-Mariner-Device"),
            body: macDownloadsRequestBody(request)
        )
        lock.withLock { storage.append(record) }
    }
}

private func macDownloadsRequestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        if read <= 0 { break }
        data.append(buffer, count: read)
    }
    return data
}

private struct MacDownloadsStubResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data

    static func json(_ json: String, status: Int = 200) -> Self {
        MacDownloadsStubResponse(
            status: status,
            headers: ["Content-Type": "application/json"],
            body: Data(json.utf8)
        )
    }

    static func empty(status: Int = 204) -> Self {
        MacDownloadsStubResponse(status: status, headers: [:], body: Data())
    }

    static func file(_ data: Data, contentType: String = "video/mp4") -> Self {
        MacDownloadsStubResponse(
            status: 200,
            headers: [
                "Content-Type": contentType,
                "Content-Length": String(data.count),
            ],
            body: data
        )
    }
}

private final class MacDownloadsURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> MacDownloadsStubResponse

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: Handler] = [:]

        func register(_ handler: @escaping Handler, for token: String) {
            lock.withLock { handlers[token] = handler }
        }

        func handler(for token: String?) -> Handler? {
            guard let token else { return nil }
            return lock.withLock { handlers[token] }
        }

        func unregister(_ token: String) {
            lock.withLock { handlers[token] = nil }
        }
    }

    private static let registry = Registry()
    fileprivate static let header = "X-Mariner-Mac-Downloads-Stub"

    fileprivate static func register(_ handler: @escaping Handler, for token: String) {
        registry.register(handler, for: token)
    }

    fileprivate static func unregister(_ token: String) {
        registry.unregister(token)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.registry.handler(
            for: request.value(forHTTPHeaderField: Self.header)
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let response = try handler(request)
            guard let url = request.url,
                  let http = HTTPURLResponse(
                      url: url,
                      statusCode: response.status,
                      httpVersion: "HTTP/1.1",
                      headerFields: response.headers
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            if !response.body.isEmpty {
                client?.urlProtocol(self, didLoad: response.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class MacDownloadsStubSession: @unchecked Sendable {
    let session: URLSession
    let token: String

    init(handler: @escaping MacDownloadsURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacDownloadsURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [MacDownloadsURLProtocol.header: token]
        session = URLSession(configuration: configuration)
        MacDownloadsURLProtocol.register(handler, for: token)
    }

    func invalidate() async {
        MacDownloadsURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacDownloadsURLProtocol.unregister(token)
    }
}

// MARK: - Pure presentation

@Suite("Mac downloads presentation")
struct MacDownloadsPresentationTests {
    @Test("row model separates server preparation from device availability")
    func rowModel() throws {
        let ready = try macDownloadsItem(status: "ready")
        let saved = MacDownloadRowModel(
            download: ready,
            isSaved: true,
            isBusy: false
        )
        #expect(saved.device == .saved)
        #expect(!saved.canPlayOffline)
        #expect(!saved.canSaveLocally)
        #expect(!saved.canCancel)
        #expect(!saved.canRetry)
        #expect(saved.canDelete)
        #expect(!saved.showsServerProgress)
        #expect(!saved.showsSaveProgress)

        let playable = MacDownloadRowModel(
            download: ready,
            isSaved: true,
            isBusy: false,
            playbackValidation: .playable
        )
        #expect(playable.device == .saved)
        #expect(playable.canPlayOffline)

        let withoutHandler = MacDownloadRowModel(
            download: ready,
            isSaved: true,
            isBusy: false,
            playbackValidation: .playable,
            hasPlayHandler: false
        )
        #expect(withoutHandler.device == .saved)
        #expect(!withoutHandler.canPlayOffline)

        let unsupported = MacDownloadRowModel(
            download: ready,
            isSaved: true,
            isBusy: false,
            playbackValidation: .unsupported
        )
        #expect(unsupported.device == .saved)
        #expect(!unsupported.canPlayOffline)
        #expect(unsupported.showsPlaybackGuidance)
        #expect(MacDownloadsPresentation.symbol(for: unsupported) == "exclamationmark.triangle.fill")

        let failedPlayback = MacDownloadRowModel(
            download: ready,
            isSaved: true,
            isBusy: false,
            playbackValidation: .failed
        )
        #expect(!failedPlayback.canPlayOffline)
        #expect(failedPlayback.canRetryPlaybackValidation)

        let missingFile = MacDownloadRowModel(
            download: ready,
            isSaved: true,
            isBusy: false,
            hasLocalFile: false
        )
        #expect(!missingFile.canPlayOffline)

        let serverReady = MacDownloadRowModel(
            download: ready,
            isSaved: false,
            isBusy: false
        )
        #expect(serverReady.device == .notOnDevice)
        #expect(serverReady.canSaveLocally)
        #expect(!serverReady.canPlayOffline)
        #expect(serverReady.canDelete)

        let savingTransfer = DownloadLocalTransfer(
            phase: .saving,
            receivedBytes: 25,
            expectedBytes: 100
        )
        let saving = MacDownloadRowModel(
            download: ready,
            isSaved: false,
            isBusy: false,
            localTransfer: savingTransfer
        )
        #expect(saving.device == .saving(savingTransfer))
        #expect(saving.showsSaveProgress)
        #expect(!saving.showsServerProgress)
        #expect(!saving.canSaveLocally)
        #expect(saving.canCancelLocalTransfer)

        let cancelledTransfer = DownloadLocalTransfer(
            phase: .cancelled,
            receivedBytes: 25,
            expectedBytes: 100
        )
        let cancelledSave = MacDownloadRowModel(
            download: ready,
            isSaved: false,
            isBusy: false,
            localTransfer: cancelledTransfer
        )
        #expect(cancelledSave.canRetryLocalTransfer)
        #expect(!cancelledSave.canCancelLocalTransfer)

        let preparing = try macDownloadsItem(
            id: "d2",
            status: "preparing",
            progress: ["done": 40, "unit": "percent", "percent": 40.0]
        )
        let active = MacDownloadRowModel(
            download: preparing,
            isSaved: false,
            isBusy: false
        )
        #expect(active.device == .notOnDevice)
        #expect(active.canCancel)
        #expect(!active.canRetry)
        #expect(active.showsServerProgress)
        #expect(!active.canSaveLocally)
        #expect(MacDownloadsPresentation.progressFraction(preparing) == 0.4)

        let counting = try macDownloadsItem(
            id: "d3",
            status: "preparing",
            progress: ["done": 25, "unit": "bytes", "total": 100]
        )
        #expect(MacDownloadsPresentation.progressFraction(counting) == 0.25)

        let waiting = try macDownloadsItem(id: "d4", status: "waiting")
        let waitingModel = MacDownloadRowModel(
            download: waiting,
            isSaved: false,
            isBusy: false
        )
        #expect(waitingModel.canCancel)
        #expect(!waitingModel.showsServerProgress)
        #expect(MacDownloadsPresentation.statusTint(for: waiting) == .warning)

        let failed = try macDownloadsItem(id: "d5", status: "failed", error: "Encoder failed")
        let failedModel = MacDownloadRowModel(
            download: failed,
            isSaved: false,
            isBusy: false
        )
        #expect(failedModel.canRetry)
        #expect(!failedModel.canCancel)
        #expect(!failedModel.canSaveLocally)
        #expect(MacDownloadsPresentation.statusTint(for: failed) == .error)
        #expect(MacDownloadsPresentation.symbol(for: failedModel) == "exclamationmark.triangle.fill")

        let cancelled = try macDownloadsItem(id: "d6", status: "cancelled")
        let cancelledModel = MacDownloadRowModel(
            download: cancelled,
            isSaved: false,
            isBusy: true
        )
        #expect(!cancelledModel.canRetry)
        #expect(cancelledModel.isBusy)
        #expect(!cancelledModel.canDelete)
        #expect(MacDownloadsPresentation.progressFraction(cancelled) == nil)
    }

    @Test("metadata and server status resolve in all six locales")
    func localizedMetadata() throws {
        let ready = try macDownloadsItem(
            status: "ready",
            deviceLabel: "Living Room",
            expiresAt: 1_800_000_000,
            fileSize: 2_000_000
        )
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let foundationLocale = Locale(identifier: locale.rawValue)
            let status = MacDownloadsPresentation.serverStatusText(
                for: ready,
                strings: strings,
                locale: foundationLocale
            )
            let metadata = MacDownloadsPresentation.metadataText(
                for: ready,
                strings: strings,
                locale: foundationLocale
            )
            #expect(!status.isEmpty, "\(locale.rawValue)")
            #expect(status.contains(strings.downloadStatus("ready")), "\(locale.rawValue)")
            #expect(metadata.contains("720P"), "\(locale.rawValue)")
            #expect(metadata.contains("Living Room"), "\(locale.rawValue)")
            #expect(!MacDownloadsPresentation.expiryText(
                try #require(ready.readyExpiryDate),
                locale: foundationLocale
            ).isEmpty)
        }
        let strings = AppStrings.english
        let noExpiry = try macDownloadsItem(id: "d7", status: "ready")
        let noExpiryMeta = MacDownloadsPresentation.metadataText(
            for: noExpiry,
            strings: strings,
            locale: Locale(identifier: "en")
        )
        #expect(noExpiryMeta.contains(strings.downloads.noExpiry))
        let deleting = strings.downloadDeleteTitle("Arrival")
        #expect(deleting.contains("Arrival"))
        for locale in AppLocale.allCases {
            let localized = AppStrings.forLocale(locale)
            #expect(!localized.downloadDeleteTitle("Arrival").isEmpty, "\(locale.rawValue)")
            #expect(
                !MacDownloadsPresentation.actionAccessibilityLabel(
                    localized.downloads.delete,
                    title: "Arrival"
                ).isEmpty
            )
        }
    }


    @Test("HDR draft opt-in follows web capability rule and resets safely")
    func optionsDraftHDR() throws {
        let decoder = macDownloadsDecoder()
        func options(hdrAvailable: Bool, codecs: [[String: Any]]) throws -> DownloadOptions {
            let object: [String: Any] = [
                "tiers": [["name": "1080p", "width": 1920, "height": 1080, "video_bitrate_kbps": 5000]],
                "codecs": codecs,
                "original": NSNull(),
                "hdr_available": hdrAvailable,
            ]
            let data = try JSONSerialization.data(withJSONObject: object)
            return try decoder.decode(DownloadOptions.self, from: data)
        }
        let h264: [String: Any] = [
            "video_codec": "h264", "container": "mp4", "label": "H.264", "hardware": true,
        ]
        let hevc: [String: Any] = [
            "video_codec": "hevc", "container": "mp4", "label": "HEVC", "hardware": true,
        ]
        let av1: [String: Any] = [
            "video_codec": "av1", "container": "mkv", "label": "AV1", "hardware": false,
        ]
        let hdrOptions = try options(hdrAvailable: true, codecs: [h264, hevc])
        let hdrOnlyHEVC = try options(hdrAvailable: true, codecs: [hevc])
        let hdrAV1 = try options(hdrAvailable: true, codecs: [av1])
        let sdrOptions = try options(hdrAvailable: false, codecs: [h264, hevc])
        let hdrInfo = TechnicalInfo(
            probeState: "ok",
            sourceHdr: true,
            highBitDepth: true,
            hdrOutputAvailable: true,
            hdrOutputCodec: "hevc"
        )
        let tenBitInfo = TechnicalInfo(probeState: "ok", highBitDepth: true)
        let sdrInfo = TechnicalInfo(probeState: "ok")

        #expect(MacDownloadOptionsDraft.allowsHDR(options: hdrOptions, technicalInfo: hdrInfo, codec: "hevc"))
        #expect(MacDownloadOptionsDraft.allowsHDR(options: hdrOptions, technicalInfo: hdrInfo, codec: "HEVC"))
        #expect(MacDownloadOptionsDraft.allowsHDR(options: hdrAV1, technicalInfo: tenBitInfo, codec: "av1"))
        #expect(!MacDownloadOptionsDraft.allowsHDR(options: hdrOptions, technicalInfo: hdrInfo, codec: "h264"))
        #expect(!MacDownloadOptionsDraft.allowsHDR(options: sdrOptions, technicalInfo: hdrInfo, codec: "hevc"))
        #expect(!MacDownloadOptionsDraft.allowsHDR(options: hdrOptions, technicalInfo: sdrInfo, codec: "hevc"))
        #expect(!MacDownloadOptionsDraft.allowsHDR(options: hdrOptions, technicalInfo: nil, codec: "hevc"))
        #expect(!MacDownloadOptionsDraft.allowsHDR(options: hdrOptions, technicalInfo: hdrInfo, codec: nil))

        var draft = MacDownloadOptionsDraft()
        draft.normalize(options: hdrOptions, tracks: [], technicalInfo: hdrInfo)
        #expect(draft.selectedCodec == "h264")
        #expect(!draft.isHDREligible(options: hdrOptions, technicalInfo: hdrInfo))
        draft.isHDRRequested = true
        #expect(!draft.requestHDR(options: hdrOptions, technicalInfo: hdrInfo))
        draft.resetHDRIfIneligible(options: hdrOptions, technicalInfo: hdrInfo)
        #expect(!draft.isHDRRequested)

        draft.selectCodec("hevc", options: hdrOptions, technicalInfo: hdrInfo)
        #expect(draft.isHDREligible(options: hdrOptions, technicalInfo: hdrInfo))
        draft.isHDRRequested = true
        #expect(draft.requestHDR(options: hdrOptions, technicalInfo: hdrInfo))

        draft.selectCodec("h264", options: hdrOptions, technicalInfo: hdrInfo)
        #expect(!draft.isHDRRequested)
        #expect(!draft.requestHDR(options: hdrOptions, technicalInfo: hdrInfo))
        draft.selectCodec("hevc", options: hdrOptions, technicalInfo: hdrInfo)
        #expect(!draft.isHDRRequested)
        #expect(!draft.requestHDR(options: hdrOptions, technicalInfo: hdrInfo))

        var tenBitDraft = MacDownloadOptionsDraft()
        tenBitDraft.normalize(options: hdrAV1, tracks: [], technicalInfo: tenBitInfo)
        #expect(tenBitDraft.selectedCodec == "av1")
        #expect(tenBitDraft.isHDREligible(options: hdrAV1, technicalInfo: tenBitInfo))
        tenBitDraft.isHDRRequested = true
        #expect(tenBitDraft.requestHDR(options: hdrAV1, technicalInfo: tenBitInfo))

        var hevcDraft = MacDownloadOptionsDraft()
        hevcDraft.normalize(options: hdrOnlyHEVC, tracks: [], technicalInfo: hdrInfo)
        hevcDraft.isHDRRequested = true
        hevcDraft.normalize(options: hdrOptions, tracks: [], technicalInfo: nil)
        #expect(!hevcDraft.isHDRRequested)
        #expect(!hevcDraft.requestHDR(options: hdrOptions, technicalInfo: nil))
    }

    @Test("options draft matches iOS defaults and drops invalid selections")
    func optionsDraft() throws {
        let options = try macDownloadsOptions()
        let tracks = macDownloadsSubtitleTracks()
        var draft = MacDownloadOptionsDraft()
        draft.normalize(options: options, tracks: tracks)
        #expect(draft.selectedTier == "720p")
        #expect(draft.selectedCodec == "h264")
        #expect(draft.selectedSubtitleTrackId == nil)
        #expect(draft.requestTier(in: options) == "720p")
        #expect(draft.requestCodec(in: options) == "h264")

        draft.selectedTier = "1080p"
        draft.selectedCodec = "hevc"
        draft.selectedSubtitleTrackId = "t1"
        draft.normalize(options: options, tracks: tracks)
        #expect(draft.selectedTier == "1080p")
        #expect(draft.selectedCodec == "hevc")
        #expect(draft.requestSubtitleTrackId(in: tracks) == "t1")

        draft.selectedSubtitleTrackId = "t3"
        draft.normalize(options: options, tracks: tracks)
        #expect(draft.selectedSubtitleTrackId == nil)
        #expect(draft.requestSubtitleTrackId(in: tracks) == nil)

        draft.selectedSubtitleTrackId = "t2"
        #expect(draft.requestSubtitleTrackId(in: tracks) == "t2")

        draft.selectedTier = "missing"
        draft.selectedCodec = "missing"
        draft.normalize(options: options, tracks: tracks)
        #expect(draft.selectedTier == "720p")
        #expect(draft.selectedCodec == "h264")

        let fallback = try macDownloadsOptions(preferred: false)
        var fallbackDraft = MacDownloadOptionsDraft()
        fallbackDraft.normalize(options: fallback, tracks: [])
        #expect(fallbackDraft.selectedTier == "480p")
        #expect(fallbackDraft.selectedCodec == "av1")
        #expect(MacDownloadOptionsDraft.recommendedMode(for: nil) == .copy)
    }
}

// MARK: - Environment and eligibility

@Suite("Mac download environment and eligibility")
@MainActor
struct MacDownloadsEnvironmentTests {
    @Test("macDownload defaults to nil and delivers eligible items through the environment")
    func environmentAction() throws {
        var environment = EnvironmentValues()
        #expect(environment.macDownload == nil)
        let received = MacDownloadsBox<MediaItem?>(nil)
        environment.macDownload = { item in
            received.set(item)
        }
        let movie = MediaItem(id: "m1", libraryId: "films", title: "Arrival")
        environment.macDownload?(movie)
        #expect(received.get()?.id == "m1")

        #expect(MacDownloadRequestPolicy.isEligible(movie))
        let episode = MediaItem(
            id: "e1",
            libraryId: "shows",
            title: "Episode",
            seasonId: "s1"
        )
        #expect(MacDownloadRequestPolicy.isEligible(episode))
        let music = MediaItem(
            id: "mu1",
            libraryId: "music",
            title: "Blue",
            albumId: "al1"
        )
        #expect(!MacDownloadRequestPolicy.isEligible(music))
        let missing = MediaItem(
            id: "gone",
            libraryId: "films",
            title: "Gone",
            missingSince: 123
        )
        #expect(!MacDownloadRequestPolicy.isEligible(missing))

        let request = MacDownloadRequest(item: movie)
        #expect(request.id == "m1")
        #expect(request == MacDownloadRequest(item: movie))
    }
}

// MARK: - Session ownership and authorization

@MainActor
@Suite("Mac downloads session ownership", .serialized)
struct MacDownloadsSessionTests {
    @Test("SessionStore exposes account-scoped downloads and expiry invalidates them")
    func sessionDownloadsLifecycle() async throws {
        let baseURL = try macDownloadsBaseURL()
        let stub = MacDownloadsStubSession { _ in
            .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
        }
        defer { await stub.invalidate() }
        let firstPersistence = InMemorySessionPersistence(
            initial: macDownloadsPersistedSession(baseURL: baseURL, token: "token-1", userID: "u1")
        )
        let secondPersistence = InMemorySessionPersistence(
            initial: macDownloadsPersistedSession(baseURL: baseURL, token: "token-2", userID: "u2")
        )
        let first = MacSyntheticSessionFactory.makeStore(
            persistence: firstPersistence,
            session: stub.session
        )
        let second = MacSyntheticSessionFactory.makeStore(
            persistence: secondPersistence,
            session: stub.session
        )
        let firstDownloads = try #require(first.downloads)
        let secondDownloads = try #require(second.downloads)
        #expect(firstDownloads.directory != secondDownloads.directory)
        #expect(firstDownloads.directory.lastPathComponent.hasPrefix("v2-"))
        #expect(secondDownloads.directory.lastPathComponent.hasPrefix("v2-"))

        let active = try #require(first.currentSession)
        first.handleUnauthorized(for: active.client)
        #expect(first.currentSession == nil)
        #expect(firstDownloads.isInvalidated)
        #expect(first.downloads == nil)
        #expect(firstPersistence.load() == nil)
        second.handleUnauthorized()
        #expect(secondDownloads.isInvalidated)
        #expect(second.downloads == nil)
    }

    @Test("expired downloads route through the current client only")
    func expiryRouting() async throws {
        let baseURL = try macDownloadsBaseURL()
        let stub = MacDownloadsStubSession { request in
            if request.url?.path == "/api/v1/downloads" {
                return .json(#"{"code":"unauthorized","message":"expired"}"#, status: 401)
            }
            return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
        }
        defer { await stub.invalidate() }
        let persistence = InMemorySessionPersistence(
            initial: macDownloadsPersistedSession(baseURL: baseURL)
        )
        let sessionStore = MacSyntheticSessionFactory.makeStore(
            persistence: persistence,
            session: stub.session
        )
        let active = try #require(sessionStore.currentSession)
        let temp = macDownloadsTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let downloads = DownloadsStore(directory: temp)
        await downloads.load(client: active.client)
        #expect(downloads.authExpired)
        #expect(downloads.errorMessage != nil)

        let stale = MarinerClient(baseURL: baseURL, token: "stale", session: stub.session)
        #expect(!MacDownloadsAuthorization.routeExpiredSession(
            downloads: downloads,
            sessionStore: sessionStore,
            client: stale
        ))
        #expect(!MacDownloadsAuthorization.routeOptionsExpiry(
            authExpired: true,
            sessionStore: sessionStore,
            client: stale
        ))
        #expect(!MacDownloadsAuthorization.routeOptionsExpiry(
            authExpired: false,
            sessionStore: sessionStore,
            client: active.client
        ))
        #expect(sessionStore.currentSession != nil)

        let optionsPersistence = InMemorySessionPersistence(
            initial: macDownloadsPersistedSession(baseURL: baseURL, token: "token-2", userID: "u2")
        )
        let optionsSession = MacSyntheticSessionFactory.makeStore(
            persistence: optionsPersistence,
            session: stub.session
        )
        let optionsActive = try #require(optionsSession.currentSession)
        #expect(MacDownloadsAuthorization.routeOptionsExpiry(
            authExpired: true,
            sessionStore: optionsSession,
            client: optionsActive.client
        ))
        #expect(optionsSession.currentSession == nil)
        #expect(optionsPersistence.load() == nil)

        #expect(MacDownloadsAuthorization.routeExpiredSession(
            downloads: downloads,
            sessionStore: sessionStore,
            client: active.client
        ))
        #expect(sessionStore.currentSession == nil)
        #expect(persistence.load() == nil)
        #expect(!MacDownloadsAuthorization.routeExpiredSession(
            downloads: downloads,
            sessionStore: sessionStore,
            client: active.client
        ))
    }
}

// MARK: - Store integration and local playback

@MainActor
@Suite("Mac downloads store integration", .serialized)
struct MacDownloadsStoreIntegrationTests {
    @Test("ready server copy saves locally on explicit retry after a failed transfer")
    func saveLocallyAfterFailure() async throws {
        let log = MacDownloadsRequestLog()
        let readyJSON = try macDownloadsItemJSON(
            id: "d-save",
            mediaItemId: "m-save",
            title: "Dune",
            status: "ready"
        )
        let bytes = Data("video-bytes".utf8)
        let allowFile = MacDownloadsBox(false)
        let stub = MacDownloadsStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            if method == "GET", path == "/api/v1/downloads" {
                return .json("[\(readyJSON)]")
            }
            if method == "GET", path == "/api/v1/downloads/d-save/file" {
                if allowFile.get() { return .file(bytes) }
                return .json(#"{"code":"internal_error","message":"temporary failure"}"#, status: 500)
            }
            return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(
            baseURL: try macDownloadsBaseURL(),
            token: "token-1",
            session: stub.session
        )
        let temp = macDownloadsTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = DownloadsStore(
            directory: temp,
            userID: "u1",
            playbackProbe: { _ in true }
        )
        await store.load(client: client)

        let item = try #require(store.items.first)
        try await macDownloadsWaitForLocalSaveFailure(store, downloadID: item.id)
        #expect(!store.isSaved(item))
        #expect(store.errorMessage != nil)
        let pending = MacDownloadRowModel(
            download: item,
            isSaved: store.isSaved(item),
            isBusy: store.busyIds.contains(item.id),
            hasLocalFile: store.localURL(
                for: item.mediaItemId,
                downloadID: item.id
            ) != nil,
            localTransfer: store.localTransfers[item.id],
            playbackValidation: store.playbackValidationState(for: item)
        )
        if case .failed = pending.device {} else {
            Issue.record("Expected the failed local transfer to stay visible on the row")
        }
        #expect(pending.canSaveLocally)
        #expect(pending.canRetryLocalTransfer)

        allowFile.set(true)
        await store.save(item, client: client)
        #expect(store.isSaved(item))
        #expect(store.errorMessage == nil)
        let localURL = try #require(store.localURL(for: "m-save", downloadID: "d-save"))
        #expect(try Data(contentsOf: localURL) == bytes)
        #expect(store.localFiles["m-save"] == localURL)
        let unchecked = MacDownloadRowModel(
            download: item,
            isSaved: store.isSaved(item),
            isBusy: store.busyIds.contains(item.id),
            hasLocalFile: store.localURL(
                for: item.mediaItemId,
                downloadID: item.id
            ) != nil,
            localTransfer: store.localTransfers[item.id],
            playbackValidation: store.playbackValidationState(for: item)
        )
        #expect(unchecked.device == .saved)
        #expect(!unchecked.canPlayOffline)
        await store.validatePlaybackIfNeeded(for: item)
        let saved = MacDownloadRowModel(
            download: item,
            isSaved: store.isSaved(item),
            isBusy: store.busyIds.contains(item.id),
            hasLocalFile: store.localURL(
                for: item.mediaItemId,
                downloadID: item.id
            ) != nil,
            localTransfer: store.localTransfers[item.id],
            playbackValidation: store.playbackValidationState(for: item)
        )
        #expect(saved.device == .saved)
        #expect(saved.canPlayOffline)
        let fileRequests = log.requests.filter { $0.path == "/api/v1/downloads/d-save/file" }
        #expect(fileRequests.count == 2)
        for request in fileRequests {
            #expect(request.authorization == "Bearer token-1")
        }
    }

    @Test("cold offline restore keeps validated local copies, retains rows on failure and recovers")
    func coldOfflineRestoreAndRecovery() async throws {
        let log = MacDownloadsRequestLog()
        let readyJSON = try macDownloadsItemJSON(
            id: "d-cold",
            mediaItemId: "m-cold",
            title: "Arrival",
            status: "ready"
        )
        let bytes = Data("video-bytes".utf8)
        let phase = MacDownloadsBox(0)
        let stub = MacDownloadsStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            if method == "GET", path == "/api/v1/downloads" {
                switch phase.get() {
                case 1:
                    return .json(#"{"code":"unavailable","message":"offline"}"#, status: 503)
                case 2:
                    return .json("[]")
                default:
                    return .json("[\(readyJSON)]")
                }
            }
            if method == "GET", path == "/api/v1/downloads/d-cold/file" {
                return .file(bytes)
            }
            return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(
            baseURL: try macDownloadsBaseURL(),
            token: "token-1",
            session: stub.session
        )
        let temp = macDownloadsTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }

        let first = DownloadsStore(directory: temp)
        await first.load(client: client)
        let savedItem = try #require(first.items.first)
        try await macDownloadsWaitForLocalSave(first, item: savedItem)
        #expect(first.isSaved(savedItem))
        let localURL = try #require(first.localURL(for: "m-cold", downloadID: "d-cold"))
        let requestCount = log.requests.count
        first.invalidate()

        phase.set(1)
        let restored = DownloadsStore(directory: temp)
        await restored.restoreLocalCopies()
        #expect(restored.items == [savedItem])
        #expect(restored.localFiles["m-cold"] == localURL)
        #expect(log.requests.count == requestCount)

        await restored.load(client: client)
        #expect(restored.errorMessage != nil)
        #expect(!restored.authExpired)
        #expect(restored.items == [savedItem])
        #expect(restored.localURL(for: "m-cold", downloadID: "d-cold") != nil)

        phase.set(2)
        await restored.refresh(client: client)
        #expect(restored.errorMessage == nil)
        #expect(restored.items == [savedItem])
        #expect(restored.localURL(for: "m-cold", downloadID: "d-cold") != nil)
    }

    @Test("interrupted local transfer publishes nothing and recovers on retry")
    func interruptedTransferRecovery() async throws {
        let log = MacDownloadsRequestLog()
        let readyJSON = try macDownloadsItemJSON(
            id: "d-interrupted",
            mediaItemId: "m-interrupted",
            title: "Arrival",
            status: "ready"
        )
        let bytes = Data("complete-video-bytes".utf8)
        let phase = MacDownloadsBox(0)
        let stub = MacDownloadsStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            if method == "GET", path == "/api/v1/downloads" {
                return .json("[\(readyJSON)]")
            }
            if method == "GET", path == "/api/v1/downloads/d-interrupted/file" {
                if phase.get() == 0 {
                    return MacDownloadsStubResponse(
                        status: 200,
                        headers: [
                            "Content-Type": "video/mp4",
                            "Content-Length": "128",
                        ],
                        body: Data("partial".utf8)
                    )
                }
                return .file(bytes)
            }
            return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(
            baseURL: try macDownloadsBaseURL(),
            token: "token-1",
            session: stub.session
        )
        let temp = macDownloadsTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = DownloadsStore(directory: temp)
        await store.load(client: client)

        let item = try #require(store.items.first)
        try await macDownloadsWaitForLocalSaveFailure(store, downloadID: item.id)
        #expect(!store.isSaved(item))
        #expect(store.localURL(for: "m-interrupted", downloadID: "d-interrupted") == nil)
        #expect(store.errorMessage != nil)
        #expect(store.downloadingIds.isEmpty)
        #expect(!store.authExpired)

        phase.set(1)
        await store.save(item, client: client)
        #expect(store.isSaved(item))
        #expect(store.errorMessage == nil)
        let localURL = try #require(
            store.localURL(for: "m-interrupted", downloadID: "d-interrupted")
        )
        #expect(try Data(contentsOf: localURL) == bytes)
        let fileRequests = log.requests.filter {
            $0.path == "/api/v1/downloads/d-interrupted/file"
        }
        #expect(fileRequests.count == 2)
    }

    @Test("cancel, retry and delete update the shared store in server order")
    func managerActions() async throws {
        let log = MacDownloadsRequestLog()
        let preparingJSON = try macDownloadsItemJSON(
            id: "d1",
            mediaItemId: "m1",
            title: "Arrival",
            status: "preparing",
            progress: ["done": 25, "unit": "percent", "percent": 25.0]
        )
        let preparingAgainJSON = try macDownloadsItemJSON(
            id: "d1",
            mediaItemId: "m1",
            title: "Arrival",
            status: "preparing",
            progress: ["done": 10, "unit": "percent", "percent": 10.0]
        )
        let cancelledJSON = try macDownloadsItemJSON(
            id: "d1",
            mediaItemId: "m1",
            title: "Arrival",
            status: "cancelled"
        )
        let stub = MacDownloadsStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            switch (method, path) {
            case ("GET", "/api/v1/downloads"):
                return .json("[\(preparingJSON)]")
            case ("POST", "/api/v1/downloads/d1/cancel"):
                return .json(cancelledJSON)
            case ("POST", "/api/v1/downloads/d1/retry"):
                return .json(preparingAgainJSON)
            case ("DELETE", "/api/v1/downloads/d1"):
                return .empty(status: 204)
            default:
                return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
            }
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(
            baseURL: try macDownloadsBaseURL(),
            token: "token-1",
            deviceToken: "device-1",
            session: stub.session
        )
        let temp = macDownloadsTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = DownloadsStore(directory: temp)
        await store.load(client: client)
        var item = try #require(store.items.first)
        #expect(item.status == "preparing")

        await store.cancel(item, client: client)
        item = try #require(store.items.first)
        #expect(item.status == "cancelled")

        await store.retry(item, client: client)
        item = try #require(store.items.first)
        #expect(item.status == "preparing")

        await store.delete(item, client: client)
        #expect(store.items.isEmpty)
        #expect(store.errorMessage == nil)

        let requests = log.requests
        #expect(requests.map(\.method) == ["GET", "POST", "POST", "DELETE"])
        #expect(requests.map(\.path) == [
            "/api/v1/downloads",
            "/api/v1/downloads/d1/cancel",
            "/api/v1/downloads/d1/retry",
            "/api/v1/downloads/d1",
        ])
        for request in requests {
            #expect(request.authorization == "Bearer token-1")
            #expect(request.device == "device-1")
        }
    }

    @Test("starting a prepared copy queues through the shared store and keeps the created row")
    func startPreparedCopy() async throws {
        let log = MacDownloadsRequestLog()
        let createdJSON = try macDownloadsItemJSON(
            id: "d-new",
            mediaItemId: "m-new",
            title: "Dune",
            status: "queued"
        )
        let stub = MacDownloadsStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            if method == "GET", path == "/api/v1/downloads" {
                return .json("[]")
            }
            if method == "POST", path == "/api/v1/items/m-new/download" {
                return .json(createdJSON)
            }
            return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(
            baseURL: try macDownloadsBaseURL(),
            token: "token-1",
            session: stub.session
        )
        let temp = macDownloadsTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = DownloadsStore(directory: temp)
        await store.load(client: client)
        #expect(store.items.isEmpty)

        let created = await store.startDownload(
            itemId: "m-new",
            title: "Dune",
            tier: "720p",
            videoCodec: "h264",
            subtitleTrackId: "t9",
            client: client
        )
        let item = try #require(created)
        #expect(item.id == "d-new")
        #expect(store.items.map(\.id) == ["d-new"])
        let post = try #require(log.requests.first {
            $0.method == "POST" && $0.path == "/api/v1/items/m-new/download"
        })
        let body = try #require(
            JSONSerialization.jsonObject(with: post.body) as? [String: Any]
        )
        #expect(body["tier"] as? String == "720p")
        #expect(body["video_codec"] as? String == "h264")
        #expect(body["subtitle_track_id"] as? String == "t9")
        #expect(body["hdr"] == nil)
        #expect(post.authorization == "Bearer token-1")
    }

    @Test("deleting a saved copy removes its validated local file")
    func deleteSavedCopy() async throws {
        let log = MacDownloadsRequestLog()
        let readyJSON = try macDownloadsItemJSON(
            id: "d-delete",
            mediaItemId: "m-delete",
            title: "Arrival",
            status: "ready"
        )
        let bytes = Data("video-bytes".utf8)
        let stub = MacDownloadsStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            switch (method, path) {
            case ("GET", "/api/v1/downloads"):
                return .json("[\(readyJSON)]")
            case ("GET", "/api/v1/downloads/d-delete/file"):
                return .file(bytes)
            case ("DELETE", "/api/v1/downloads/d-delete"):
                return .empty(status: 204)
            default:
                return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
            }
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(
            baseURL: try macDownloadsBaseURL(),
            token: "token-1",
            session: stub.session
        )
        let temp = macDownloadsTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = DownloadsStore(directory: temp)
        await store.load(client: client)
        let item = try #require(store.items.first)
        try await macDownloadsWaitForLocalSave(store, item: item)
        #expect(store.isSaved(item))
        let localURL = try #require(
            store.localURL(for: "m-delete", downloadID: "d-delete")
        )
        #expect(FileManager.default.fileExists(atPath: localURL.path))

        await store.delete(item, client: client)
        #expect(store.items.isEmpty)
        #expect(store.localFiles.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: localURL.path))
        #expect(log.requests.contains {
            $0.method == "DELETE" && $0.path == "/api/v1/downloads/d-delete"
        })
    }

    @Test("offline playback invokes the handler only for the exact validated local copy")
    func explicitLocalPlayback() async throws {
        let log = MacDownloadsRequestLog()
        let readyJSON = try macDownloadsItemJSON(
            id: "d-play",
            mediaItemId: "m-play",
            title: "Arrival",
            status: "ready"
        )
        let bytes = Data("video-bytes".utf8)
        let stub = MacDownloadsStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            switch (method, path) {
            case ("GET", "/api/v1/downloads"):
                return .json("[\(readyJSON)]")
            case ("GET", "/api/v1/downloads/d-play/file"):
                return .file(bytes)
            default:
                return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
            }
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(
            baseURL: try macDownloadsBaseURL(),
            token: "token-1",
            session: stub.session
        )
        let temp = macDownloadsTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = DownloadsStore(
            directory: temp,
            userID: "u1",
            playbackProbe: { _ in true }
        )
        await store.load(client: client)

        let item = try macDownloadsItem(
            id: "d-play",
            mediaItemId: "m-play",
            title: "Arrival",
            status: "ready"
        )
        try await macDownloadsWaitForLocalSave(store, item: item)
        #expect(store.isSaved(item))
        let calls = MacDownloadsBox<[(String, String)]>([])
        let handler: @MainActor @Sendable (String, String) -> Void = { itemID, downloadID in
            calls.update { $0.append((itemID, downloadID)) }
        }
        #expect(!MacDownloadPlayback.canPlay(
            download: item,
            downloads: store,
            handler: handler
        ))
        #expect(!MacDownloadPlayback.play(
            download: item,
            downloads: store,
            handler: handler
        ))
        await store.validatePlaybackIfNeeded(for: item)
        #expect(MacDownloadPlayback.canPlay(
            download: item,
            downloads: store,
            handler: handler
        ))
        #expect(MacDownloadPlayback.play(
            download: item,
            downloads: store,
            handler: handler
        ))
        #expect(calls.get().count == 1)
        #expect(calls.get().first?.0 == "m-play")
        #expect(calls.get().first?.1 == "d-play")
        #expect(!MacDownloadPlayback.play(download: item, downloads: store, handler: nil))
        #expect(!MacDownloadPlayback.canPlay(download: item, downloads: store, handler: nil))

        let otherRendition = try macDownloadsItem(
            id: "d-other",
            mediaItemId: "m-play",
            title: "Arrival",
            status: "ready"
        )
        #expect(!MacDownloadPlayback.play(
            download: otherRendition,
            downloads: store,
            handler: handler
        ))
        #expect(calls.get().count == 1)

        let unsaved = try macDownloadsItem(
            id: "d-remote",
            mediaItemId: "m-remote",
            title: "Dune",
            status: "ready"
        )
        #expect(!MacDownloadPlayback.play(download: unsaved, downloads: store, handler: handler))
        #expect(calls.get().count == 1)
    }

    @Test("delivered HDR copy saves locally and stays eligible for offline playback")
    func hdrDeliveredCopyLocalCompatibility() async throws {
        let log = MacDownloadsRequestLog()
        var object = macDownloadsItemObject(
            id: "d-hdr-ready",
            mediaItemId: "m-hdr-ready",
            title: "Arrival",
            status: "ready"
        )
        object["hdr"] = true
        object["delivered_mode"] = "hdr10"
        let readyJSON = String(
            decoding: try JSONSerialization.data(withJSONObject: object),
            as: UTF8.self
        )
        let bytes = Data("hdr-video-bytes".utf8)
        let stub = MacDownloadsStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            if method == "GET", path == "/api/v1/downloads" {
                return .json("[\(readyJSON)]")
            }
            if method == "GET", path == "/api/v1/downloads/d-hdr-ready/file" {
                return .file(bytes)
            }
            return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
        }
        defer { await stub.invalidate() }
        let client = MarinerClient(
            baseURL: try macDownloadsBaseURL(),
            token: "token-1",
            session: stub.session
        )
        let temp = macDownloadsTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = DownloadsStore(
            directory: temp,
            userID: "u1",
            playbackProbe: { _ in true }
        )
        await store.load(client: client)

        let item = try #require(store.items.first)
        #expect(item.hdr == true)
        #expect(item.deliveredMode == "hdr10")
        try await macDownloadsWaitForLocalSave(store, item: item)
        #expect(store.isSaved(item))
        let localURL = try #require(
            store.localURL(for: "m-hdr-ready", downloadID: "d-hdr-ready")
        )
        #expect(try Data(contentsOf: localURL) == bytes)
        let calls = MacDownloadsBox<[(String, String)]>([])
        let handler: @MainActor @Sendable (String, String) -> Void = { itemID, downloadID in
            calls.update { $0.append((itemID, downloadID)) }
        }
        await store.validatePlaybackIfNeeded(for: item)
        #expect(MacDownloadPlayback.canPlay(download: item, downloads: store, handler: handler))
        #expect(MacDownloadPlayback.play(download: item, downloads: store, handler: handler))
        #expect(calls.get().first?.0 == "m-hdr-ready")
        #expect(calls.get().first?.1 == "d-hdr-ready")
    }

    @Test("prepared download options opt into HDR only when eligible and send hdr=true")
    func hostedHDRDownloadRequest() async throws {
        let log = MacDownloadsRequestLog()
        let baseURL = try macDownloadsBaseURL()
        let optionsJSON = #"{"tiers":[{"name":"1080p","width":1920,"height":1080,"video_bitrate_kbps":5000}],"codecs":[{"video_codec":"hevc","container":"mp4","label":"HEVC","hardware":true}],"original":null,"hdr_available":true}"#
        let technicalJSON = #"{"probe_state":"ok","probe_attempts":0,"probe_error":null,"summary":null,"source_hdr":true,"high_bit_depth":true,"hdr_output_available":true,"hdr_output_codec":"hevc","audio_tracks":[],"subtitle_tracks":[]}"#
        let createdJSON = #"{"id":"d-hdr","user_id":"u1","media_item_id":"m-hdr","title":"Arrival","status":"queued","tier_name":"1080p","container":"mp4","video_codec":"hevc","audio_codec":"aac","hdr":true,"estimated_bytes":1,"created_at":1}"#
        let stub = MacDownloadsStubSession { request in
            log.append(request)
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            switch (method, path) {
            case ("GET", "/api/v1/items/m-hdr/download/options"):
                return .json(optionsJSON)
            case ("GET", "/api/v1/items/m-hdr/subtitles"):
                return .json("[]")
            case ("GET", "/api/v1/items/m-hdr/technical-info"):
                return .json(technicalJSON)
            case ("POST", "/api/v1/items/m-hdr/download"):
                return .json(createdJSON)
            default:
                return .json(#"{"code":"not_found","message":"unexpected request"}"#, status: 404)
            }
        }
        defer { await stub.invalidate() }
        let persistence = InMemorySessionPersistence(
            initial: macDownloadsPersistedSession(baseURL: baseURL)
        )
        let sessionStore = MacSyntheticSessionFactory.makeStore(
            persistence: persistence,
            session: stub.session
        )
        let session = try #require(sessionStore.currentSession)
        let downloads = try #require(sessionStore.downloads)
        let item = MediaItem(id: "m-hdr", libraryId: "movies", title: "Arrival", favorited: false)
        let strings = AppStrings.forLocale(.en)
        let host = MacPartyHost(
            root: MacDownloadOptionsView(item: item, session: session, downloads: downloads)
                .environment(sessionStore)
                .environment(\.locale, Locale(identifier: "en"))
                .marinerThemeContext(.marinerDark)
                .frame(width: 560, height: 760),
            size: CGSize(width: 560, height: 760)
        )
        defer {
            host.tearDown()
            downloads.stopMonitoring()
            downloads.invalidate()
        }
        try await macPartyWait("HDR download option rendered") {
            host.accessibilitySnapshot().contains(strings.player.hdr)
                && host.accessibilitySnapshot().contains(strings.downloads.hdrHint)
        }
        try await host.settle()
        #expect(host.press(label: strings.player.hdr))
        try await host.settle()
        #expect(host.press(label: strings.downloads.start))
        try await macPartyWait("HDR download request sent") {
            log.requests.contains(where: { $0.method == "POST" && $0.path == "/api/v1/items/m-hdr/download" })
        }
        let post = try #require(log.requests.first {
            $0.method == "POST" && $0.path == "/api/v1/items/m-hdr/download"
        })
        let body = try #require(
            JSONSerialization.jsonObject(with: post.body) as? [String: Any]
        )
        #expect(body["hdr"] as? Bool == true)
        #expect(body["video_codec"] as? String == "hevc")
        #expect(body["tier"] as? String == "1080p")
    }
}
