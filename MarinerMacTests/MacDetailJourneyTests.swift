import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import MarinerKit
import Observation
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Local fixture transport

private final class MacDetailURLProtocol: URLProtocol {
    struct Response: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            json: String = "{}"
        ) {
            self.status = status
            self.headers = headers
            body = Data(json.utf8)
        }

        init(
            status: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            body: Data
        ) {
            self.status = status
            self.headers = headers
            self.body = body
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> Response
    fileprivate static let tokenHeader = "X-Mariner-Mac-Detail-Stub"

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var boxes: [String: MacDetailHandlerBox] = [:]

        func register(_ box: MacDetailHandlerBox, for token: String) {
            lock.withLock { boxes[token] = box }
        }

        func box(for token: String?) -> MacDetailHandlerBox? {
            guard let token else { return nil }
            return lock.withLock { boxes[token] }
        }

        func unregister(_ token: String) {
            lock.withLock { boxes[token] = nil }
        }
    }

    private static let registry = Registry()

    fileprivate static func register(_ box: MacDetailHandlerBox, for token: String) {
        registry.register(box, for: token)
    }

    fileprivate static func unregister(_ token: String) {
        registry.unregister(token)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: Self.tokenHeader),
              let box = Self.registry.box(for: token)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let stub = try box.call(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: stub.status,
                      httpVersion: "HTTP/1.1",
                      headerFields: stub.headers
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.body.isEmpty {
                client?.urlProtocol(self, didLoad: stub.body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class MacDetailHandlerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: MacDetailURLProtocol.Handler

    init(_ handler: @escaping MacDetailURLProtocol.Handler) {
        self.handler = handler
    }

    func set(_ handler: @escaping MacDetailURLProtocol.Handler) {
        lock.withLock { self.handler = handler }
    }

    func call(_ request: URLRequest) throws -> MacDetailURLProtocol.Response {
        let current = lock.withLock { handler }
        return try current(request)
    }
}

private final class MacDetailStubSession: @unchecked Sendable {
    let session: URLSession
    private let token: String
    private let box: MacDetailHandlerBox

    init(handler: @escaping MacDetailURLProtocol.Handler) {
        let token = UUID().uuidString
        self.token = token
        let box = MacDetailHandlerBox(handler)
        self.box = box
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacDetailURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [MacDetailURLProtocol.tokenHeader: token]
        session = URLSession(configuration: configuration)
        MacDetailURLProtocol.register(box, for: token)
    }

    func setHandler(_ handler: @escaping MacDetailURLProtocol.Handler) {
        box.set(handler)
    }

    func invalidate() async {
        MacDetailURLProtocol.unregister(token)
        await MacTestTeardown.drainAndInvalidate(session)
    }

    deinit {
        MacDetailURLProtocol.unregister(token)
    }
}

private func macDetailRequestBody(_ request: URLRequest) -> Data {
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

private struct MacDetailRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data

    init(_ request: URLRequest) {
        method = request.httpMethod ?? "GET"
        let url = request.url
        path = url?.path ?? ""
        let components = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        self.query = query
        var fields = request.allHTTPHeaderFields ?? [:]
        fields = fields.filter {
            $0.key.caseInsensitiveCompare("X-Mariner-Mac-Detail-Stub") != .orderedSame
        }
        headers = fields
        body = macDetailRequestBody(request)
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

private final class MacDetailRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MacDetailRequest] = []

    var requests: [MacDetailRequest] {
        lock.withLock { storage }
    }

    func append(_ request: URLRequest) {
        let recorded = MacDetailRequest(request)
        lock.withLock { storage.append(recorded) }
    }

    func requests(path: String, method: String? = nil) -> [MacDetailRequest] {
        lock.withLock {
            storage.filter { request in
                guard request.path == path else { return false }
                if let method { return request.method == method }
                return true
            }
        }
    }

    func count(path: String, method: String? = nil) -> Int {
        requests(path: path, method: method).count
    }
}

// MARK: - Local fixtures

private let macDetailBaseURLString = "http://mariner.detail.test:7797"

private let macDetailUser = User(
    id: "u1",
    username: "viewer",
    displayName: "Viewer",
    isAdmin: false,
    profile: UserProfile(id: "p1", displayName: "Viewer", kind: "standard")
)

private let macDetailKidUser = User(
    id: "u2",
    username: "kid",
    displayName: "Kid",
    isAdmin: false,
    profile: UserProfile(id: "p2", displayName: "Kid", kind: "kid")
)

private let macDetailTechnicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":3600,"created_at":1,"updated_at":2}}"#
private let macDetailUnauthorizedJSON = #"{"code":"unauthorized","message":"expired"}"#
private let macDetailNotFoundJSON = #"{"code":"not_found","message":"missing"}"#

private func macDetailMovieJSON(
    _ id: String,
    title: String,
    year: Int = 2021,
    rating: String? = "PG-13",
    runtime: Int? = 116,
    missing: Int? = nil,
    favorited: Bool = false,
    overview: String? = "A quiet crossing.",
    position: Double? = nil,
    duration: Double? = nil
) -> String {
    var fields = [
        "\"id\":\"\(id)\"",
        "\"library_id\":\"movies\"",
        "\"title\":\"\(title)\"",
        "\"year\":\(year)",
        "\"favorited\":\(favorited)",
    ]
    if let rating { fields.append("\"content_rating\":\"\(rating)\"") }
    if let runtime { fields.append("\"runtime\":\(runtime)") }
    if let missing { fields.append("\"missing_since\":\(missing)") }
    if let overview { fields.append("\"overview\":\"\(overview)\"") }
    if let position { fields.append("\"position_seconds\":\(position)") }
    if let duration { fields.append("\"duration_seconds\":\(duration)") }
    return "{" + fields.joined(separator: ",") + "}"
}

private func macDetailEpisodeJSON(
    _ id: String,
    title: String,
    number: Int,
    missing: Int? = nil,
    rating: String? = "TV-14",
    runtime: Int? = 47,
    overview: String? = "An episode overview."
) -> String {
    var fields = [
        "\"id\":\"\(id)\"",
        "\"library_id\":\"shows\"",
        "\"title\":\"\(title)\"",
        "\"episode_number\":\(number)",
        "\"season_number\":1",
        "\"show_title\":\"Harbor Lights\"",
        "\"season_id\":\"sea1\"",
        "\"favorited\":false",
    ]
    if let missing { fields.append("\"missing_since\":\(missing)") }
    if let rating { fields.append("\"content_rating\":\"\(rating)\"") }
    if let runtime { fields.append("\"runtime\":\(runtime)") }
    if let overview { fields.append("\"overview\":\"\(overview)\"") }
    return "{" + fields.joined(separator: ",") + "}"
}

private func macDetailShowJSON(
    _ id: String,
    title: String,
    seasons: [(id: String, number: Int, name: String)]
) -> String {
    let seasonJSON = seasons.map { season in
        #"{"id":"\#(season.id)","show_id":"\#(id)","season_number":\#(season.number),"name":"\#(season.name)"}"#
    }.joined(separator: ",")
    return """
    {"show":{"id":"\(id)","library_id":"shows","title":"\(title)","year":2020,"content_rating":"TV-14","overview":"A harbor mystery.","favorited":false},"seasons":[\(seasonJSON)],"cast":[],"crew":[],"trailers":[],"companies":[],"genres":[{"id":"g1","name":"Drama","key":"drama"}]}
    """
}

private func macDetailSeasonJSON(
    _ id: String,
    showTitle: String,
    number: Int = 1,
    name: String? = "Season One",
    overview: String? = "First season."
) -> String {
    var fields = [
        "\"id\":\"\(id)\"",
        "\"show_id\":\"s1\"",
        "\"season_number\":\(number)",
    ]
    if let name { fields.append("\"name\":\"\(name)\"") }
    if let overview { fields.append("\"overview\":\"\(overview)\"") }
    fields.append("\"year\":2020")
    let season = "{" + fields.joined(separator: ",") + "}"
    return """
    {"season":\(season),"show":{"id":"s1","title":"\(showTitle)"},"cast":[],"crew":[],"trailers":[],"genres":[{"id":"g1","name":"Drama","key":"drama"}]}
    """
}

private func macDetailEpisodesPageJSON(
    offset: Int,
    limit: Int,
    total: Int,
    episodes: [String]
) -> String {
    let items = episodes.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(total),"offset":\#(offset),"limit":\#(limit),"next_cursor":null}"#
}

private func macDetailRichItemJSON(title: String, overview: String) -> String {
    """
    {"id":"m1","library_id":"movies","title":"\(title)","year":2016,"overview":"\(overview)","poster_url":"/synthetic/poster.jpg","backdrop_url":"/synthetic/backdrop.jpg","favorited":false,"content_rating":"PG-13","runtime":116,"genres":[{"id":"g1","name":"Drama","key":"drama"},{"id":"g2","name":"Science Fiction","key":"science_fiction"}],"cast":[{"id":"c1","person_id":"p1","name":"Ada Rivera","character_name":"Linguist"},{"id":"c2","person_id":"p2","name":"Tomas Vale","character_name":"Physicist"}],"crew":[{"id":"cr1","person_id":"p3","name":"Nora Chen","job":"Director"}],"trailers":[]}
    """
}

private let macDetailTechnicalWithFPSJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","duration_seconds":3600,"video_frame_rate":23.976}}"#

private let macDetailEmptyBrowsePageJSON = #"{"items":[],"total":0,"offset":0,"limit":24,"next_cursor":null}"#

private func macDetailMusicJSON(id: String, title: String) -> String {
    """
    {"id":"\(id)","library_id":"music","title":"\(title)","year":2021,"album_id":"album-1","favorited":false}
    """
}

private func macDetailTrackJSON(
    id: String,
    source: String = "downloaded",
    language: String? = "en",
    title: String? = "English",
    format: String = "srt",
    servable: Bool = true,
    burnable: Bool = false,
    forced: Bool = false,
    isDefault: Bool = false,
    hearingImpaired: Bool = false,
    trackIndex: Int? = nil
) -> String {
    func optional<T: CustomStringConvertible>(_ value: T?) -> String {
        value.map { "\"\($0)\"" } ?? "null"
    }
    let trackIndexJSON = trackIndex.map(String.init) ?? "null"
    return """
    {"id":"\(id)","media_item_id":"m1","language":\(optional(language)),"title":\(optional(title)),"format":"\(format)","source":"\(source)","servable":\(servable),"burnable":\(burnable),"forced":\(forced),"is_default":\(isDefault),"hearing_impaired":\(hearingImpaired),"track_index":\(trackIndexJSON),"created_at":1,"updated_at":2}
    """
}

private func macDetailCandidateJSON(
    providerFileId: String = "file-1",
    provider: String = "opensubtitles",
    language: String? = "en",
    title: String? = "English",
    releaseName: String? = "Blue.Hour.2024.1080p",
    hearingImpaired: Bool = false,
    forced: Bool = false,
    downloads: Int? = 1200,
    fps: Double? = 23.976,
    uploader: String? = "uploader",
    year: Int? = 2024,
    format: String? = "srt"
) -> String {
    func optional<T: CustomStringConvertible>(_ value: T?) -> String {
        value.map { "\"\($0)\"" } ?? "null"
    }
    let downloadsJSON = downloads.map(String.init) ?? "null"
    let fpsJSON = fps.map { String($0) } ?? "null"
    let yearJSON = year.map(String.init) ?? "null"
    return """
    {"provider":"\(provider)","provider_file_id":"\(providerFileId)","language":\(optional(language)),"format":\(optional(format)),"title":\(optional(title)),"release_name":\(optional(releaseName)),"hearing_impaired":\(hearingImpaired),"forced":\(forced),"downloads":\(downloadsJSON),"fps":\(fpsJSON),"uploader":\(optional(uploader)),"year":\(yearJSON)}
    """
}

private func macDetailJSONObject(_ request: URLRequest) -> [String: Any] {
    let data = macDetailRequestBody(request)
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

private func macDetailJSONObject(_ request: MacDetailRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
}

private func macDetailOptionalJSONString(_ value: String?) -> String {
    value.map { "\"\($0)\"" } ?? "null"
}

private func macDetailBrowsePageJSON(entries: [String], limit: Int = 24) -> String {
    let items = entries.joined(separator: ",")
    return #"{"items":[\#(items)],"total":\#(entries.count),"offset":0,"limit":\#(limit),"next_cursor":null}"#
}

private func macDetailMovieEntryJSON(
    id: String,
    title: String,
    year: Int = 2022,
    posterUrl: String? = nil
) -> String {
    let poster = macDetailOptionalJSONString(posterUrl)
    return #"{"kind":"movie","item":{"id":"\#(id)","library_id":"movies","title":"\#(title)","year":\#(year),"poster_url":\#(poster),"favorited":false}}"#
}

private func macDetailShowEntryJSON(
    id: String,
    title: String,
    year: Int = 2021,
    posterUrl: String? = nil
) -> String {
    let show = macDetailShowSummaryJSON(
        id: id,
        title: title,
        year: year,
        posterUrl: posterUrl
    )
    return #"{"kind":"tv","show":\#(show),"seasons":[]}"#
}

private func macDetailShowSummaryJSON(
    id: String,
    title: String,
    year: Int? = nil,
    posterUrl: String? = nil
) -> String {
    let yearJSON = year.map(String.init) ?? "null"
    let poster = macDetailOptionalJSONString(posterUrl)
    return #"{"id":"\#(id)","library_id":"shows","title":"\#(title)","year":\#(yearJSON),"poster_url":\#(poster)}"#
}

private func macDetailGenreMovieJSON(
    id: String,
    title: String,
    genreId: String = "g1"
) -> String {
    """
    {"id":"\(id)","library_id":"movies","title":"\(title)","year":2021,"poster_url":"/poster-\(id).jpg","favorited":false,"genres":[{"id":"\(genreId)","name":"Drama","key":"drama"}]}
    """
}

private func macDetailSyntheticPNG(width: Int, height: Int, seed: Int) -> Data {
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

private let macDetailHomeJSON = """
{
  "libraries": [
    {"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},
    {"id":"shows","name":"Shows","type":"tv","path":"/media/tv","scan_status":"idle","item_count":2}
  ],
  "featured": [
    {"kind":"movie","item":{"id":"beacon","library_id":"movies","title":"Beacon","year":2019,"favorited":false}},
    {"kind":"tv","show":{"id":"harbor","library_id":"shows","title":"Harbor Lights","year":2020},"episode_count":2}
  ],
  "continue_watching": [
    {"id":"voyage","library_id":"movies","title":"The Long Voyage","year":2021,"overview":"A quiet crossing.","position_seconds":1500,"duration_seconds":3600,"content_rating":"PG-13","runtime":120,"favorited":false},
    {"id":"gone","library_id":"movies","title":"Gone","missing_since":1700000000,"position_seconds":30,"duration_seconds":120,"favorited":false},
    {"id":"second","library_id":"movies","title":"Second","position_seconds":10,"duration_seconds":100,"favorited":false}
  ],
  "up_next": [
    {"id":"next","library_id":"shows","title":"Episode 2","episode_number":2,"season_number":1,"show_title":"Harbor Lights","favorited":false},
    {"id":"next-gone","library_id":"shows","title":"Next Gone","episode_number":3,"season_number":1,"show_title":"Harbor Lights","missing_since":1700000000,"favorited":false}
  ],
  "favorites": [
    {"id":"beacon-fav","library_id":"movies","title":"Beacon","year":2019,"favorited":true}
  ],
  "recently_added": [
    {"library":{"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},"recently_added":[
      {"kind":"movie","item":{"id":"beacon","library_id":"movies","title":"Beacon","year":2019,"favorited":false}}
    ]}
  ]
}
"""

// MARK: - Offscreen hosted SwiftUI helpers

struct MacHostedAXSnapshot {
    let strings: [String]

    func contains(_ text: String) -> Bool {
        strings.contains { $0.contains(text) }
    }
}

func macHostedAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

func macHostedAXCollectStrings(
    _ element: AXUIElement,
    depth: Int = 0,
    into strings: inout [String]
) {
    guard depth < 18 else { return }
    let attributes = [
        kAXIdentifierAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
        kAXHelpAttribute,
    ]
    for attribute in attributes {
        if let text = macHostedAXAttribute(element, attribute) as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                strings.append(trimmed)
            }
        }
    }
    if let children = macHostedAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macHostedAXCollectStrings(child, depth: depth + 1, into: &strings)
        }
    }
}

func macHostedAXFind(
    _ element: AXUIElement,
    label: String,
    depth: Int = 0
) -> AXUIElement? {
    guard depth < 18 else { return nil }
    let attributes = [
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
    ]
    for attribute in attributes {
        if let text = macHostedAXAttribute(element, attribute) as? String,
           text.trimmingCharacters(in: .whitespacesAndNewlines) == label {
            return element
        }
    }
    if let children = macHostedAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macHostedAXFind(child, label: label, depth: depth + 1) {
                return found
            }
        }
    }
    return nil
}

func macHostedAXFindContaining(
    _ element: AXUIElement,
    text: String,
    depth: Int = 0
) -> AXUIElement? {
    guard depth < 18 else { return nil }
    let attributes = [
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXValueAttribute,
    ]
    for attribute in attributes {
        if let value = macHostedAXAttribute(element, attribute) as? String,
           value.contains(text) {
            return element
        }
    }
    if let children = macHostedAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macHostedAXFindContaining(child, text: text, depth: depth + 1) {
                return found
            }
        }
    }
    return nil
}

private func macDetailAXCollectValues(
    _ element: AXUIElement,
    containing text: String,
    depth: Int = 0,
    into values: inout [String]
) {
    guard depth < 18 else { return }
    let labelAttributes = [kAXTitleAttribute, kAXDescriptionAttribute]
    let matchesLabel = labelAttributes.contains { attribute in
        guard let value = macHostedAXAttribute(element, attribute) as? String else { return false }
        return value.contains(text)
    }
    if matchesLabel,
       let value = macHostedAXAttribute(element, kAXValueAttribute) as? String,
       !value.isEmpty {
        values.append(value)
    }
    if let children = macHostedAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macDetailAXCollectValues(
                child,
                containing: text,
                depth: depth + 1,
                into: &values
            )
        }
    }
}

func macHostedAXFrame(_ element: AXUIElement) -> CGRect? {
    guard let positionValue = macHostedAXAttribute(element, kAXPositionAttribute),
          let sizeValue = macHostedAXAttribute(element, kAXSizeAttribute)
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: point, size: size)
}

enum MacHostedAXWaitError: Error, CustomStringConvertible {
    case unmet(String)

    var description: String {
        switch self {
        case let .unmet(description): "Timed out waiting for \(description)"
        }
    }
}

@MainActor
func macHostedAXWait(
    _ description: String,
    timeout: Duration = .seconds(5),
    _ condition: @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    if condition() { return }
    throw MacHostedAXWaitError.unmet(description)
}

@MainActor
final class MacHostedAXHost<Content: View> {
    private let window: NSWindow
    private let hosting: NSHostingView<Content>
    private let identifier: String

    init(root: Content, size: CGSize) {
        let identifier = "MarinerMacHosted-\(UUID().uuidString)"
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

    private func applicationWindows() -> [AXUIElement] {
        let application = AXUIElementCreateApplication(getpid())
        return (macHostedAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    private func applicationWindow() -> AXUIElement? {
        for window in applicationWindows() {
            let windowIdentifier = macHostedAXAttribute(window, kAXIdentifierAttribute) as? String
            let windowTitle = macHostedAXAttribute(window, kAXTitleAttribute) as? String
            if windowIdentifier == identifier || windowTitle == identifier {
                return window
            }
        }
        return nil
    }

    func accessibilitySnapshot() -> MacHostedAXSnapshot {
        guard let window = applicationWindow() else {
            return MacHostedAXSnapshot(strings: [])
        }
        var strings: [String] = []
        macHostedAXCollectStrings(window, into: &strings)
        return MacHostedAXSnapshot(strings: strings)
    }

    /// Snapshot across the host window and any attached sheet or alert
    /// windows owned by the app under test.
    func allWindowsSnapshot() -> MacHostedAXSnapshot {
        var strings: [String] = []
        for window in applicationWindows() {
            macHostedAXCollectStrings(window, into: &strings)
        }
        return MacHostedAXSnapshot(strings: strings)
    }

    func windowFrame() -> CGRect? {
        guard let window = applicationWindow() else { return nil }
        return macHostedAXFrame(window)
    }

    func frame(label: String) -> CGRect? {
        guard let window = applicationWindow(),
              let element = macHostedAXFind(window, label: label)
        else { return nil }
        return macHostedAXFrame(element)
    }

    func frame(containing text: String) -> CGRect? {
        guard let window = applicationWindow(),
              let element = macHostedAXFindContaining(window, text: text)
        else { return nil }
        return macHostedAXFrame(element)
    }

    func press(label: String, requireEnabled: Bool = false) -> Bool {
        guard let window = applicationWindow(),
              let element = macHostedAXFind(window, label: label)
        else { return false }
        if requireEnabled, macHostedAXAttribute(element, kAXEnabledAttribute) as? Bool != true {
            return false
        }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    /// Press an accessible control in the host window or any attached sheet
    /// or alert window.
    func pressInAnyWindow(label: String, requireEnabled: Bool = false) -> Bool {
        for window in applicationWindows() {
            guard let element = macHostedAXFind(window, label: label) else { continue }
            if requireEnabled,
               macHostedAXAttribute(element, kAXEnabledAttribute) as? Bool != true {
                return false
            }
            return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }
        return false
    }

    func values(containing text: String) -> [String] {
        guard let window = applicationWindow() else { return [] }
        var values: [String] = []
        macDetailAXCollectValues(window, containing: text, into: &values)
        return values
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

    func tearDown() {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

// MARK: - Session and recorder helpers

@MainActor
private final class MacDetailRecorder {
    private(set) var played: [MediaItem] = []
    private(set) var downloaded: [MediaItem] = []
    private(set) var opened: [MacMediaTarget] = []

    func recordPlay(_ item: MediaItem) {
        played.append(item)
    }

    func recordDownload(_ item: MediaItem) {
        downloaded.append(item)
    }

    func recordOpen(_ target: MacMediaTarget) {
        opened.append(target)
    }
}

@MainActor
private func macDetailSession(
    stub: MacDetailStubSession,
    user: User = macDetailUser
) throws -> (SessionStore, SessionStore.Session) {
    let baseURL = try #require(URL(string: macDetailBaseURLString))
    let persistence = InMemorySessionPersistence(
        initial: PersistedSession(
            serverURL: baseURL,
            token: "token-1",
            deviceToken: "dev-1",
            user: user
        )
    )
    let store = MacSyntheticSessionFactory.makeStore(
        persistence: persistence,
        session: stub.session,
        userAgent: "MacDetailTests/1.0"
    )
    let active = try #require(store.currentSession)
    return (store, active)
}

@MainActor
private func macDetailRoot<Content: View>(
    _ content: Content,
    sessionStore: SessionStore,
    locale: AppLocale = .en,
    play: (@MainActor @Sendable (MediaItem) -> Void)? = nil,
    download: (@MainActor @Sendable (MediaItem) -> Void)? = nil,
    loader: MacArtworkLoader? = nil
) -> some View {
    content
        .environment(sessionStore)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .environment(\.macPlay, play)
        .environment(\.macDownload, download)
        .environment(\.macArtworkLoader, loader)
        .marinerThemeContext(.marinerDark)
}

@MainActor
@Observable
private final class MacDetailPathModel {
    var path: [MacMediaTarget]

    init(path: [MacMediaTarget]) {
        self.path = path
    }
}

private struct MacDetailTestRoutes: View {
    let session: SessionStore.Session
    let refreshRevision: UInt64
    @Bindable var pathModel: MacDetailPathModel

    var body: some View {
        NavigationStack(path: $pathModel.path) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationDestination(for: MacMediaTarget.self) { target in
                    switch target {
                    case let .item(id):
                        MacItemDetailView(
                            itemId: id,
                            session: session,
                            refreshRevision: refreshRevision
                        )
                    case let .show(id):
                        MacShowDetailView(
                            showId: id,
                            session: session,
                            refreshRevision: refreshRevision
                        )
                    case let .season(id):
                        MacSeasonDetailView(
                            seasonId: id,
                            session: session,
                            refreshRevision: refreshRevision
                        )
                    case let .library(id):
                        Text(id)
                    case let .genre(_, name):
                        Text(name)
                    case let .person(_, name):
                        Text(name)
                    }
                }
        }
    }
}

private final class MacDetailCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.withLock { storage }
    }

    func increment() {
        lock.withLock { storage += 1 }
    }
}

private final class MacDetailLocked<Value>: @unchecked Sendable {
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

    func mutate(_ body: (inout Value) -> Void) {
        lock.withLock { body(&storage) }
    }
}

private struct MacDetailNotificationProbe: View {
    let counter: MacDetailCounter

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onReceive(NotificationCenter.default.publisher(for: .homeFeedDidChange)) { _ in
                counter.increment()
            }
    }
}

// MARK: - Hosted journey tests

@Suite("Mac detail watch journey", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDetailJourneyTests {
    private let hostSize = CGSize(width: 1180, height: 1000)

    @Test("item detail offers Play, Download and favorites with refresh and rollback")
    func itemDetailActionsAndFavorites() async throws {
        let log = MacDetailRequestLog()
        let success = MacDetailURLProtocol.Response(status: 204, headers: [:], json: "")
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if (method == "PUT" || method == "DELETE"), path == "/api/v1/favorites/m1" {
                return .init(status: 422, json: #"{"code":"invalid","message":"Favorite failed"}"#)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let recorder = MacDetailRecorder()
        let feedChanges = MacDetailCounter()
        let host = MacHostedAXHost(
            root: macDetailRoot(
                ZStack {
                    MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0)
                    MacDetailNotificationProbe(counter: feedChanges)
                },
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) },
                download: { item in recorder.recordDownload(item) }
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("item detail loaded") {
            host.accessibilitySnapshot().contains("Arrival")
        }
        try await host.settle()
        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.playNamed("Arrival")))
        #expect(snapshot.contains(strings.downloadNamed("Arrival")))
        #expect(snapshot.contains(strings.common.addFavorite))
        #expect(log.count(path: "/api/v1/items/m1") == 1)

        #expect(host.press(label: strings.playNamed("Arrival")))
        #expect(host.press(label: strings.downloadNamed("Arrival")))
        try await macHostedAXWait("handlers received item") {
            recorder.played.map(\.id) == ["m1"] && recorder.downloaded.map(\.id) == ["m1"]
        }

        #expect(host.press(label: strings.common.addFavorite))
        try await macHostedAXWait("favorite failure rolled back") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Favorite failed")
                && snapshot.contains(strings.common.addFavorite)
                && snapshot.contains(strings.common.removeFavorite) == false
        }
        let firstRequest = log.requests(path: "/api/v1/favorites/m1").first
        #expect(log.requests(path: "/api/v1/favorites/m1").map(\.method) == ["PUT"])
        #expect(firstRequest?.header("Authorization") == "Bearer token-1")
        #expect(feedChanges.value == 0)

        stub.setHandler { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if (method == "PUT" || method == "DELETE"), path == "/api/v1/favorites/m1" {
                return success
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }

        try await macHostedAXWait("favorite retry enabled") {
            host.press(label: strings.common.addFavorite, requireEnabled: true)
        }
        try await macHostedAXWait("favorite add succeeded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.common.removeFavorite)
                && !snapshot.contains("Favorite failed")
        }
        #expect(log.requests(path: "/api/v1/favorites/m1").map(\.method) == ["PUT", "PUT"])
        try await macHostedAXWait("favorite add announced Home refresh") {
            feedChanges.value == 1
        }

        try await macHostedAXWait("favorite removal enabled") {
            host.press(label: strings.common.removeFavorite, requireEnabled: true)
        }
        try await macHostedAXWait("favorite removal succeeded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.common.addFavorite)
                && !snapshot.contains(strings.common.removeFavorite)
        }
        try await macHostedAXWait("favorite removal announced Home refresh") {
            feedChanges.value == 2
        }
        #expect(log.requests(path: "/api/v1/favorites/m1").map(\.method) == ["PUT", "PUT", "DELETE"])
    }

    @Test("item detail hides Play and Download for a missing source and when handlers are absent")
    func itemDetailMissingSourceAndHandlerGating() async throws {
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") {
                return .init(json: macDetailTechnicalJSON)
            }
            if path == "/api/v1/items/missing" {
                return .init(json: macDetailMovieJSON(
                    "missing",
                    title: "Lost Film",
                    missing: 1_700_000_000
                ))
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let strings = AppStrings.forLocale(.en)

        let withHandlers = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "missing", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                play: { _ in },
                download: { _ in }
            ),
            size: hostSize
        )
        defer { withHandlers.tearDown() }
        try await macHostedAXWait("missing item loaded") {
            withHandlers.accessibilitySnapshot().contains("Lost Film")
        }
        try await withHandlers.settle()
        let snapshot = withHandlers.accessibilitySnapshot()
        #expect(snapshot.contains(strings.detail.sourceUnavailable))
        #expect(snapshot.contains(strings.playNamed("Lost Film")) == false)
        #expect(snapshot.contains(strings.downloadNamed("Lost Film")) == false)
        #expect(snapshot.contains(strings.common.addFavorite))

        let withoutHandlers = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "missing", session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { withoutHandlers.tearDown() }
        try await macHostedAXWait("missing item loaded without handlers") {
            withoutHandlers.accessibilitySnapshot().contains("Lost Film")
        }
        try await withoutHandlers.settle()
        let bare = withoutHandlers.accessibilitySnapshot()
        #expect(bare.contains(strings.playNamed("Lost Film")) == false)
        #expect(bare.contains(strings.downloadNamed("Lost Film")) == false)
    }

    @Test("item detail favorite 401 routes session expiry through the shared handler")
    func itemDetailFavoriteExpiry() async throws {
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "PUT", path == "/api/v1/favorites/m1" {
                return .init(status: 401, json: macDetailUnauthorizedJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("item detail loaded before expiry") {
            host.accessibilitySnapshot().contains("Arrival")
        }
        try await host.settle()
        #expect(host.press(label: strings.common.addFavorite))
        try await macHostedAXWait("session expired on favorite 401") {
            sessionStore.currentSession == nil
        }
        #expect(sessionStore.notice != nil)
    }

    @Test("show detail Play uses the shared first present episode lookup and seasons navigate")
    func showFirstPresentPlayAndSeasonNavigation() async throws {
        let log = MacDetailRequestLog()
        let showJSON = macDetailShowJSON(
            "s1",
            title: "Harbor Lights",
            seasons: [
                ("sea1", 1, "Season One"),
                ("sea2", 2, "Season Two"),
            ]
        )
        let season1Page = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 100,
            total: 1,
            episodes: [
                macDetailEpisodeJSON("s1e1", title: "Missing Opener", number: 1, missing: 1_700_000_000),
            ]
        )
        let season2Page = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 100,
            total: 2,
            episodes: [
                macDetailEpisodeJSON("s2e1", title: "Harbor Return", number: 1),
                macDetailEpisodeJSON("s2e2", title: "Tide Line", number: 2),
            ]
        )
        let season1Detail = macDetailSeasonJSON("sea1", showTitle: "Harbor Lights", number: 1, name: "Season One")
        let season1DetailPage = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 20,
            total: 1,
            episodes: [
                macDetailEpisodeJSON("s1e1", title: "Missing Opener", number: 1, missing: 1_700_000_000),
            ]
        )
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let query = URLComponents(url: request.url ?? URL(fileURLWithPath: "/"), resolvingAgainstBaseURL: false)?
                .queryItems ?? []
            let offset = query.first(where: { $0.name == "offset" })?.value ?? "0"
            let limit = query.first(where: { $0.name == "limit" })?.value ?? ""
            switch path {
            case "/api/v1/shows/s1":
                return .init(json: showJSON)
            case "/api/v1/shows":
                return .init(json: "[]")
            case "/api/v1/seasons/sea1/items":
                if limit == "100" { return .init(json: season1Page) }
                return .init(json: offset == "0" ? season1DetailPage : macDetailEpisodesPageJSON(
                    offset: 0, limit: 20, total: 1, episodes: []
                ))
            case "/api/v1/seasons/sea2/items":
                return .init(json: season2Page)
            case "/api/v1/seasons/sea1":
                return .init(json: season1Detail)
            case "/api/v1/items/s1e1":
                return .init(json: macDetailEpisodeJSON(
                    "s1e1",
                    title: "Missing Opener",
                    number: 1,
                    missing: 1_700_000_000
                ))
            case "/api/v1/items/s1e1/technical-info":
                return .init(json: macDetailTechnicalJSON)
            default:
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let recorder = MacDetailRecorder()
        let pathModel = MacDetailPathModel(path: [.show("s1")])
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacDetailTestRoutes(
                    session: session,
                    refreshRevision: 0,
                    pathModel: pathModel
                ),
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) }
            ),
            size: CGSize(width: 1180, height: 1400)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("show detail loaded with first present episode") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Harbor Lights")
                && snapshot.contains(strings.playNamed("Harbor Return"))
        }
        try await host.settle()
        #expect(pathModel.path == [.show("s1")])
        #expect(log.requests(path: "/api/v1/shows/s1").count == 1)
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").count == 1)
        #expect(log.requests(path: "/api/v1/seasons/sea2/items").count == 1)
        #expect(log.requests(path: "/api/v1/seasons/sea2/items").first?.query["limit"] == "100")
        #expect(host.accessibilitySnapshot().contains(strings.playNamed("Missing Opener")) == false)
        #expect(host.accessibilitySnapshot().contains(strings.openDetails("Season One")))

        #expect(host.press(label: strings.playNamed("Harbor Return")))
        try await macHostedAXWait("show Play handler called with first present episode") {
            recorder.played.map(\.id) == ["s2e1"]
        }

        #expect(host.press(label: strings.openDetails("Season One")))
        try await macHostedAXWait("season detail loaded after navigation") {
            pathModel.path == [.show("s1"), .season("sea1")]
                && log.count(path: "/api/v1/seasons/sea1") == 1
                && host.accessibilitySnapshot().contains(strings.detail.episodes)
                && host.accessibilitySnapshot().contains(strings.detail.sourceUnavailable)
        }
        try await host.settle()
        #expect(pathModel.path == [.show("s1"), .season("sea1")])
        #expect(host.accessibilitySnapshot().contains(strings.playNamed("Missing Opener")) == false)
        #expect(host.accessibilitySnapshot().contains(strings.openDetails("E1 Missing Opener")))
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").contains { $0.query["limit"] == "20" })

        let missingEpisode = MediaItem(
            id: "s1e1",
            libraryId: "shows",
            title: "Missing Opener",
            episodeNumber: 1,
            seasonNumber: 1,
            showTitle: "Harbor Lights",
            seasonId: "sea1",
            contentRating: "TV-14",
            runtime: 47,
            missingSince: 1_700_000_000
        )
        let episodeDetailLabel = MacDetailActionPolicy.episodeDetailAccessibilityLabel(
            missingEpisode,
            showsRating: true,
            strings: strings,
            locale: AppLocale.en.foundationLocale
        )
        #expect(host.press(label: episodeDetailLabel))
        try await macHostedAXWait("episode detail loaded after navigation") {
            pathModel.path == [.show("s1"), .season("sea1"), .item("s1e1")]
                && log.count(path: "/api/v1/items/s1e1") == 1
                && host.accessibilitySnapshot().contains(strings.common.addFavorite)
        }
        try await host.settle()
        let episodeSnapshot = host.accessibilitySnapshot()
        #expect(episodeSnapshot.contains(strings.detail.sourceUnavailable))
        #expect(episodeSnapshot.contains(strings.playNamed("Missing Opener")) == false)
        #expect(episodeSnapshot.contains(strings.common.addFavorite))

        pathModel.path.removeLast()
        try await macHostedAXWait("back returns to season from episode") {
            pathModel.path == [.show("s1"), .season("sea1")]
                && host.accessibilitySnapshot().contains(strings.openDetails("E1 Missing Opener"))
                && !host.accessibilitySnapshot().contains(strings.common.addFavorite)
        }

        pathModel.path.removeLast()
        try await macHostedAXWait("back returns to show from season") {
            let snapshot = host.accessibilitySnapshot()
            return pathModel.path == [.show("s1")]
                && snapshot.contains(strings.openDetails("Season One"))
                && snapshot.contains(strings.playNamed("Harbor Return"))
        }

        pathModel.path.removeLast()
        try await macHostedAXWait("back returns to root from show") {
            pathModel.path.isEmpty
                && !host.accessibilitySnapshot().contains(strings.openDetails("Season One"))
        }
    }

    @Test("shell bound route pushes show, season and episode through MacMediaTarget")
    func shellRoutePushesShowSeasonEpisode() async throws {
        let log = MacDetailRequestLog()
        let homeJSON = """
        {
          "libraries": [
            {"id":"shows","name":"Shows","type":"tv","path":"/media/tv","scan_status":"idle","item_count":2}
          ],
          "featured": [
            {"kind":"tv","show":{"id":"harbor","library_id":"shows","title":"Harbor Lights","year":2020,"favorited":false},"episode_count":2}
          ],
          "continue_watching": [],
          "up_next": [],
          "favorites": [],
          "recently_added": []
        }
        """
        let showJSON = macDetailShowJSON(
            "harbor",
            title: "Harbor Lights",
            seasons: [("sea1", 1, "Season One")]
        )
        let seasonJSON = macDetailSeasonJSON(
            "sea1",
            showTitle: "Harbor Lights",
            number: 1,
            name: "Season One"
        )
        let lookupPage = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 100,
            total: 1,
            episodes: [macDetailEpisodeJSON("e1", title: "Pilot", number: 1)]
        )
        let episodePage = macDetailEpisodesPageJSON(
            offset: 0,
            limit: 20,
            total: 1,
            episodes: [macDetailEpisodeJSON("e1", title: "Pilot", number: 1)]
        )
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let query = URLComponents(url: request.url ?? URL(fileURLWithPath: "/"), resolvingAgainstBaseURL: false)?
                .queryItems ?? []
            let limit = query.first(where: { $0.name == "limit" })?.value ?? ""
            switch path {
            case "/api/v1/home":
                return .init(json: homeJSON)
            case "/api/v1/shows/harbor":
                return .init(json: showJSON)
            case "/api/v1/shows/s1":
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            case "/api/v1/shows":
                return .init(json: "[]")
            case "/api/v1/seasons/sea1":
                return .init(json: seasonJSON)
            case "/api/v1/seasons/sea1/items":
                return .init(json: limit == "100" ? lookupPage : episodePage)
            case "/api/v1/items/e1":
                return .init(json: macDetailEpisodeJSON("e1", title: "Pilot", number: 1))
            case "/api/v1/items/e1/technical-info":
                return .init(json: macDetailTechnicalJSON)
            default:
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let recorder = MacDetailRecorder()
        let theme = ThemeStore()
        let language = LanguageStore(deviceLanguage: "en")
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacLibraryShell(session: session)
                    .environment(theme)
                    .environment(language),
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) }
            ),
            size: CGSize(width: 1280, height: 1400)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("shell Home loaded spotlight show") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/home") == 1
                && snapshot.contains(strings.openDetails("Harbor Lights"))
        }
        try await host.settle()
        #expect(host.press(label: strings.openDetails("Harbor Lights")))
        try await macHostedAXWait("shell show detail loaded") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/shows/harbor") == 1
                && snapshot.contains(strings.openDetails("Season One"))
                && snapshot.contains(strings.playNamed("Pilot"))
        }
        try await host.settle()
        #expect(host.press(label: strings.openDetails("Season One")))
        let pilot = MediaItem(
            id: "e1",
            libraryId: "shows",
            title: "Pilot",
            episodeNumber: 1,
            seasonNumber: 1,
            showTitle: "Harbor Lights",
            seasonId: "sea1",
            contentRating: "TV-14",
            runtime: 47
        )
        let pilotDetailLabel = MacDetailActionPolicy.episodeDetailAccessibilityLabel(
            pilot,
            showsRating: true,
            strings: strings,
            locale: AppLocale.en.foundationLocale
        )
        try await macHostedAXWait("shell season detail loaded from MacMediaTarget season") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/seasons/sea1") == 1
                && snapshot.contains(pilotDetailLabel)
        }
        try await host.settle()
        #expect(host.press(label: pilotDetailLabel))
        try await macHostedAXWait("shell episode detail loaded from MacMediaTarget item") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/e1") == 1
                && snapshot.contains(strings.common.addFavorite)
        }
    }

    @Test("season detail paginates episodes, hides missing Play and passes the played item")
    func seasonPaginationAndMissingSources() async throws {
        let log = MacDetailRequestLog()
        let seasonDetail = macDetailSeasonJSON(
            "sea1",
            showTitle: "Harbor Lights",
            number: 1,
            name: "Season One",
            overview: "First season."
        )
        let firstPageEpisodes = (0..<20).map { index in
            if index == 0 {
                return macDetailEpisodeJSON(
                    "e0",
                    title: "Missing Episode",
                    number: 1,
                    missing: 1_700_000_000
                )
            }
            return macDetailEpisodeJSON("e\(index)", title: "Episode \(index + 1)", number: index + 1)
        }
        let secondPageEpisodes = [
            macDetailEpisodeJSON("e20", title: "Episode 21", number: 21),
            macDetailEpisodeJSON("e21", title: "Episode 22", number: 22),
        ]
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let query = URLComponents(url: request.url ?? URL(fileURLWithPath: "/"), resolvingAgainstBaseURL: false)?
                .queryItems ?? []
            let offset = query.first(where: { $0.name == "offset" })?.value ?? "0"
            let limit = query.first(where: { $0.name == "limit" })?.value ?? "20"
            switch path {
            case "/api/v1/shows/s1":
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            case "/api/v1/shows":
                return .init(json: "[]")
            case "/api/v1/seasons/sea1":
                return .init(json: seasonDetail)
            case "/api/v1/seasons/sea1/items":
                if offset == "0" {
                    return .init(json: macDetailEpisodesPageJSON(
                        offset: 0,
                        limit: Int(limit) ?? 20,
                        total: 22,
                        episodes: firstPageEpisodes
                    ))
                }
                return .init(json: macDetailEpisodesPageJSON(
                    offset: 20,
                    limit: 20,
                    total: 22,
                    episodes: secondPageEpisodes
                ))
            default:
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let recorder = MacDetailRecorder()
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacSeasonDetailView(seasonId: "sea1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) }
            ),
            size: CGSize(width: 1180, height: 4200)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("season detail loaded with paginated episodes") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Season One")
                && snapshot.contains(strings.episodesCount(22))
                && snapshot.contains(strings.common.loadMore)
        }
        try await host.settle()
        let firstSnapshot = host.accessibilitySnapshot()
        #expect(firstSnapshot.contains("Episode 20"))
        #expect(firstSnapshot.contains(strings.detail.sourceUnavailable))
        #expect(firstSnapshot.contains(strings.playNamed("Missing Episode")) == false)
        #expect(firstSnapshot.contains(strings.playNamed("Episode 2")))
        #expect(firstSnapshot.contains(strings.openDetails("E1 Missing Episode")))
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").count == 1)
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").first?.query["offset"] == "0")
        #expect(log.requests(path: "/api/v1/seasons/sea1/items").first?.query["limit"] == "20")

        #expect(host.press(label: strings.playNamed("Episode 2")))
        try await macHostedAXWait("season Play handler called") {
            recorder.played.map(\.id) == ["e1"]
        }

        #expect(host.press(label: strings.common.loadMore))
        try await macHostedAXWait("second episode page loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Episode 21")
                && snapshot.contains("Episode 22")
                && !snapshot.contains(strings.common.loadMore)
        }
        let itemRequests = log.requests(path: "/api/v1/seasons/sea1/items")
        #expect(itemRequests.count == 2)
        #expect(itemRequests.last?.query["offset"] == "20")
        #expect(itemRequests.last?.query["limit"] == "20")
        #expect(log.count(path: "/api/v1/seasons/sea1") == 1)
        #expect(host.accessibilitySnapshot().contains(strings.playNamed("Episode 22")))
    }

    @Test("Home spotlight and Continue watching play directly while retaining Open Details")
    func homeDirectPlayAndOpenDetails() async throws {
        let log = MacDetailRequestLog()
        let stub = MacDetailStubSession { request in
            log.append(request)
            if request.url?.path == "/api/v1/home" {
                return .init(json: macDetailHomeJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let home = HomeStore()
        await home.load(client: session.client)
        let recorder = MacDetailRecorder()
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacHomeView(
                    store: home,
                    session: session,
                    onOpen: { target in recorder.recordOpen(target) }
                ),
                sessionStore: sessionStore,
                play: { item in recorder.recordPlay(item) }
            ),
            size: CGSize(width: 1280, height: 1400)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("Home loaded") {
            host.accessibilitySnapshot().contains("The Long Voyage")
        }
        try await host.settle()
        let snapshot = host.accessibilitySnapshot()
        let resumeLabel = "\(strings.home.resume), The Long Voyage"
        #expect(snapshot.contains(resumeLabel))
        #expect(snapshot.contains(strings.playNamed("The Long Voyage")) == false)
        #expect(snapshot.contains(strings.openDetails("The Long Voyage")))
        #expect(snapshot.contains(strings.playNamed("Second")))
        #expect(snapshot.contains(strings.playNamed("Gone")) == false)
        #expect(snapshot.contains(strings.playNamed("Next Gone")) == false)
        #expect(snapshot.contains("Gone"))
        #expect(
            host.values(containing: "Second")
                .contains(MacHomeFormatting.percentText(
                    0.1,
                    locale: AppLocale.en.foundationLocale
                ))
        )
        #expect(log.count(path: "/api/v1/home") == 1)
        #expect(log.requests.count == 1)

        #expect(host.press(label: resumeLabel))
        try await macHostedAXWait("spotlight direct Play called") {
            recorder.played.map(\.id) == ["voyage"]
        }
        #expect(log.requests.count == 1, "Direct Play must not fan out network requests")

        #expect(host.press(label: strings.openDetails("The Long Voyage")))
        try await macHostedAXWait("spotlight Open Details retained") {
            recorder.opened == [.item("voyage")]
        }

        #expect(host.press(label: strings.playNamed("Second")))
        try await macHostedAXWait("Continue watching direct Play called") {
            recorder.played.map(\.id) == ["voyage", "second"]
        }
        #expect(log.requests.count == 1, "Continue watching Play must not fan out network requests")
    }

    @Test("kid profiles hide ratings across item detail and localized Arabic layout renders")
    func kidRatingsAndArabicLayout() async throws {
        let log = MacDetailRequestLog()
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/technical-info") {
                return .init(json: macDetailTechnicalJSON)
            }
            if path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival", rating: "PG-13"))
            }
            if path == "/api/v1/seasons/sea1" {
                return .init(json: macDetailSeasonJSON("sea1", showTitle: "Harbor Lights", name: "الموسم الأول"))
            }
            if path == "/api/v1/shows/s1" {
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            }
            if path == "/api/v1/shows" {
                return .init(json: "[]")
            }
            if path == "/api/v1/seasons/sea1/items" {
                return .init(json: macDetailEpisodesPageJSON(
                    offset: 0,
                    limit: 20,
                    total: 1,
                    episodes: [
                        macDetailEpisodeJSON("e1", title: "الحلقة", number: 1, rating: "TV-14"),
                    ]
                ))
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (kidStore, kidSession) = try macDetailSession(stub: stub, user: macDetailKidUser)

        let itemHost = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: kidSession, refreshRevision: 0),
                sessionStore: kidStore
            ),
            size: hostSize
        )
        defer { itemHost.tearDown() }
        try await macHostedAXWait("kid item detail loaded") {
            itemHost.accessibilitySnapshot().contains("Arrival")
        }
        try await itemHost.settle()
        #expect(itemHost.accessibilitySnapshot().contains("PG-13") == false)

        let (arabicStore, arabicSession) = try macDetailSession(stub: stub)
        let arabicStrings = AppStrings.forLocale(.ar)
        let seasonHost = MacHostedAXHost(
            root: macDetailRoot(
                MacSeasonDetailView(seasonId: "sea1", session: arabicSession, refreshRevision: 0),
                sessionStore: arabicStore,
                locale: .ar
            ),
            size: CGSize(width: 1180, height: 1400)
        )
        defer { seasonHost.tearDown() }
        let arabicEpisodeLabel = arabicStrings.openDetails(
            arabicStrings.episodeNumber(1, locale: AppLocale.ar.foundationLocale) + " الحلقة"
        )
        try await macHostedAXWait("Arabic season detail loaded") {
            let snapshot = seasonHost.accessibilitySnapshot()
            return snapshot.contains(arabicStrings.detail.episodes)
                && snapshot.contains(arabicEpisodeLabel)
        }
        try await seasonHost.settle()
        let arabicSnapshot = seasonHost.accessibilitySnapshot()
        #expect(arabicSnapshot.contains(arabicStrings.detail.sourceUnavailable) == false)
        #expect(arabicSnapshot.contains(arabicEpisodeLabel))
        #expect(arabicSnapshot.contains("TV-14"))
    }

    @Test("Arabic item detail keeps genres and playback mode in the hero with Play on the right")
    func arabicItemHeroSummaryAndActionOrder() async throws {
        let itemJSON = #"{"id":"m1","library_id":"movies","title":"Arrival","year":2016,"favorited":false,"content_rating":"PG-13","runtime":116,"overview":"A quiet crossing.","genres":[{"id":"g1","name":"Drama","key":"drama"},{"id":"g2","name":"Science Fiction","key":"science_fiction"}]}"#
        let technicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","resolution_width":1920,"resolution_height":1080,"duration_seconds":3600}}"#
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" { return .init(json: itemJSON) }
            if path == "/api/v1/items/m1/technical-info" { return .init(json: technicalJSON) }
            if path == "/api/v1/browse" { return .init(json: macDetailEmptyBrowsePageJSON) }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                locale: .ar,
                play: { _ in },
                download: { _ in }
            ),
            size: CGSize(width: 1180, height: 1500)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.ar)
        let technicalInfo = TechnicalInfo(
            probeState: "ok",
            summary: TechnicalSummary(
                container: "mp4",
                videoCodec: "h264",
                audioCodec: "aac",
                resolutionWidth: 1920,
                resolutionHeight: 1080
            )
        )
        let modeLabel = try #require(strings.playbackModeLabel(for: technicalInfo))
        try await macHostedAXWait("Arabic hero loaded with genres and playback mode") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Arrival")
                && snapshot.contains(strings.genres.drama)
                && snapshot.contains(modeLabel)
        }
        try await host.settle()

        let snapshot = host.accessibilitySnapshot()
        #expect(snapshot.contains(strings.genres.scienceFiction))
        #expect(snapshot.contains(strings.detail.genres) == false)
        #expect(snapshot.contains(strings.detail.details))
        #expect(snapshot.contains("H264"))
        #expect(snapshot.contains("1920 × 1080"))
        #expect(snapshot.strings.filter { $0.contains(modeLabel) }.count == 1)

        let play = try #require(host.frame(label: strings.playNamed("Arrival")))
        let favorite = try #require(host.frame(label: strings.common.addFavorite))
        let download = try #require(host.frame(label: strings.downloadNamed("Arrival")))
        let window = try #require(host.windowFrame())
        #expect(play.maxX > favorite.maxX)
        #expect(favorite.maxX > download.maxX)
        #expect(window.maxX - play.maxX < 100)
        #expect(abs(play.minY - favorite.minY) <= 2)
        #expect(abs(favorite.minY - download.minY) <= 2)

        let titleFrame = try #require(host.frame(label: "Arrival"))
        let modeFrame = try #require(host.frame(containing: modeLabel))
        #expect(modeFrame.midX > window.midX)
        #expect(modeFrame.minY >= titleFrame.maxY - 2)
        #expect(modeFrame.maxY <= play.minY + 2)
    }

    @Test("item detail hides playback mode when technical info fails and recovers from Details retry")
    func itemPlaybackModeFailureAndRetry() async throws {
        let itemJSON = #"{"id":"m1","library_id":"movies","title":"Arrival","year":2016,"favorited":false,"content_rating":"PG-13","runtime":116,"overview":"A quiet crossing.","genres":[{"id":"g1","name":"Drama","key":"drama"}]}"#
        let technicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","resolution_width":1920,"resolution_height":1080}}"#
        let failure = MacDetailURLProtocol.Response(
            status: 422,
            json: #"{"code":"invalid","message":"Probe unavailable"}"#
        )
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" { return .init(json: itemJSON) }
            if path == "/api/v1/items/m1/technical-info" { return failure }
            if path == "/api/v1/browse" { return .init(json: macDetailEmptyBrowsePageJSON) }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore,
                locale: .en,
                play: { _ in }
            ),
            size: CGSize(width: 1180, height: 1400)
        )
        defer { host.tearDown() }

        let strings = AppStrings.forLocale(.en)
        try await macHostedAXWait("technical info failure surfaced in Details") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Arrival")
                && snapshot.contains("Probe unavailable")
                && snapshot.contains(strings.common.tryAgain)
        }
        try await host.settle()
        let failedSnapshot = host.accessibilitySnapshot()
        #expect(failedSnapshot.contains(strings.player.directPlay) == false)
        #expect(failedSnapshot.contains(strings.player.adaptiveStream) == false)
        #expect(failedSnapshot.contains(strings.genres.drama))

        stub.setHandler { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" { return .init(json: itemJSON) }
            if path == "/api/v1/items/m1/technical-info" { return .init(json: technicalJSON) }
            if path == "/api/v1/browse" { return .init(json: macDetailEmptyBrowsePageJSON) }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        #expect(host.press(label: strings.common.tryAgain))
        let modeLabel = strings.player.directPlay
        try await macHostedAXWait("technical info retry shows playback mode in hero") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(modeLabel)
                && snapshot.contains("Probe unavailable") == false
        }
        try await host.settle()
        let recovered = host.accessibilitySnapshot()
        #expect(recovered.contains(strings.player.adaptiveStream) == false)
        #expect(recovered.strings.filter { $0.contains(modeLabel) }.count == 1)
    }

    @Test("detail hero trims artwork paths and falls back to the poster")
    func detailResponsivePolicies() {
        #expect(
            MacDetailActionPolicy.heroArtworkPath(
                backdrop: " /backdrop.jpg ",
                poster: "/poster.jpg"
            ) == "/backdrop.jpg"
        )
        #expect(
            MacDetailActionPolicy.heroArtworkPath(
                backdrop: "   ",
                poster: " /poster.jpg "
            ) == "/poster.jpg"
        )
        #expect(MacDetailActionPolicy.heroArtworkPath(backdrop: nil, poster: "\n") == nil)
        #expect(MacDetailActionPolicy.heroArtworkPath(backdrop: nil, poster: nil) == nil)
    }

    @Test("narrow episode rows stack artwork above the text instead of squeezing a column")
    func narrowEpisodeRowStacks() async throws {
        let baseURL = try #require(URL(string: macDetailBaseURLString))
        let client = MarinerClient(baseURL: baseURL)
        let episode = MediaItem(
            id: "e1",
            libraryId: "shows",
            title: "A Very Long Episode Title That Needs Room",
            year: 2020,
            overview: "An episode overview that needs a readable measure.",
            episodeNumber: 2,
            seasonNumber: 1,
            showTitle: "Harbor Lights",
            seasonId: "sea1",
            runtime: 47
        )
        let strings = AppStrings.forLocale(.en)
        let locale = AppLocale.en.foundationLocale
        let label = MacDetailActionPolicy.episodeAccessibilityLabel(
            episode,
            showsRating: true,
            strings: strings,
            locale: locale
        )

        func root(width: CGFloat) -> some View {
            ScrollView {
                MacLibraryEpisodeRow(
                    episode: episode,
                    client: client,
                    showsRating: true,
                    showsPlayBadge: false
                )
                .frame(width: width)
                .padding(.vertical, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.locale, locale)
            .environment(\.marinerLayout, MarinerThemeLayout())
            .marinerThemeContext(.marinerDark)
            .background(MarinerPalette.background)
        }

        let wideHost = MacHostedAXHost(
            root: root(width: 520),
            size: CGSize(width: 520, height: 700)
        )
        defer { wideHost.tearDown() }
        try await macHostedAXWait("wide episode row laid out") {
            wideHost.frame(label: label) != nil
        }
        try await wideHost.settle()
        let wideHeight = try #require(wideHost.frame(label: label)).height

        let narrowHost = MacHostedAXHost(
            root: root(width: 260),
            size: CGSize(width: 260, height: 900)
        )
        defer { narrowHost.tearDown() }
        try await macHostedAXWait("narrow episode row stacked") {
            guard let frame = narrowHost.frame(label: label) else { return false }
            return frame.height > wideHeight + 20
        }
        try await narrowHost.settle()
        let narrowFrame = try #require(narrowHost.frame(label: label))
        #expect(narrowFrame.height > wideHeight + 20)
        #expect(narrowFrame.width <= 261)
    }

    @Test("narrow detail hero stacks its poster above the title")
    func narrowHeroStacksIdentity() async throws {
        let baseURL = try #require(URL(string: macDetailBaseURLString))
        let client = MarinerClient(baseURL: baseURL)

        func root(width: CGFloat) -> some View {
            ScrollView {
                MacLibraryDetailHeroView(
                    title: "Arrival",
                    eyebrow: "Film",
                    metadata: ["2016"],
                    overview: nil,
                    backdropPath: nil,
                    posterPath: nil,
                    client: client
                )
                .frame(width: width, alignment: .leading)
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.locale, AppLocale.en.foundationLocale)
            .environment(\.marinerLayout, MarinerThemeLayout())
            .environment(\.dynamicTypeSize, .large)
            .marinerThemeContext(.marinerDark)
            .background(MarinerPalette.background)
        }

        let wideHost = MacHostedAXHost(
            root: root(width: 460),
            size: CGSize(width: 500, height: 1200)
        )
        defer { wideHost.tearDown() }
        try await macHostedAXWait("wide hero laid out") {
            wideHost.frame(label: "Arrival") != nil
        }
        try await wideHost.settle()
        let wideTitle = try #require(wideHost.frame(label: "Arrival"))
        let wideWindow = try #require(wideHost.windowFrame())
        let wideOffset = wideTitle.minY - wideWindow.minY

        let narrowHost = MacHostedAXHost(
            root: root(width: 390),
            size: CGSize(width: 430, height: 1400)
        )
        defer { narrowHost.tearDown() }
        try await macHostedAXWait("narrow hero stacked") {
            guard let title = narrowHost.frame(label: "Arrival"),
                  let window = narrowHost.windowFrame()
            else { return false }
            return title.minY - window.minY > wideOffset + 100
        }
        try await narrowHost.settle()
        let narrowTitle = try #require(narrowHost.frame(label: "Arrival"))
        let narrowWindow = try #require(narrowHost.windowFrame())
        #expect(narrowTitle.minY - narrowWindow.minY > wideOffset + 100)
    }

    @Test("item detail renders populated English and Arabic captures with synthetic artwork")
    func populatedItemDetailRendering() async throws {
        let technicalJSON = #"{"probe_state":"ok","summary":{"container":"mp4","video_codec":"h264","audio_codec":"aac","resolution_width":1920,"resolution_height":1080,"duration_seconds":3600}}"#
        let englishOverview = "A linguist meets visitors and learns to listen across time."
        let arabicOverview = "تلتقي لغوية بزوار وتتعلم الإنصات عبر الزمن."
        let stub = MacDetailStubSession { request in
            let path = request.url?.path ?? ""
            if path == "/api/v1/items/m1" {
                return .init(json: macDetailRichItemJSON(title: "Arrival", overview: englishOverview))
            }
            if path == "/api/v1/items/m1/technical-info" {
                return .init(json: technicalJSON)
            }
            if path == "/api/v1/browse" {
                return .init(json: macDetailEmptyBrowsePageJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let loader = MacArtworkLoader(
            namespace: session.client.cacheNamespace,
            waitForRetry: { _ in }
        )
        let backdropData = macDetailSyntheticPNG(width: 720, height: 360, seed: 2)
        let posterData = macDetailSyntheticPNG(width: 240, height: 360, seed: 5)
        _ = await loader.image(
            for: MacArtworkKey(
                namespace: session.client.cacheNamespace,
                path: "/synthetic/backdrop.jpg",
                rendition: .backdrop
            )
        ) { backdropData }
        _ = await loader.image(
            for: MacArtworkKey(
                namespace: session.client.cacheNamespace,
                path: "/synthetic/poster.jpg",
                rendition: .card
            )
        ) { posterData }

        var englishBitmap: MacPartyBitmap?
        var arabicBitmap: MacPartyBitmap?
        for locale in [AppLocale.en, .ar] {
            let title = locale == .ar ? "الوصول" : "Arrival"
            let overview = locale == .ar ? arabicOverview : englishOverview
            stub.setHandler { request in
                let path = request.url?.path ?? ""
                if path == "/api/v1/items/m1" {
                    return .init(json: macDetailRichItemJSON(title: title, overview: overview))
                }
                if path == "/api/v1/items/m1/technical-info" {
                    return .init(json: technicalJSON)
                }
                if path == "/api/v1/browse" {
                    return .init(json: macDetailEmptyBrowsePageJSON)
                }
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
            let strings = AppStrings.forLocale(locale)
            let host = MacHostedAXHost(
                root: macDetailRoot(
                    MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                    sessionStore: sessionStore,
                    locale: locale,
                    play: { _ in },
                    download: { _ in },
                    loader: loader
                ),
                size: CGSize(width: 1180, height: 1500)
            )
            defer { host.tearDown() }
            try await macHostedAXWait("\(locale.rawValue) populated item detail loaded") {
                let snapshot = host.accessibilitySnapshot()
                return snapshot.contains(title)
                    && snapshot.contains(strings.genres.drama)
                    && snapshot.contains(strings.player.directPlay)
            }
            try await host.settle()
            try await host.settle()
            let snapshot = host.accessibilitySnapshot()
            #expect(snapshot.contains(title))
            #expect(snapshot.contains(strings.genres.scienceFiction))
            #expect(snapshot.contains(strings.player.directPlay))
            #expect(snapshot.contains("Ada Rivera"))
            #expect(snapshot.contains(strings.detail.details))

            let play = try #require(host.frame(label: strings.playNamed(title)))
            let favorite = try #require(host.frame(label: strings.common.addFavorite))
            let window = try #require(host.windowFrame())
            #expect(play.height >= 44)
            #expect(play.minX >= window.minX - 1)
            #expect(play.maxX <= window.maxX + 1)
            if locale == .ar {
                #expect(play.maxX > favorite.maxX)
            } else {
                #expect(play.minX < favorite.minX)
            }

            let bitmap = try host.bitmap()
            #expect(bitmap.pixelWidth >= 1180)
            #expect(bitmap.pixelHeight >= 1500)
            #expect(bitmap.distinctColors >= 12)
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
}

// MARK: - Subtitle management

@Suite("Mac detail subtitle management", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDetailSubtitleTests {
    private let hostSize = CGSize(width: 1180, height: 1000)

    @Test("item detail gates Subtitles to video libraries and opens the refreshed sheet")
    func itemDetailSubtitleSheetAndGating() async throws {
        let log = MacDetailRequestLog()
        let trackIds = MacDetailLocked<[(id: String, source: String, language: String, title: String)]>([
            ("embedded", "embedded", "en", "English"),
            ("downloaded-fr", "downloaded", "fr", "French"),
        ])
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailMovieJSON("m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalWithFPSJSON)
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                let tracks = trackIds.get().map {
                    macDetailTrackJSON(
                        id: $0.id,
                        source: $0.source,
                        language: $0.language,
                        title: $0.title
                    )
                }.joined(separator: ",")
                return .init(json: "[\(tracks)]")
            }
            if method == "GET", path == "/api/v1/items/song" {
                return .init(json: macDetailMusicJSON(id: "song", title: "Blue Hour"))
            }
            if method == "GET", path == "/api/v1/items/song/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let strings = AppStrings.forLocale(.en)

        do {
            let host = MacHostedAXHost(
                root: macDetailRoot(
                    MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0)
                        .environment(
                            \.macBrowseLibraries,
                            [MediaLibrary(id: "movies", name: "Movies", type: "movie", itemCount: 2)]
                        ),
                    sessionStore: sessionStore,
                    play: { _ in }
                ),
                size: hostSize
            )
            defer { host.tearDown() }

            try await macHostedAXWait("item detail loaded with Subtitles") {
                let snapshot = host.accessibilitySnapshot()
                return snapshot.contains("Arrival")
                    && snapshot.contains(strings.subtitles.heading)
            }
            try await macHostedAXWait("item technical info loaded before opening subtitles") {
                host.accessibilitySnapshot().contains(strings.player.directPlay)
            }
            try await host.settle()
            #expect(log.requests(path: "/api/v1/items/m1/subtitles").isEmpty)

            #expect(host.press(label: strings.subtitles.heading))
            try await macHostedAXWait("native subtitle sheet loaded tracks") {
                host.allWindowsSnapshot().contains(strings.subtitles.available)
                    && log.count(path: "/api/v1/items/m1/subtitles") == 1
            }
            try await host.settle()
            let sheetSnapshot = host.allWindowsSnapshot()
            #expect(sheetSnapshot.contains(strings.subtitles.heading))
            #expect(
                sheetSnapshot.strings.contains {
                    $0.contains("Arrival") && $0.contains(strings.subtitles.fps)
                }
            )
            #expect(sheetSnapshot.contains("English"))
            #expect(sheetSnapshot.contains("French"))
            #expect(sheetSnapshot.contains(strings.removeTrack("French")))
            #expect(!sheetSnapshot.contains(strings.removeTrack("English")))
            let tracksRequest = try #require(log.requests(path: "/api/v1/items/m1/subtitles").first)
            #expect(tracksRequest.method == "GET")
            #expect(tracksRequest.header("Authorization") == "Bearer token-1")
            #expect(tracksRequest.header("X-Mariner-Device") == "dev-1")

            #expect(host.pressInAnyWindow(label: strings.common.close))
            try await macHostedAXWait("subtitle sheet closed") {
                !host.allWindowsSnapshot().contains(strings.subtitles.available)
            }

            trackIds.mutate { $0.append(("downloaded-new", "downloaded", "en", "New Track")) }
            #expect(host.press(label: strings.subtitles.heading))
            try await macHostedAXWait("subtitle sheet refreshed on reopen") {
                let snapshot = host.allWindowsSnapshot()
                return snapshot.contains("New Track")
                    && snapshot.contains(strings.removeTrack("New Track"))
                    && log.count(path: "/api/v1/items/m1/subtitles") == 2
            }
        }

        let musicHost = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "song", session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 1180, height: 900)
        )
        defer { musicHost.tearDown() }
        try await macHostedAXWait("music detail loaded") {
            musicHost.accessibilitySnapshot().contains("Blue Hour")
        }
        try await musicHost.settle()
        #expect(!musicHost.accessibilitySnapshot().contains(strings.subtitles.heading))
        #expect(log.requests(path: "/api/v1/items/song/subtitles").isEmpty)
    }

    @Test("subtitle sheet searches, filters and previews readable cues without downloading")
    func subtitleSearchFilterPreview() async throws {
        let log = MacDetailRequestLog()
        let previewFails = MacDetailLocked(true)
        let candidatesJSON = "[" + [
            macDetailCandidateJSON(
                providerFileId: "file-fr-24",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.FR.24",
                hearingImpaired: true,
                forced: true,
                downloads: 1200,
                fps: 23.976,
                uploader: "alice",
                year: 2024
            ),
            macDetailCandidateJSON(
                providerFileId: "file-fr-25",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.FR.25",
                downloads: 50,
                fps: 25,
                uploader: "bob",
                year: 2024
            ),
            macDetailCandidateJSON(
                providerFileId: "file-en",
                language: "en",
                title: "English",
                releaseName: "Blue.Hour.EN",
                downloads: 900,
                fps: 24,
                uploader: "carol",
                year: 2024
            ),
        ].joined(separator: ",") + "]"
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                return .init(json: "[\(macDetailTrackJSON(id: "embedded", source: "embedded", language: "en", title: "English"))]")
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles/search" {
                return .init(json: candidatesJSON)
            }
            if method == "POST", path == "/api/v1/items/m1/subtitles/preview" {
                if previewFails.get() {
                    return .init(status: 500, json: #"{"code":"internal_error","message":"preview failed"}"#)
                }
                return .init(
                    status: 200,
                    headers: ["Content-Type": "text/vtt; charset=utf-8"],
                    body: Data("WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello from preview".utf8)
                )
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "Arrival",
                    itemFps: 23.976,
                    session: session
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 720, height: 900)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macHostedAXWait("subtitle sheet tracks loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.available)
                && snapshot.contains("English")
                && snapshot.contains(strings.subtitles.findOnline)
        }
        try await host.settle()
        #expect(host.press(label: strings.subtitles.findOnline))
        try await macHostedAXWait("provider candidates loaded") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/m1/subtitles/search") == 1
                && snapshot.contains("Blue.Hour.FR.24")
                && snapshot.contains("Blue.Hour.FR.25")
                && snapshot.contains("Blue.Hour.EN")
        }
        try await host.settle()
        let searchRequest = try #require(
            log.requests(path: "/api/v1/items/m1/subtitles/search").first
        )
        #expect(searchRequest.method == "GET")
        #expect(searchRequest.header("Authorization") == "Bearer token-1")
        let candidateSnapshot = host.accessibilitySnapshot()
        #expect(candidateSnapshot.contains(strings.subtitles.perfectMatch))
        #expect(candidateSnapshot.contains(strings.subtitles.forced))
        #expect(candidateSnapshot.contains(strings.subtitles.sdH))
        #expect(candidateSnapshot.contains(strings.subtitles.downloads))
        #expect(candidateSnapshot.contains(strings.subtitles.fps))
        #expect(candidateSnapshot.contains("2024"))
        #expect(candidateSnapshot.contains("alice"))

        let frenchName = try #require(
            SubtitleLanguage.displayName(for: "fr", locale: AppLocale.en.foundationLocale)
        )
        #expect(host.press(label: frenchName))
        try await macHostedAXWait("language chip filters candidates") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Blue.Hour.FR.24")
                && snapshot.contains("Blue.Hour.FR.25")
                && !snapshot.contains("Blue.Hour.EN")
        }

        let previewLabel = "\(strings.subtitles.preview), Blue.Hour.FR.24"
        #expect(host.press(label: previewLabel))
        try await macHostedAXWait("preview failure shown") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/m1/subtitles/preview", method: "POST") == 1
                && snapshot.contains(strings.subtitles.previewFailed)
        }
        let previewRequest = try #require(
            log.requests(path: "/api/v1/items/m1/subtitles/preview", method: "POST").first
        )
        #expect(previewRequest.header("Authorization") == "Bearer token-1")
        let previewBody = macDetailJSONObject(previewRequest)
        #expect(Set(previewBody.keys) == [
            "provider", "provider_file_id", "language", "title", "release_name",
            "forced", "hearing_impaired",
        ])
        #expect(previewBody["provider"] as? String == "opensubtitles")
        #expect(previewBody["provider_file_id"] as? String == "file-fr-24")
        #expect(previewBody["language"] as? String == "fr")
        #expect(previewBody["title"] as? String == "French")
        #expect(previewBody["release_name"] as? String == "Blue.Hour.FR.24")
        #expect(previewBody["forced"] as? Bool == true)
        #expect(previewBody["hearing_impaired"] as? Bool == true)
        #expect(log.requests(path: "/api/v1/items/m1/subtitles/download").isEmpty)

        previewFails.set(false)
        let retryLabel = "\(strings.common.tryAgain), \(strings.subtitles.previewFailed)"
        try await macHostedAXWait("preview retry enabled") {
            host.press(label: retryLabel)
        }
        try await macHostedAXWait("readable preview loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Hello from preview")
                && snapshot.contains("00:01 --> 00:03")
                && !snapshot.contains("WEBVTT")
        }
        try await host.settle()
        #expect(log.count(path: "/api/v1/items/m1/subtitles/preview", method: "POST") == 2)
        #expect(log.requests(path: "/api/v1/items/m1/subtitles/download").isEmpty)

        let closePreviewLabel = "\(strings.common.close), \(strings.subtitles.preview)"
        #expect(host.press(label: closePreviewLabel))
        try await macHostedAXWait("preview closed") {
            !host.accessibilitySnapshot().contains("Hello from preview")
        }
    }

    @Test("subtitle sheet reports search states and download quota with refreshed tracks")
    func subtitleSearchStatesAndDownload() async throws {
        let log = MacDetailRequestLog()
        let searchPhase = MacDetailLocked(0)
        let candidatesJSON = "[" + [
            macDetailCandidateJSON(
                providerFileId: "file-ok",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.OK",
                forced: true,
                downloads: 1200,
                fps: 23.976,
                uploader: "alice",
                year: 2024
            ),
            macDetailCandidateJSON(
                providerFileId: "file-quota",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.Quota",
                downloads: 10,
                fps: 25
            ),
            macDetailCandidateJSON(
                providerFileId: "file-disabled",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.Disabled",
                downloads: 20,
                fps: 25
            ),
            macDetailCandidateJSON(
                providerFileId: "file-bad",
                language: "fr",
                title: "French",
                releaseName: "Blue.Hour.Bad",
                downloads: 30,
                fps: 25
            ),
        ].joined(separator: ",") + "]"
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                return .init(json: "[]")
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles/search" {
                switch searchPhase.get() {
                case 0:
                    return .init(status: 404, json: #"{"code":"not_found","message":"no subtitles found"}"#)
                case 1:
                    return .init(status: 422, json: #"{"code":"unprocessable_entity","message":"disabled"}"#)
                case 2:
                    return .init(status: 400, json: #"{"code":"invalid_request","message":"busy"}"#)
                default:
                    return .init(json: candidatesJSON)
                }
            }
            if method == "POST", path == "/api/v1/items/m1/subtitles/download" {
                let body = macDetailJSONObject(request)
                let fileId = body["provider_file_id"] as? String ?? ""
                switch fileId {
                case "file-ok":
                    return .init(json: macDetailTrackJSON(
                        id: "downloaded-ok",
                        source: "downloaded",
                        language: "fr",
                        title: "Downloaded OK"
                    ))
                case "file-quota":
                    return .init(
                        status: 429,
                        json: #"{"code":"too_many_requests","message":"too many downloaded subtitles for this item"}"#
                    )
                case "file-disabled":
                    return .init(status: 422, json: #"{"code":"unprocessable_entity","message":"disabled"}"#)
                default:
                    return .init(status: 500, json: #"{"code":"internal_error","message":"download failed"}"#)
                }
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "Arrival",
                    itemFps: 23.976,
                    session: session
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 720, height: 1100)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macHostedAXWait("empty subtitle library loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.none)
                && snapshot.contains(strings.subtitles.findOnline)
        }
        try await host.settle()

        #expect(host.press(label: strings.subtitles.findOnline), "phase 0 press")
        try await macHostedAXWait("search no-results state") {
            host.accessibilitySnapshot().contains(strings.subtitles.noneFound)
                && log.count(path: "/api/v1/items/m1/subtitles/search") == 1
        }

        searchPhase.set(1)
        #expect(host.press(label: strings.subtitles.findOnline), "phase 1 press")
        try await macHostedAXWait("search disabled state") {
            host.accessibilitySnapshot().contains(strings.subtitles.disabled)
                && log.count(path: "/api/v1/items/m1/subtitles/search") == 2
        }

        searchPhase.set(2)
        #expect(host.press(label: strings.subtitles.findOnline), "phase 2 press")
        try await macHostedAXWait("search failure state") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.searchFailed)
                && snapshot.contains(strings.common.tryAgain)
                && log.count(path: "/api/v1/items/m1/subtitles/search") == 3
        }

        searchPhase.set(3)
        try await macHostedAXWait("search retry enabled") {
            host.press(label: strings.common.tryAgain)
        }
        try await macHostedAXWait("search results loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Blue.Hour.OK")
                && snapshot.contains("Blue.Hour.Quota")
                && snapshot.contains("Blue.Hour.Disabled")
                && snapshot.contains("Blue.Hour.Bad")
                && log.count(path: "/api/v1/items/m1/subtitles/search") == 4
        }
        try await host.settle()

        #expect(host.press(label: "\(strings.subtitles.download), Blue.Hour.OK"))
        try await macHostedAXWait("downloaded track appears immediately") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Downloaded OK")
                && snapshot.contains(strings.removeTrack("Downloaded OK"))
                && log.count(path: "/api/v1/items/m1/subtitles/download", method: "POST") == 1
        }
        let downloadRequest = try #require(
            log.requests(path: "/api/v1/items/m1/subtitles/download", method: "POST").first
        )
        #expect(downloadRequest.header("Authorization") == "Bearer token-1")
        let downloadBody = macDetailJSONObject(downloadRequest)
        #expect(Set(downloadBody.keys) == [
            "provider", "provider_file_id", "language", "title", "release_name",
            "forced", "hearing_impaired",
        ])
        #expect(downloadBody["provider_file_id"] as? String == "file-ok")
        #expect(downloadBody["language"] as? String == "fr")
        #expect(downloadBody["title"] as? String == "French")
        #expect(downloadBody["release_name"] as? String == "Blue.Hour.OK")
        #expect(downloadBody["forced"] as? Bool == true)
        #expect(downloadBody["hearing_impaired"] as? Bool == false)

        #expect(host.press(label: "\(strings.subtitles.download), Blue.Hour.Quota"))
        try await macHostedAXWait("download quota feedback shown") {
            host.accessibilitySnapshot().contains(strings.subtitles.quotaExceeded)
                && log.count(path: "/api/v1/items/m1/subtitles/download", method: "POST") == 2
        }

        #expect(host.press(label: "\(strings.subtitles.download), Blue.Hour.Disabled"))
        try await macHostedAXWait("download disabled feedback shown") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.disabled)
                && !snapshot.contains(strings.subtitles.quotaExceeded)
        }

        #expect(host.press(label: "\(strings.subtitles.download), Blue.Hour.Bad"))
        try await macHostedAXWait("download failure feedback shown") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.downloadFailed)
                && log.count(path: "/api/v1/items/m1/subtitles/download", method: "POST") == 4
        }
        try await host.settle()
        let finalSnapshot = host.accessibilitySnapshot()
        #expect(finalSnapshot.contains("Downloaded OK"))
        #expect(finalSnapshot.contains(strings.removeTrack("Downloaded OK")))
    }

    @Test("subtitle sheet confirms deletion, reports failures and refreshes tracks")
    func subtitleConfirmedDeletion() async throws {
        let log = MacDetailRequestLog()
        let trackIds = MacDetailLocked(["embedded", "downloaded-a", "downloaded-b"])
        let deleteFails = MacDetailLocked(false)
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                let tracks = trackIds.get().map { id -> String in
                    switch id {
                    case "embedded":
                        return macDetailTrackJSON(
                            id: "embedded",
                            source: "embedded",
                            language: "en",
                            title: "Embedded"
                        )
                    case "downloaded-a":
                        return macDetailTrackJSON(
                            id: "downloaded-a",
                            source: "downloaded",
                            language: "en",
                            title: "Downloaded A"
                        )
                    default:
                        return macDetailTrackJSON(
                            id: "downloaded-b",
                            source: "downloaded",
                            language: "en",
                            title: "Downloaded B"
                        )
                    }
                }.joined(separator: ",")
                return .init(json: "[\(tracks)]")
            }
            if method == "DELETE", path.hasPrefix("/api/v1/items/m1/subtitles/") {
                if deleteFails.get() {
                    return .init(
                        status: 422,
                        json: #"{"code":"unprocessable_entity","message":"cannot delete"}"#
                    )
                }
                let trackId = String(path.split(separator: "/").last ?? "")
                trackIds.mutate { $0.removeAll { $0 == trackId } }
                return .init(status: 204, headers: [:], body: Data())
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "Arrival",
                    itemFps: nil,
                    session: session
                ),
                sessionStore: sessionStore
            ),
            size: CGSize(width: 720, height: 1100)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.en)

        try await macHostedAXWait("downloaded subtitle tracks loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Downloaded A")
                && snapshot.contains("Downloaded B")
                && snapshot.contains(strings.removeTrack("Downloaded A"))
                && snapshot.contains(strings.removeTrack("Downloaded B"))
        }
        try await host.settle()

        #expect(host.press(label: strings.removeTrack("Downloaded A")))
        try await macHostedAXWait("removal confirmation shown") {
            host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        #expect(log.requests(path: "/api/v1/items/m1/subtitles/downloaded-a", method: "DELETE").isEmpty)
        _ = host.pressInAnyWindow(label: strings.collections.cancel)
        try await macHostedAXWait("removal confirmation cancelled") {
            !host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        #expect(host.accessibilitySnapshot().contains("Downloaded A"))
        #expect(log.requests(path: "/api/v1/items/m1/subtitles/downloaded-a", method: "DELETE").isEmpty)

        #expect(host.press(label: strings.removeTrack("Downloaded A")))
        try await macHostedAXWait("second removal confirmation shown") {
            host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        _ = host.pressInAnyWindow(label: strings.subtitles.remove)
        try await macHostedAXWait("downloaded track removed") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/m1/subtitles/downloaded-a", method: "DELETE") == 1
                && !snapshot.contains("Downloaded A")
                && !snapshot.contains(strings.removeTrack("Downloaded A"))
                && snapshot.contains("Embedded")
        }
        let deleteA = try #require(
            log.requests(path: "/api/v1/items/m1/subtitles/downloaded-a", method: "DELETE").first
        )
        #expect(deleteA.header("Authorization") == "Bearer token-1")
        try await macHostedAXWait("confirmation closed after delete") {
            !host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }

        deleteFails.set(true)
        #expect(host.press(label: strings.removeTrack("Downloaded B")))
        try await macHostedAXWait("failure removal confirmation shown") {
            host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        _ = host.pressInAnyWindow(label: strings.subtitles.remove)
        try await macHostedAXWait("delete failure keeps track") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.removeFailed)
                && snapshot.contains("Downloaded B")
                && snapshot.contains(strings.removeTrack("Downloaded B"))
                && log.count(path: "/api/v1/items/m1/subtitles/downloaded-b", method: "DELETE") == 1
        }
        try await macHostedAXWait("failure confirmation closed") {
            !host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }

        deleteFails.set(false)
        #expect(host.press(label: strings.removeTrack("Downloaded B")))
        try await macHostedAXWait("retry removal confirmation shown") {
            host.allWindowsSnapshot().contains(strings.subtitles.removeConfirm)
        }
        _ = host.pressInAnyWindow(label: strings.subtitles.remove)
        try await macHostedAXWait("deleted track refreshed and failure cleared") {
            let snapshot = host.accessibilitySnapshot()
            return log.count(path: "/api/v1/items/m1/subtitles/downloaded-b", method: "DELETE") == 2
                && !snapshot.contains("Downloaded B")
                && !snapshot.contains(strings.subtitles.removeFailed)
                && snapshot.contains("Embedded")
        }
        #expect(trackIds.get() == ["embedded"])
    }

    @Test("subtitle sheet expires the current session once and retired sessions stay idle")
    func subtitleSessionFence() async throws {
        let strings = AppStrings.forLocale(.en)
        let log = MacDetailRequestLog()
        let currentStub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                return .init(json: "[]")
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles/search" {
                return .init(status: 401, json: macDetailUnauthorizedJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await currentStub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: currentStub)
        do {
            let host = MacHostedAXHost(
                root: macDetailRoot(
                    MacSubtitleManagementSheet(
                        itemId: "m1",
                        itemTitle: "Arrival",
                        itemFps: nil,
                        session: session
                    ),
                    sessionStore: sessionStore
                ),
                size: CGSize(width: 720, height: 800)
            )
            defer { host.tearDown() }

            try await macHostedAXWait("sheet ready for expiry") {
                let snapshot = host.accessibilitySnapshot()
                return snapshot.contains(strings.subtitles.none)
                    && snapshot.contains(strings.subtitles.findOnline)
            }
            #expect(host.press(label: strings.subtitles.findOnline))
            try await macHostedAXWait("subtitle search 401 expires session") {
                sessionStore.currentSession == nil && sessionStore.notice != nil
            }
            #expect(log.count(path: "/api/v1/items/m1/subtitles/search") == 1)
            _ = host.press(label: strings.subtitles.findOnline)
            try await Task.sleep(for: .milliseconds(80))
            #expect(log.count(path: "/api/v1/items/m1/subtitles/search") == 1)
        }

        let staleLog = MacDetailRequestLog()
        let loginJSON = #"{"token":"token-2","user":{"id":"u2","username":"other","display_name":"Other","is_admin":false,"profile":{"id":"profile-u2","display_name":"Other","kind":"standard"}}}"#
        let staleStub = MacDetailStubSession { request in
            staleLog.append(request)
            let path = request.url?.path ?? ""
            if path == "/api/v1/auth/login" {
                return .init(json: loginJSON)
            }
            if path == "/api/v1/items/m1/subtitles" {
                return .init(status: 401, json: macDetailUnauthorizedJSON)
            }
            if path == "/api/v1/items/m1/subtitles/search" {
                return .init(status: 401, json: macDetailUnauthorizedJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await staleStub.invalidate() }
        let (staleStore, staleSession) = try macDetailSession(stub: staleStub)
        _ = try await staleStore.signIn(
            serverAddress: macDetailBaseURLString,
            username: "other",
            password: "secret"
        )
        let active = try #require(staleStore.currentSession)
        #expect(active.id != staleSession.id)

        let staleHost = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "Arrival",
                    itemFps: nil,
                    session: staleSession
                ),
                sessionStore: staleStore
            ),
            size: CGSize(width: 720, height: 800)
        )
        defer { staleHost.tearDown() }
        try await macHostedAXWait("retired sheet remains mounted") {
            staleHost.accessibilitySnapshot().contains(strings.subtitles.available)
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(staleHost.press(label: strings.subtitles.findOnline))
        try await Task.sleep(for: .milliseconds(100))
        #expect(staleLog.requests(path: "/api/v1/items/m1/subtitles").isEmpty)
        #expect(staleLog.requests(path: "/api/v1/items/m1/subtitles/search").isEmpty)
        #expect(staleStore.currentSession?.id == active.id)
    }

    @Test("Arabic subtitle sheet keeps localized controls usable at accessibility sizes")
    func subtitleArabicAccessibilityLayout() async throws {
        let log = MacDetailRequestLog()
        let candidateJSON = "[" + macDetailCandidateJSON(
            providerFileId: "file-ar",
            language: "ar",
            title: "العربية",
            releaseName: "فيلم.العربية",
            hearingImpaired: true,
            forced: true,
            downloads: 1200,
            fps: 23.976,
            uploader: "راوي",
            year: 2024
        ) + "]"
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1/subtitles" {
                let tracks = [
                    macDetailTrackJSON(
                        id: "downloaded-ar",
                        source: "downloaded",
                        language: "ar",
                        title: "العربية"
                    ),
                    macDetailTrackJSON(
                        id: "embedded-en",
                        source: "embedded",
                        language: "en",
                        title: "English",
                        format: "hdmv_pgs_subtitle",
                        servable: false,
                        forced: true,
                        hearingImpaired: true
                    ),
                ].joined(separator: ",")
                return .init(json: "[\(tracks)]")
            }
            if method == "GET", path == "/api/v1/items/m1/subtitles/search" {
                return .init(json: candidateJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacSubtitleManagementSheet(
                    itemId: "m1",
                    itemTitle: "الوصول",
                    itemFps: 23.976,
                    session: session
                )
                .environment(\.dynamicTypeSize, .accessibility3),
                sessionStore: sessionStore,
                locale: .ar
            ),
            size: CGSize(width: 760, height: 1400)
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.ar)
        let deleteLabel = strings.removeTrack("العربية")

        try await macHostedAXWait("Arabic subtitle sheet loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.subtitles.available)
                && snapshot.contains(strings.subtitles.heading)
                && snapshot.contains(strings.subtitles.findOnline)
                && snapshot.contains(strings.subtitles.creditPrefix)
                && snapshot.contains(strings.subtitles.creditLinkLabel)
                && snapshot.contains("العربية")
                && snapshot.contains("English")
                && snapshot.contains(strings.subtitles.forced)
                && snapshot.contains(strings.subtitles.sdH)
                && snapshot.contains(strings.subtitles.notSupported)
                && snapshot.contains(deleteLabel)
        }
        try await host.settle()
        let deleteFrame = try #require(host.frame(label: deleteLabel))
        #expect(deleteFrame.width >= 44)
        #expect(deleteFrame.height >= 44)

        #expect(host.press(label: strings.subtitles.findOnline))
        let previewLabel = "\(strings.subtitles.preview), فيلم.العربية"
        let downloadLabel = "\(strings.subtitles.download), فيلم.العربية"
        try await macHostedAXWait("Arabic candidate actions laid out") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("فيلم.العربية")
                && host.frame(label: previewLabel) != nil
                && host.frame(label: downloadLabel) != nil
        }
        try await host.settle()
        let previewFrame = try #require(host.frame(label: previewLabel))
        let downloadFrame = try #require(host.frame(label: downloadLabel))
        let window = try #require(host.windowFrame())
        #expect(previewFrame.height >= 44)
        #expect(downloadFrame.height >= 44)
        #expect(downloadFrame.minY >= previewFrame.maxY - 1)
        for frame in [previewFrame, downloadFrame] {
            #expect(frame.minX >= window.minX - 1)
            #expect(frame.maxX <= window.maxX + 1)
        }
    }
}

// MARK: - Related titles

@Suite("Mac detail related titles", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDetailRelatedTitlesTests {
    private let hostSize = CGSize(width: 1180, height: 1800)

    @Test("item related movies load authenticated art, filter inapplicable kinds and navigate")
    func itemRelatedMovies() async throws {
        let log = MacDetailRequestLog()
        let strings = AppStrings.forLocale(.en)
        let locale = AppLocale.en.foundationLocale
        let relatedPage = macDetailBrowsePageJSON(entries: [
            macDetailMovieEntryJSON(
                id: "m2",
                title: "Arrival Two",
                year: 2022,
                posterUrl: "/poster-m2.jpg"
            ),
            macDetailMovieEntryJSON(
                id: "m1",
                title: "Arrival",
                year: 2021,
                posterUrl: "/poster-m1.jpg"
            ),
            macDetailShowEntryJSON(
                id: "s9",
                title: "Not A Movie",
                year: 2020,
                posterUrl: "/poster-s9.jpg"
            ),
            macDetailMovieEntryJSON(
                id: "m3",
                title: "Arrival Three",
                year: 2023,
                posterUrl: "/missing-m3.jpg"
            ),
            #"{"kind":"music","item":{"id":"song-1","library_id":"music","title":"Song","album_id":"a1","favorited":false}}"#,
        ])
        let art = macDetailSyntheticPNG(width: 240, height: 360, seed: 4)
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailGenreMovieJSON(id: "m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(json: relatedPage)
            }
            if method == "GET", path == "/poster-m2.jpg" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "image/png"],
                    body: art
                )
            }
            if method == "GET", path == "/missing-m3.jpg" {
                return .init(status: 404, json: macDetailNotFoundJSON)
            }
            if method == "GET", path == "/api/v1/items/m2" {
                return .init(json: macDetailMovieJSON("m2", title: "Arrival Two"))
            }
            if method == "GET", path == "/api/v1/items/m2/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let loader = MacArtworkLoader(
            namespace: session.client.cacheNamespace,
            waitForRetry: { _ in }
        )
        let pathModel = MacDetailPathModel(path: [.item("m1")])
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacDetailTestRoutes(
                    session: session,
                    refreshRevision: 0,
                    pathModel: pathModel
                ),
                sessionStore: sessionStore,
                loader: loader
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        try await macHostedAXWait("item detail and related movies loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("Arrival")
                && snapshot.contains(strings.detail.related)
                && snapshot.contains("Arrival Two")
                && snapshot.contains("Arrival Three")
                && log.count(path: "/api/v1/browse", method: "POST") == 1
                && log.count(path: "/poster-m2.jpg") == 1
        }
        try await host.settle()
        let browseRequest = try #require(
            log.requests(path: "/api/v1/browse", method: "POST").first
        )
        #expect(browseRequest.header("Authorization") == "Bearer token-1")
        let browseBody = macDetailJSONObject(browseRequest)
        let scope = try #require(browseBody["scope"] as? [String: Any])
        #expect(scope["kind"] as? String == "genre")
        #expect(scope["id"] as? String == "g1")
        #expect(browseBody["limit"] as? Int == 24)
        let posterRequest = try #require(log.requests(path: "/poster-m2.jpg").first)
        #expect(posterRequest.header("Authorization") == "Bearer token-1")
        let posterKey = MacArtworkKey(
            namespace: session.client.cacheNamespace,
            path: "/poster-m2.jpg",
            rendition: .card
        )
        try await macHostedAXWait("authenticated related poster decoded") {
            loader.cachedImage(for: posterKey) != nil
        }
        let m2Label = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(
                id: "m2",
                kind: .movie,
                title: "Arrival Two",
                year: 2022,
                posterUrl: "/poster-m2.jpg"
            ),
            strings: strings,
            locale: locale
        ).accessibilityLabel
        let selfLabel = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(id: "m1", kind: .movie, title: "Arrival", year: 2021),
            strings: strings,
            locale: locale
        ).accessibilityLabel
        let showLabel = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(id: "s9", kind: .show, title: "Not A Movie", year: 2020),
            strings: strings,
            locale: locale
        ).accessibilityLabel
        #expect(host.frame(label: m2Label) != nil)
        #expect(host.frame(label: selfLabel) == nil)
        #expect(host.frame(label: showLabel) == nil)
        #expect(!host.accessibilitySnapshot().contains("Song"))
        #expect(log.requests(path: "/missing-m3.jpg").count == 1)
        let missingKey = MacArtworkKey(
            namespace: session.client.cacheNamespace,
            path: "/missing-m3.jpg",
            rendition: .card
        )
        #expect(loader.cachedImage(for: missingKey) == nil)

        #expect(host.press(label: m2Label))
        try await macHostedAXWait("related movie detail pushed") {
            pathModel.path == [.item("m1"), .item("m2")]
                && log.count(path: "/api/v1/items/m2") == 1
                && host.accessibilitySnapshot().contains("Arrival Two")
        }
        try await host.settle()
        pathModel.path.removeLast()
        try await macHostedAXWait("back returns to related item detail") {
            pathModel.path == [.item("m1")]
                && host.accessibilitySnapshot().contains(strings.detail.related)
        }
    }

    @Test("show and season detail load related shows and open the selected show")
    func showAndSeasonRelatedShows() async throws {
        let strings = AppStrings.forLocale(.en)
        let locale = AppLocale.en.foundationLocale
        let showsJSON = "[" + [
            macDetailShowSummaryJSON(
                id: "s1",
                title: "Harbor Lights",
                year: 2020,
                posterUrl: "/poster-s1.jpg"
            ),
            macDetailShowSummaryJSON(
                id: "s2",
                title: "Tide Harbor",
                year: 2021,
                posterUrl: "/poster-s2.jpg"
            ),
            macDetailShowSummaryJSON(
                id: "s3",
                title: "Third Show",
                year: 2019,
                posterUrl: nil
            ),
        ].joined(separator: ",") + "]"
        let art = macDetailSyntheticPNG(width: 240, height: 360, seed: 7)
        let tideLabel = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(
                id: "s2",
                kind: .show,
                title: "Tide Harbor",
                year: 2021,
                posterUrl: "/poster-s2.jpg"
            ),
            strings: strings,
            locale: locale
        ).accessibilityLabel
        let currentLabel = MacRelatedTitlesPresentation.cardData(
            for: RelatedTitle(
                id: "s1",
                kind: .show,
                title: "Harbor Lights",
                year: 2020,
                posterUrl: "/poster-s1.jpg"
            ),
            strings: strings,
            locale: locale
        ).accessibilityLabel

        let showLog = MacDetailRequestLog()
        let showStub = MacDetailStubSession { request in
            showLog.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/shows/s1" {
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            }
            if method == "GET", path == "/api/v1/shows/s2" {
                return .init(json: macDetailShowJSON(
                    "s2",
                    title: "Tide Harbor",
                    seasons: []
                ))
            }
            if method == "GET", path == "/api/v1/shows" {
                return .init(json: showsJSON)
            }
            if method == "GET", path == "/poster-s2.jpg" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "image/png"],
                    body: art
                )
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await showStub.invalidate() }
        let (showStore, showSession) = try macDetailSession(stub: showStub)
        let showLoader = MacArtworkLoader(
            namespace: showSession.client.cacheNamespace,
            waitForRetry: { _ in }
        )
        let showPath = MacDetailPathModel(path: [.show("s1")])
        let showHost = MacHostedAXHost(
            root: macDetailRoot(
                MacDetailTestRoutes(
                    session: showSession,
                    refreshRevision: 0,
                    pathModel: showPath
                ),
                sessionStore: showStore,
                loader: showLoader
            ),
            size: hostSize
        )
        defer { showHost.tearDown() }

        try await macHostedAXWait("show related titles loaded") {
            let snapshot = showHost.accessibilitySnapshot()
            return snapshot.contains("Harbor Lights")
                && snapshot.contains(strings.detail.related)
                && snapshot.contains("Tide Harbor")
                && snapshot.contains("Third Show")
                && showLog.count(path: "/api/v1/shows") == 1
                && showLog.count(path: "/poster-s2.jpg") == 1
        }
        try await showHost.settle()
        let listRequest = try #require(showLog.requests(path: "/api/v1/shows").first)
        #expect(listRequest.query["library_id"] == "shows")
        #expect(listRequest.query["limit"] == "21")
        #expect(listRequest.header("Authorization") == "Bearer token-1")
        let posterRequest = try #require(showLog.requests(path: "/poster-s2.jpg").first)
        #expect(posterRequest.header("Authorization") == "Bearer token-1")
        #expect(showHost.frame(label: tideLabel) != nil)
        #expect(showHost.frame(label: currentLabel) == nil)

        #expect(showHost.press(label: tideLabel))
        try await macHostedAXWait("related show detail pushed") {
            showPath.path == [.show("s1"), .show("s2")]
                && showLog.count(path: "/api/v1/shows/s2") == 1
                && showHost.accessibilitySnapshot().contains("Tide Harbor")
        }

        let seasonLog = MacDetailRequestLog()
        let seasonStub = MacDetailStubSession { request in
            seasonLog.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/seasons/sea1" {
                return .init(json: macDetailSeasonJSON(
                    "sea1",
                    showTitle: "Harbor Lights",
                    name: "Season One"
                ))
            }
            if method == "GET", path == "/api/v1/seasons/sea1/items" {
                return .init(json: macDetailEpisodesPageJSON(
                    offset: 0,
                    limit: 20,
                    total: 0,
                    episodes: []
                ))
            }
            if method == "GET", path == "/api/v1/shows/s1" {
                return .init(json: macDetailShowJSON(
                    "s1",
                    title: "Harbor Lights",
                    seasons: []
                ))
            }
            if method == "GET", path == "/api/v1/shows/s2" {
                return .init(json: macDetailShowJSON(
                    "s2",
                    title: "Tide Harbor",
                    seasons: []
                ))
            }
            if method == "GET", path == "/api/v1/shows" {
                return .init(json: showsJSON)
            }
            if method == "GET", path == "/poster-s2.jpg" {
                return .init(
                    status: 200,
                    headers: ["Content-Type": "image/png"],
                    body: art
                )
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await seasonStub.invalidate() }
        let (seasonStore, seasonSession) = try macDetailSession(stub: seasonStub)
        let seasonPath = MacDetailPathModel(path: [.season("sea1")])
        let seasonHost = MacHostedAXHost(
            root: macDetailRoot(
                MacDetailTestRoutes(
                    session: seasonSession,
                    refreshRevision: 0,
                    pathModel: seasonPath
                ),
                sessionStore: seasonStore
            ),
            size: hostSize
        )
        defer { seasonHost.tearDown() }

        try await macHostedAXWait("season related titles loaded") {
            let snapshot = seasonHost.accessibilitySnapshot()
            return snapshot.contains("Season One")
                && snapshot.contains(strings.detail.related)
                && snapshot.contains("Tide Harbor")
                && seasonLog.count(path: "/api/v1/shows/s1") == 1
                && seasonLog.count(path: "/api/v1/shows") == 1
        }
        try await seasonHost.settle()
        let seasonListRequest = try #require(seasonLog.requests(path: "/api/v1/shows").first)
        #expect(seasonListRequest.query["library_id"] == "shows")
        #expect(seasonListRequest.query["limit"] == "21")
        #expect(seasonHost.frame(label: tideLabel) != nil)

        #expect(seasonHost.press(label: tideLabel))
        try await macHostedAXWait("season related show detail pushed") {
            seasonPath.path == [.season("sea1"), .show("s2")]
                && seasonLog.count(path: "/api/v1/shows/s2") == 1
                && seasonHost.accessibilitySnapshot().contains("Tide Harbor")
        }
    }

    @Test("related titles keep failures retryable and hide empty or inapplicable rows")
    func relatedFailureRetryAndEmptyRows() async throws {
        let strings = AppStrings.forLocale(.en)
        let phase = MacDetailLocked(0)
        let log = MacDetailRequestLog()
        let relatedPage = macDetailBrowsePageJSON(entries: [
            macDetailMovieEntryJSON(
                id: "m2",
                title: "After Retry",
                year: 2022,
                posterUrl: nil
            ),
        ])
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailGenreMovieJSON(id: "m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                if phase.get() == 0 {
                    return .init(
                        status: 500,
                        json: #"{"code":"internal_error","message":"Related failed"}"#
                    )
                }
                return .init(json: relatedPage)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }

        try await macHostedAXWait("related failure shown inline") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.detail.related)
                && snapshot.contains("Related failed")
                && snapshot.contains(strings.common.tryAgain)
                && log.count(path: "/api/v1/browse", method: "POST") == 1
        }
        try await host.settle()
        phase.set(1)
        try await macHostedAXWait("related retry enabled") {
            host.press(label: strings.common.tryAgain)
        }
        try await macHostedAXWait("related titles recovered after retry") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("After Retry")
                && !snapshot.contains("Related failed")
                && !snapshot.contains(strings.common.tryAgain)
                && log.count(path: "/api/v1/browse", method: "POST") == 2
        }

        let emptyLog = MacDetailRequestLog()
        let emptyStub = MacDetailStubSession { request in
            emptyLog.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/e1" {
                return .init(json: macDetailMovieJSON("e1", title: "No Genre Film"))
            }
            if method == "GET", path == "/api/v1/items/e1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await emptyStub.invalidate() }
        let (emptyStore, emptySession) = try macDetailSession(stub: emptyStub)
        let noGenreHost = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "e1", session: emptySession, refreshRevision: 0),
                sessionStore: emptyStore
            ),
            size: hostSize
        )
        defer { noGenreHost.tearDown() }
        try await macHostedAXWait("item without genres loaded") {
            noGenreHost.accessibilitySnapshot().contains("No Genre Film")
        }
        try await noGenreHost.settle()
        #expect(!noGenreHost.accessibilitySnapshot().contains(strings.detail.related))
        #expect(emptyLog.requests(path: "/api/v1/browse", method: "POST").isEmpty)

        let emptyPageLog = MacDetailRequestLog()
        let emptyPageStub = MacDetailStubSession { request in
            emptyPageLog.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/e2" {
                return .init(json: macDetailGenreMovieJSON(id: "e2", title: "Empty Related Film"))
            }
            if method == "GET", path == "/api/v1/items/e2/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(json: macDetailEmptyBrowsePageJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await emptyPageStub.invalidate() }
        let (emptyPageStore, emptyPageSession) = try macDetailSession(stub: emptyPageStub)
        let emptyHost = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "e2", session: emptyPageSession, refreshRevision: 0),
                sessionStore: emptyPageStore
            ),
            size: hostSize
        )
        defer { emptyHost.tearDown() }
        try await macHostedAXWait("empty related page requested") {
            emptyHost.accessibilitySnapshot().contains("Empty Related Film")
                && emptyPageLog.count(path: "/api/v1/browse", method: "POST") == 1
        }
        try await emptyHost.settle()
        let emptySnapshot = emptyHost.accessibilitySnapshot()
        #expect(!emptySnapshot.contains(strings.detail.related))
        #expect(!emptySnapshot.contains(strings.common.tryAgain))
    }

    @Test("related 401 expires the current session and retired clients stay idle")
    func relatedSessionFence() async throws {
        let log = MacDetailRequestLog()
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: macDetailGenreMovieJSON(id: "m1", title: "Arrival"))
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(status: 401, json: macDetailUnauthorizedJSON)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0),
                sessionStore: sessionStore
            ),
            size: hostSize
        )
        defer { host.tearDown() }
        try await macHostedAXWait("related 401 expires current session") {
            sessionStore.currentSession == nil && sessionStore.notice != nil
        }
        #expect(log.count(path: "/api/v1/browse", method: "POST") == 1)

        let retiredLog = MacDetailRequestLog()
        let retiredStub = MacDetailStubSession { request in
            retiredLog.append(request)
            return .init(status: 401, json: macDetailUnauthorizedJSON)
        }
        defer { await retiredStub.invalidate() }
        let (retiredStore, retiredSession) = try macDetailSession(stub: retiredStub)
        retiredStore.handleUnauthorized(for: retiredSession.client)
        #expect(retiredStore.currentSession == nil)
        let retiredItem = MediaItem(
            id: "m1",
            libraryId: "movies",
            title: "Arrival",
            genres: [GenreSummary(id: "g1", name: "Drama")]
        )
        let retiredHost = MacHostedAXHost(
            root: macDetailRoot(
                MacRelatedTitlesSection(
                    source: .item(retiredItem),
                    client: retiredSession.client
                ),
                sessionStore: retiredStore
            ),
            size: CGSize(width: 800, height: 400)
        )
        defer { retiredHost.tearDown() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(retiredLog.requests.isEmpty)
    }

    @Test("Arabic related rail renders localized cards at accessibility sizes")
    func relatedArabicAccessibilityLayout() async throws {
        let log = MacDetailRequestLog()
        let itemJSON = #"{"id":"m1","library_id":"movies","title":"الوصول","year":2021,"favorited":false,"genres":[{"id":"g1","name":"Drama","key":"drama"}]}"#
        let relatedPage = macDetailBrowsePageJSON(entries: [
            macDetailMovieEntryJSON(
                id: "m2",
                title: "فيلم ذو صلة",
                year: 2022,
                posterUrl: nil
            ),
            macDetailMovieEntryJSON(
                id: "m3",
                title: "فيلم آخر",
                year: 2023,
                posterUrl: nil
            ),
        ])
        let stub = MacDetailStubSession { request in
            log.append(request)
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/items/m1" {
                return .init(json: itemJSON)
            }
            if method == "GET", path == "/api/v1/items/m1/technical-info" {
                return .init(json: macDetailTechnicalJSON)
            }
            if method == "POST", path == "/api/v1/browse" {
                return .init(json: relatedPage)
            }
            return .init(status: 404, json: macDetailNotFoundJSON)
        }
        defer { await stub.invalidate() }
        let (sessionStore, session) = try macDetailSession(stub: stub)
        let host = MacHostedAXHost(
            root: macDetailRoot(
                MacItemDetailView(itemId: "m1", session: session, refreshRevision: 0)
                    .environment(\.dynamicTypeSize, .accessibility3),
                sessionStore: sessionStore,
                locale: .ar
            ),
            size: hostSize
        )
        defer { host.tearDown() }
        let strings = AppStrings.forLocale(.ar)

        try await macHostedAXWait("Arabic related rail loaded") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains("الوصول")
                && snapshot.contains(strings.detail.related)
                && snapshot.contains("فيلم ذو صلة")
                && snapshot.contains("فيلم آخر")
        }
        try await host.settle()
        let cardFrame = try #require(host.frame(containing: "فيلم ذو صلة"))
        let window = try #require(host.windowFrame())
        #expect(cardFrame.height >= 44)
        #expect(cardFrame.width >= 44)
        #expect(cardFrame.minX >= window.minX - 1)
        #expect(cardFrame.maxX <= window.maxX + 1)
        #expect(log.count(path: "/api/v1/browse", method: "POST") == 1)
    }
}

// MARK: - Detail hero geometry

private struct MacDetailActionProbe: View {
    let locale: AppLocale
    let width: CGFloat
    var typeSize: DynamicTypeSize = .large
    var showsPlay = true
    var showsDownload = true
    var showsAddToCollection = true
    var showsTogether = true

    var body: some View {
        MacItemDetailActionButtons(
            item: MediaItem(id: "m1", libraryId: "movies", title: "Arrival"),
            isFavorite: false,
            isUpdatingFavorite: false,
            showsPlay: showsPlay,
            showsDownload: showsDownload,
            showsAddToCollection: showsAddToCollection,
            onPlay: {},
            onFavorite: {},
            onDownload: {},
            onAddToCollection: {},
            showsTogether: showsTogether,
            existingPartySeatCount: nil,
            isActingOnParty: false,
            onTogether: {}
        )
        .frame(maxWidth: min(width, 720), alignment: .leading)
        .frame(width: width, alignment: .leading)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .environment(\.dynamicTypeSize, typeSize)
        .marinerThemeContext(.marinerDark)
        .background(MarinerPalette.background)
    }
}

private struct MacDetailFlowProbe: View {
    let locale: AppLocale
    let width: CGFloat
    let titles: [String]

    var body: some View {
        MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
            ForEach(titles, id: \.self) { title in
                MacBrowseChoiceChip(title: title, selected: false, action: {})
            }
        }
        .frame(width: width, alignment: .leading)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .marinerThemeContext(.marinerDark)
        .frame(width: width, alignment: .leading)
        .background(MarinerPalette.background)
    }
}

@Suite("Mac detail hero geometry", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacDetailHeroGeometryTests {
    private func actionLabels(_ strings: AppStrings) -> [String] {
        [
            strings.playNamed("Arrival"),
            strings.common.addFavorite,
            strings.downloadNamed("Arrival"),
            strings.addToCollectionNamed("Arrival"),
            strings.party.start,
        ]
    }

    private func waitForFrames<Content: View>(
        _ host: MacHostedAXHost<Content>,
        labels: [String]
    ) async throws {
        try await macHostedAXWait("action frames laid out") {
            labels.allSatisfy { host.frame(label: $0) != nil }
        }
        try await host.settle()
    }

    private func assertNoOverlaps(_ frames: [CGRect], _ context: String) {
        for index in frames.indices {
            for other in frames.indices where other > index {
                #expect(!frames[index].intersects(frames[other]), "\(context)")
            }
        }
    }

    @Test("Arabic item actions flow right-to-left with Play rightmost; English places Play leftmost")
    func actionOrderByDirection() async throws {
        for locale in [AppLocale.ar, .en] {
            let strings = AppStrings.forLocale(locale)
            let labels = actionLabels(strings)
            let active = Array(labels.prefix(3))
            let host = MacHostedAXHost(
                root: MacDetailActionProbe(
                    locale: locale,
                    width: 700,
                    showsAddToCollection: false,
                    showsTogether: false
                ),
                size: CGSize(width: 700, height: 400)
            )
            defer { host.tearDown() }
            try await waitForFrames(host, labels: active)
            let frames = try active.map { label in try #require(host.frame(label: label)) }
            let window = try #require(host.windowFrame())
            for frame in frames {
                #expect(frame.height >= 44, "\(locale.rawValue)")
                #expect(frame.minX >= window.minX - 1, "\(locale.rawValue)")
                #expect(frame.maxX <= window.maxX + 1, "\(locale.rawValue)")
            }
            assertNoOverlaps(frames, locale.rawValue)
            #expect(abs(frames[0].minY - frames[1].minY) <= 2, "\(locale.rawValue)")
            #expect(abs(frames[1].minY - frames[2].minY) <= 2, "\(locale.rawValue)")
            if locale == .ar {
                #expect(frames[0].maxX > frames[1].maxX)
                #expect(frames[1].maxX > frames[2].maxX)
                #expect(window.maxX - frames[0].maxX <= 2)
            } else {
                #expect(frames[0].minX < frames[1].minX)
                #expect(frames[1].minX < frames[2].minX)
                #expect(frames[0].minX - window.minX <= 2)
            }
        }
    }

    @Test("wrapping chips keep RTL order and spacing for browse and people callers")
    func flowLayoutMirrorsAndSpacesChips() async throws {
        let titles = ["Alpha", "Beta", "Gamma"]
        for locale in [AppLocale.ar, .en] {
            let host = MacHostedAXHost(
                root: MacDetailFlowProbe(locale: locale, width: 520, titles: titles),
                size: CGSize(width: 520, height: 300)
            )
            defer { host.tearDown() }
            try await waitForFrames(host, labels: titles)
            let frames = try titles.map { title in try #require(host.frame(label: title)) }
            #expect(abs(frames[0].minY - frames[1].minY) <= 2, "\(locale.rawValue)")
            #expect(abs(frames[1].minY - frames[2].minY) <= 2, "\(locale.rawValue)")
            if locale == .ar {
                #expect(frames[0].maxX > frames[1].maxX)
                #expect(frames[1].maxX > frames[2].maxX)
                #expect(abs((frames[0].minX - frames[1].maxX) - MarinerSpacing.sm) <= 1)
                #expect(abs((frames[1].minX - frames[2].maxX) - MarinerSpacing.sm) <= 1)
            } else {
                #expect(frames[0].minX < frames[1].minX)
                #expect(frames[1].minX < frames[2].minX)
                #expect(abs((frames[1].minX - frames[0].maxX) - MarinerSpacing.sm) <= 1)
                #expect(abs((frames[2].minX - frames[1].maxX) - MarinerSpacing.sm) <= 1)
            }
        }
    }

    @Test("item actions wrap inside narrow and accessibility widths with wrapping labels")
    func actionWrapping() async throws {
        let english = AppStrings.forLocale(.en)
        let englishLabels = actionLabels(english)
        let addLabel = englishLabels[3]

        let wideHost = MacHostedAXHost(
            root: MacDetailActionProbe(
                locale: .en,
                width: 700,
                showsPlay: false,
                showsDownload: false,
                showsTogether: false
            ),
            size: CGSize(width: 700, height: 200)
        )
        defer { wideHost.tearDown() }
        try await waitForFrames(wideHost, labels: [addLabel])
        let wideAdd = try #require(wideHost.frame(label: addLabel))
        #expect(wideAdd.height >= 44)

        let narrowHost = MacHostedAXHost(
            root: MacDetailActionProbe(locale: .en, width: 130),
            size: CGSize(width: 130, height: 700)
        )
        defer { narrowHost.tearDown() }
        try await waitForFrames(narrowHost, labels: englishLabels)
        let narrowFrames = try englishLabels.map { label in
            try #require(narrowHost.frame(label: label))
        }
        let narrowWindow = try #require(narrowHost.windowFrame())
        #expect(Set(narrowFrames.map { Int($0.minY.rounded()) }).count >= 2)
        assertNoOverlaps(narrowFrames, "English narrow")
        for frame in narrowFrames {
            #expect(frame.height >= 44)
            #expect(frame.minX >= narrowWindow.minX - 1)
            #expect(frame.maxX <= narrowWindow.maxX + 1)
        }
        #expect(narrowFrames[3].height > wideAdd.height + 2, "wide=\(wideAdd) narrow=\(narrowFrames[3]) all=\(narrowFrames)")
        for row in Dictionary(grouping: narrowFrames.indices, by: { Int(narrowFrames[$0].minY.rounded()) }).values {
            let sorted = row.sorted()
            for pair in zip(sorted, sorted.dropFirst()) {
                #expect(narrowFrames[pair.0].maxX <= narrowFrames[pair.1].minX + 1)
            }
        }

        let arabic = AppStrings.forLocale(.ar)
        let arabicLabels = actionLabels(arabic)
        let accessibleHost = MacHostedAXHost(
            root: MacDetailActionProbe(
                locale: .ar,
                width: 120,
                typeSize: .accessibility3
            ),
            size: CGSize(width: 120, height: 1200)
        )
        defer { accessibleHost.tearDown() }
        try await waitForFrames(accessibleHost, labels: arabicLabels)
        let accessibleFrames = try arabicLabels.map { label in
            try #require(accessibleHost.frame(label: label))
        }
        let accessibleWindow = try #require(accessibleHost.windowFrame())
        #expect(Set(accessibleFrames.map { Int($0.minY.rounded()) }).count >= 2)
        assertNoOverlaps(accessibleFrames, "Arabic accessibility")
        for frame in accessibleFrames {
            #expect(frame.height >= 44)
            #expect(frame.minX >= accessibleWindow.minX - 1)
            #expect(frame.maxX <= accessibleWindow.maxX + 1)
        }
        let topY = try #require(accessibleFrames.map(\.minY).min())
        let topRow = accessibleFrames.indices.filter {
            abs(accessibleFrames[$0].minY - topY) <= 2
        }
        #expect(topRow.contains(0))
        #expect(topRow.allSatisfy {
            accessibleFrames[0].maxX >= accessibleFrames[$0].maxX - 2
        })
        for row in Dictionary(grouping: accessibleFrames.indices, by: {
            Int(accessibleFrames[$0].minY.rounded())
        }).values {
            let sorted = row.sorted()
            for pair in zip(sorted, sorted.dropFirst()) {
                #expect(accessibleFrames[pair.0].minX >= accessibleFrames[pair.1].maxX - 1)
            }
        }
        #expect(accessibleFrames.contains { $0.height > wideAdd.height + 2 }, "accessible=\(accessibleFrames)")
    }
}
