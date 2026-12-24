import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MarinerKit
import Observation
import SwiftUI
import Testing
@testable import MarinerMac

private struct MacBrowseAccentEdgeProfile {
    let leftRows: Int
    let rightRows: Int
}

private func macBrowseAccentEdgeProfile(_ image: CGImage) throws -> MacBrowseAccentEdgeProfile {
    let width = image.width
    let height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let context = try #require(CGContext(
        data: &data,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    func isAccent(_ x: Int, _ y: Int) -> Bool {
        let offset = (y * width + x) * 4
        let red = Int(data[offset])
        let green = Int(data[offset + 1])
        let blue = Int(data[offset + 2])
        return green > 140 && blue > 120 && red < 80
    }
    var minX = width
    var maxX = 0
    var minY = height
    var maxY = 0
    for y in 0..<height {
        for x in 0..<width where isAccent(x, y) {
            minX = min(minX, x)
            maxX = max(maxX, x)
            minY = min(minY, y)
            maxY = max(maxY, y)
        }
    }
    guard minX <= maxX, minY <= maxY else {
        return MacBrowseAccentEdgeProfile(leftRows: 0, rightRows: 0)
    }
    var leftRows = 0
    var rightRows = 0
    for y in minY...maxY {
        if isAccent(minX, y) { leftRows += 1 }
        if isAccent(maxX, y) { rightRows += 1 }
    }
    return MacBrowseAccentEdgeProfile(leftRows: leftRows, rightRows: rightRows)
}

@Suite("Mac browse rendering smoke", .serialized)
@MainActor
struct MacBrowseRenderingTests {
    @Test("Down past the last result loads without losing focus, and retry returns to the row")
    func keyboardPaging() async throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "http://mariner.test:7797")))
        let rows = sampleRows()
        let first = rows[0].data.accessibilityLabel
        let second = rows[1].data.accessibilityLabel
        let retry = AppStrings.english.common.loadMore
        let model = KeyboardPageFixture()
        let root = KeyboardPageView(model: model, rows: rows, client: client)
            .marinerThemeContext(.marinerDark)
            .environment(\.locale, Locale(identifier: "en"))
        let host = MacPartyHost(root: root, size: CGSize(width: 720, height: 440), acceptsKeyboard: true)
        defer { host.tearDown() }
        try await host.settle()
        #expect(model.requests == 0)
        // A rearmed boundary (for example after transport cancellation)
        // below the viewport must wait for scrolling or a forward key.
        model.footer = .automatic(UUID(), isLoading: false)
        try await host.settle()
        #expect(model.requests == 0)
        try #require(host.focus(label: first))
        try await macPartyWait("first browse row focused") { host.isFocused(label: first) }
        try await host.settle()
        #expect(model.requests == 0)
        try host.sendKey("\u{F701}", code: 125)
        try await macPartyWait("failed page retains the focused row") {
            model.requests == 1 && host.isFocused(label: first) && host.accessibilitySnapshot().contains(retry)
        }
        try host.sendKey("\u{F701}", code: 125)
        try await macPartyWait("down reaches retry") {
            host.isFocused(label: retry) && !host.isFocused(label: first)
        }
        try host.sendKey(" ", code: 49)
        try await macPartyWait("successful retry restores focus") {
            model.requests == 2 && host.isFocused(label: first) && !host.accessibilitySnapshot().contains(retry)
        }
        try host.sendKey("\u{F701}", code: 125)
        try await macPartyWait("next row is keyboard reachable") {
            host.isFocused(label: second) && !host.isFocused(label: first)
        }
    }

    private struct KeyboardPageView: View {
        let model: KeyboardPageFixture
        let rows: [MacBrowseRowModel]
        let client: MarinerClient

        var body: some View {
            ScrollView {
                VStack(spacing: 16) {
                    Color.clear.frame(height: 340)
                    MacBrowseResultsView(
                        items: Array(rows.prefix(model.count)),
                        isListView: true,
                        client: client,
                        onOpen: { _ in },
                        pagination: .init(state: model.footer, load: model.request)
                    )
                }
            }
            .macBrowseKeyboardScrolling()
        }
    }

    @Observable
    @MainActor
    fileprivate final class KeyboardPageFixture {
        var requests = 0
        var count = 1
        var footer = PageFooter.automatic(UUID(), isLoading: false)

        func request() {
            requests += 1
            if requests == 1 {
                footer = .failed(AppStrings.english.errors.requestRejected)
            } else {
                count = 2
                footer = .hidden
            }
        }
    }

    private func sampleRows() -> [MacBrowseRowModel] {
        [
            MacBrowseRowModel(
                id: "film-1",
                data: MacLibraryPosterData(
                    id: "film-1",
                    title: "Arrival",
                    subtitle: "2016",
                    artPath: nil,
                    aspect: 2.0 / 3.0,
                    progress: 0.4
                ),
                target: .item("film-1")
            ),
            MacBrowseRowModel(
                id: "show-1",
                data: MacLibraryPosterData(
                    id: "show-1",
                    title: "Harbor Lights",
                    subtitle: "TV · 2020 · 8 episodes",
                    artPath: nil,
                    aspect: 2.0 / 3.0,
                    progress: nil
                ),
                target: .show("show-1")
            ),
        ]
    }

    private func sampleDraft() throws -> MacBrowseFilterDraft {
        var draft = MacBrowseFilterDraft()
        let root = draft.root.id
        let genreCandidate = draft.addClause(toGroup: root, field: .genre)
        let genre = try #require(genreCandidate)
        draft.updateClause(id: genre) { $0.list = ["g1"] }
        let nestedCandidate = draft.addGroup(toGroup: root)
        let nested = try #require(nestedCandidate)
        draft.setConjunction(groupID: nested, conjunction: .or)
        let title = try #require(draft.group(id: nested)?.children.first?.id)
        draft.updateClause(id: title) { $0.text = "Harbor" }
        let yearCandidate = draft.addClause(toGroup: nested, field: .year)
        let year = try #require(yearCandidate)
        draft.updateClause(id: year) { $0.text = "2020" }
        return draft
    }

    @Test("grid and list results render in LTR, Arabic RTL and accessibility sizes")
    func resultsRendering() throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "http://mariner.test:7797")))
        let rows = sampleRows()

        func render(
            isList: Bool,
            locale: AppLocale,
            size: DynamicTypeSize
        ) throws -> CGImage {
            let view = MacBrowseResultsView(
                items: rows,
                isListView: isList,
                client: client,
                onOpen: { _ in }
            )
            .environment(\.locale, Locale(identifier: locale.rawValue))
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, size)
            .marinerThemeContext(.marinerDark)
            .frame(width: 520)
            .background(MarinerPalette.background)
            return try macTestRenderImage(view)
        }

        let grid = try render(isList: false, locale: .en, size: .large)
        let gridRTL = try render(isList: false, locale: .ar, size: .large)
        let gridAccessible = try render(isList: false, locale: .en, size: .accessibility3)
        let list = try render(isList: true, locale: .en, size: .large)
        let listRTL = try render(isList: true, locale: .ar, size: .large)

        #expect(grid.width == 520)
        #expect(gridRTL.width == 520)
        #expect(gridAccessible.width == 520)
        #expect(list.width == 520)
        #expect(listRTL.width == 520)
        #expect(grid.height > 120)
        #expect(gridAccessible.height >= grid.height)
        #expect(list.height > 80)
        #expect(listRTL.height >= list.height)
    }

    @Test("active chips and recursive filter sheet render in RTL and accessibility sizes")
    func controlsRendering() throws {
        let client = MarinerClient(baseURL: try #require(URL(string: "http://mariner.test:7797")))
        let draft = try sampleDraft()

        func renderChips(locale: AppLocale, size: DynamicTypeSize) throws -> CGImage {
            let view = MacBrowseActiveFilterChips(
                draft: draft,
                lookups: SmartPlaylistLookupNames(genreNames: ["g1": "Drama"]),
                onRemove: { _ in },
                onClear: {}
            )
            .environment(\.locale, Locale(identifier: locale.rawValue))
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, size)
            .marinerThemeContext(.marinerDark)
            .frame(width: 480, alignment: .leading)
            .background(MarinerPalette.background)
            return try macTestRenderImage(view)
        }

        let chips = try renderChips(locale: .en, size: .large)
        let chipsRTL = try renderChips(locale: .ar, size: .large)
        let chipsAccessible = try renderChips(locale: .en, size: .accessibility3)
        #expect(chips.width == 480)
        #expect(chipsRTL.width == 480)
        #expect(chips.height >= 40)
        #expect(chipsAccessible.height >= chips.height)

        let sheet = MacBrowseFilterSheet(
            draft: draft,
            client: client,
            libraries: [MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 2)],
            onApply: { _ in }
        )
        .environment(\.locale, Locale(identifier: "ar"))
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.dynamicTypeSize, .accessibility2)
        .marinerThemeContext(.marinerDark)
        .frame(width: 820, height: 700)
        let sheetImage = try macTestRenderImage(sheet)
        #expect(sheetImage.width == 820)
        #expect(sheetImage.height == 700)
    }

    @Test("pinned filter sheet validates the composed base filter, shows the localized error and retains the draft")
    func filterSheetComposedValidation() async throws {
        let base = LibrarySection.movie.filterNode
        var draft = MacBrowseFilterDraft()
        let titleCandidate = draft.addClause(toGroup: draft.root.id, field: .title)
        let titleID = try #require(titleCandidate)
        draft.updateClause(id: titleID) { $0.text = "Draft remains" }
        var parent = draft.root.id
        for _ in 0..<SmartPlaylistDraft.maximumGroupDepth {
            let nextCandidate = draft.addGroup(toGroup: parent)
            parent = try #require(nextCandidate)
        }
        for row in draft.displayRows() {
            guard case let .clause(clause, _, _) = row.kind, clause.text.isEmpty else { continue }
            draft.updateClause(id: clause.id) { $0.text = "Nested value" }
        }
        #expect(draft.validationIssue() == nil)
        #expect(draft.validationIssue(including: base) == .groupTooDeep)

        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797"))
        )
        let strings = AppStrings.forLocale(.en)
        let sheet = MacBrowseFilterSheet(
            draft: draft,
            section: .movie,
            baseFilter: base,
            client: client,
            onApply: { _ in
                Issue.record("Invalid composed filter must not apply")
            }
        )
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.dynamicTypeSize, .large)
        .marinerThemeContext(.marinerDark)
        .frame(width: 900, height: 800)
        let host = MacPartyHost(
            root: sheet,
            size: CGSize(width: 900, height: 800)
        )
        defer { host.tearDown() }

        try await macPartyWait("composed filter validation banner and retained draft") {
            let snapshot = host.accessibilitySnapshot()
            return snapshot.contains(strings.browse.validationGeneric)
                && snapshot.contains("Draft remains")
        }
        try await host.settle()
        #expect(host.isEnabled(label: strings.browse.apply) == false)
        #expect(host.accessibilitySnapshot().contains("Draft remains"))
    }

    @Test("shared filter and sort controls stay labeled, 44pt and mirrored in both directions")
    func filterSortControlGeometry() async throws {
        for locale in [AppLocale.en, .ar] {
            let strings = AppStrings.forLocale(locale)
            let store = BrowseStore(scope: .genre(id: "g1"), sort: .titleAsc)
            let state = MacBrowseFilterSortState(defaultSort: .titleAsc)
            let content = HStack(spacing: MarinerSpacing.sm) {
                MacBrowseFilterSortToolbarButtons(state: state, store: store)
            }
            .environment(\.locale, locale.foundationLocale)
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, .large)
            .marinerThemeContext(.marinerDark)
            .frame(width: 220, height: 100)
            .background(MarinerPalette.background)
            let host = MacHostedAXHost(
                root: AnyView(content),
                size: CGSize(width: 220, height: 100)
            )
            defer { host.tearDown() }
            try await macHostedAXWait("filter and sort controls \(locale.rawValue)") {
                host.frame(label: strings.browse.filters) != nil
                    && host.frame(label: strings.browse.sortTitles) != nil
            }
            try await host.settle()
            let window = try #require(host.windowFrame())
            let filter = try #require(host.frame(label: strings.browse.filters))
            let sort = try #require(host.frame(label: strings.browse.sortTitles))
            #expect(filter.width >= 44 && filter.height >= 44)
            #expect(sort.width >= 44 && sort.height >= 44)
            #expect(filter.minX >= window.minX - 1 && filter.maxX <= window.maxX + 1)
            #expect(sort.minX >= window.minX - 1 && sort.maxX <= window.maxX + 1)
            #expect(!filter.intersects(sort))
            if locale == .en {
                #expect(filter.midX < sort.midX)
            } else {
                #expect(filter.midX > sort.midX)
            }
        }
    }

    @Test("filter sheet fits a 760pt Easy Reading host in both directions")
    func filterSheetEasyReadingGeometry() async throws {
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797"))
        )
        let draft = try sampleDraft()
        let sheetSize = CGSize(width: 760, height: 620)
        for locale in [AppLocale.en, .ar] {
            let strings = AppStrings.forLocale(locale)
            let root = MacBrowseFilterSheet(
                draft: draft,
                client: client,
                libraries: [MediaLibrary(id: "films", name: "Films", type: "movie", itemCount: 2)],
                onApply: { _ in }
            )
            .environment(\.locale, locale.foundationLocale)
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, .large)
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: true))
            .marinerThemeContext(.marinerDark)
            .frame(width: sheetSize.width, height: sheetSize.height)
            .background(MarinerPalette.background)
            let host = MacHostedAXHost(root: AnyView(root), size: sheetSize)
            defer { host.tearDown() }
            let labels = [
                strings.browse.apply,
                strings.browse.clearAll,
                strings.collections.cancel,
                strings.common.close,
            ]
            try await macHostedAXWait("filter sheet controls \(locale.rawValue)") {
                labels.allSatisfy { host.frame(label: $0) != nil }
            }
            try await host.settle()
            let window = try #require(host.windowFrame())
            #expect(abs(window.width - sheetSize.width) <= 1)
            #expect(abs(window.height - sheetSize.height) <= 1)
            for label in labels {
                let frame = try #require(host.frame(label: label))
                #expect(frame.width >= 44, "\(locale.rawValue) \(label) \(frame)")
                #expect(frame.height >= 44, "\(locale.rawValue) \(label) \(frame)")
                #expect(
                    frame.minX >= window.minX - 1 && frame.maxX <= window.maxX + 1,
                    "\(locale.rawValue) \(label) \(frame) window \(window)"
                )
                #expect(
                    frame.minY >= window.minY - 1 && frame.maxY <= window.maxY + 1,
                    "\(locale.rawValue) \(label) \(frame) window \(window)"
                )
            }
        }
    }

    @Test("selected pill edges stay smooth without stroke protrusions")
    func pillEdgeProtrusions() throws {
        let pill = MacPillChoiceChip(title: "People", selected: true, action: {})
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.dynamicTypeSize, .large)
            .marinerThemeContext(.marinerDark)
            .padding(20)
            .background(MarinerPalette.background)
        let image = try macTestRenderImage(pill)
        let profile = try macBrowseAccentEdgeProfile(image)
        #expect(profile.leftRows > 0 && profile.rightRows > 0)
        #expect(profile.leftRows <= 16, "\(profile)")
        #expect(profile.rightRows <= 16, "\(profile)")
    }
}

// MARK: - Hosted artwork lifecycle regressions

private final class MacBrowseArtworkProbe: @unchecked Sendable {
    private struct WeakImage {
        weak var value: CGImage?
    }

    private let lock = NSLock()
    private var decoded = 0
    private var active = 0
    private var renditions: Set<MacArtworkRendition> = []
    private var maximumDimension = 0
    private var images: [WeakImage] = []

    func enter() {
        lock.withLock { active += 1 }
    }

    func leave(result: MacDecodedArtwork?, rendition: MacArtworkRendition) {
        lock.withLock {
            active -= 1
            decoded += 1
            renditions.insert(rendition)
            if let result {
                maximumDimension = max(
                    maximumDimension,
                    max(result.image.width, result.image.height)
                )
                images.append(WeakImage(value: result.image))
            }
        }
    }

    var decodeCount: Int { lock.withLock { decoded } }
    var activeCount: Int { lock.withLock { active } }
    var decodedRenditions: Set<MacArtworkRendition> { lock.withLock { renditions } }
    var maximumDecodedDimension: Int { lock.withLock { maximumDimension } }
    var liveImageCount: Int { lock.withLock { images.filter { $0.value != nil }.count } }
}

private struct MacBrowseProbeDecoder: MacArtworkDecoding {
    let probe: MacBrowseArtworkProbe
    let inner: MacArtworkDecoder

    func decode(_ data: Data, rendition: MacArtworkRendition) async -> MacDecodedArtwork? {
        probe.enter()
        let result = await inner.decode(data, rendition: rendition)
        probe.leave(result: result, rendition: rendition)
        return result
    }
}

private func macBrowseTestArtworkData() throws -> Data {
    let width = 1200
    let height = 1800
    let context = try #require(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(red: 0.87, green: 0.12, blue: 0.62, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(red: 0.98, green: 0.85, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 120, height: height))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
        data,
        "public.png" as CFString,
        1,
        nil
    ))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

private func macBrowseMakeRows(
    _ count: Int,
    prefix: String
) -> [MacBrowseRowModel] {
    (0..<count).map { index in
        MacBrowseRowModel(
            id: "\(prefix)\(index)",
            data: MacLibraryPosterData(
                id: "\(prefix)\(index)",
                title: "Browse Title \(index)",
                subtitle: "2020",
                artPath: "/api/v1/items/\(prefix)\(index)/images/poster",
                aspect: 2.0 / 3.0,
                progress: nil
            ),
            target: .item("\(prefix)\(index)")
        )
    }
}

@MainActor
private func macBrowseWaitIdle(
    loader: MacArtworkLoader,
    probe: MacBrowseArtworkProbe,
    timeout: Duration = .seconds(6)
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    var quietSamples = 0
    while clock.now < deadline {
        if loader.activeLoadCount == 0, loader.queuedLoadCount == 0, probe.activeCount == 0 {
            quietSamples += 1
            if quietSamples >= 3 { return }
        } else {
            quietSamples = 0
        }
        try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("Artwork loads did not settle within \(timeout)")
}

@MainActor
private func macBrowseWaitForArtwork<Content: View>(
    _ host: MacPartyHost<Content>,
    timeout: Duration = .seconds(3)
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if let bitmap = try? host.bitmap(),
           (try? macBrowseBitmapContainsMagenta(bitmap)) == true {
            return
        }
        try await Task.sleep(for: .milliseconds(25))
    }
    Issue.record("Artwork did not render within \(timeout)")
}

private func macBrowseBitmapContainsMagenta(_ bitmap: MacPartyBitmap) throws -> Bool {
    let representation = try #require(NSBitmapImageRep(data: bitmap.png))
    let stepX = max(1, representation.pixelsWide / 80)
    let stepY = max(1, representation.pixelsHigh / 80)
    var matches = 0
    for y in stride(from: 0, to: representation.pixelsHigh, by: stepY) {
        for x in stride(from: 0, to: representation.pixelsWide, by: stepX) {
            guard let color = representation.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                continue
            }
            if color.redComponent > 0.6,
               color.blueComponent > 0.45,
               color.greenComponent < 0.55,
               color.redComponent > color.greenComponent + 0.15 {
                matches += 1
            }
        }
    }
    return matches > 10
}

@MainActor
private func macBrowseStubSession(
    imageData: Data
) throws -> (MacPartyStubSession, SessionStore.Session) {
    let stub = MacPartyStubSession { request in
        let path = request.url?.path ?? ""
        if path.hasPrefix("/api/v1/items/") {
            return .init(headers: ["Content-Type": "image/png"], body: imageData)
        }
        return .init(status: 404, json: #"{"code":"not_found","message":"missing"}"#)
    }
    let (_, session) = try macPartyMakeSession(stub: stub)
    return (stub, session)
}

extension MacBrowseRenderingTests {
    @Test("browse list rows decode thumbnail renditions instead of full cards")
    func listRowsUseThumbnailRendition() async throws {
        let imageData = try macBrowseTestArtworkData()
        let (stub, session) = try macBrowseStubSession(imageData: imageData)
        defer { await stub.invalidate() }
        let rows = macBrowseMakeRows(3, prefix: "list-")
        let probe = MacBrowseArtworkProbe()
        let loader = MacArtworkLoader(
            namespace: session.client.cacheNamespace,
            decoder: MacBrowseProbeDecoder(
                probe: probe,
                inner: MacArtworkDecoder(
                    maxSourcePixels: MacArtworkLoader.defaultMaxDecodedPixels
                )
            ),
            waitForRetry: { _ in }
        )
        let root = ScrollView {
            MacBrowseResultsView(
                items: rows,
                isListView: true,
                client: session.client,
                onOpen: { _ in }
            )
            .padding(20)
        }
        .environment(\.macArtworkLoader, loader)
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.dynamicTypeSize, .large)
        .environment(\.marinerLayout, MarinerThemeLayout())
        .marinerThemeContext(.marinerDark)
        .background(MarinerPalette.background)
        .frame(width: 900, height: 500)
        let host = MacPartyHost(root: root, size: CGSize(width: 900, height: 500))
        defer { host.tearDown() }

        try await macPartyWait("browse list artwork decoded", timeout: .seconds(6)) {
            probe.decodeCount >= rows.count
        }
        try await host.settle()
        try await macBrowseWaitIdle(loader: loader, probe: probe)
        #expect(probe.decodeCount >= rows.count)
        #expect(probe.decodedRenditions == [.thumbnail])
        #expect(probe.maximumDecodedDimension == MacArtworkRendition.thumbnail.maxPixel)
    }

    @Test("browse grid releases offscreen artwork and renders visible cells after scrolling")
    func gridReleasesOffscreenArtwork() async throws {
        let imageData = try macBrowseTestArtworkData()
        let (stub, session) = try macBrowseStubSession(imageData: imageData)
        defer { await stub.invalidate() }
        let rows = macBrowseMakeRows(160, prefix: "grid-")
        let probe = MacBrowseArtworkProbe()
        let loader = MacArtworkLoader(
            namespace: session.client.cacheNamespace,
            cacheCostLimit: 2 * 1024 * 1024,
            decoder: MacBrowseProbeDecoder(
                probe: probe,
                inner: MacArtworkDecoder(
                    maxSourcePixels: MacArtworkLoader.defaultMaxDecodedPixels
                )
            ),
            waitForRetry: { _ in }
        )
        let root = ScrollView {
            MacBrowseResultsView(
                items: rows,
                isListView: false,
                client: session.client,
                onOpen: { _ in }
            )
            .padding(20)
        }
        .environment(\.macArtworkLoader, loader)
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.dynamicTypeSize, .large)
        .environment(\.marinerLayout, MarinerThemeLayout())
        .marinerThemeContext(.marinerDark)
        .background(MarinerPalette.background)
        .frame(width: 1100, height: 800)
        let host = MacPartyHost(root: root, size: CGSize(width: 1100, height: 800))
        defer { host.tearDown() }

        try await macPartyWait("initial browse grid artwork", timeout: .seconds(8)) {
            probe.decodeCount >= 20
        }
        try await host.settle()
        try await macBrowseWaitIdle(loader: loader, probe: probe)
        let initialDecodes = probe.decodeCount
        #expect(initialDecodes < rows.count)

        for step in 1...8 {
            #expect(host.scrollVertically(toFraction: CGFloat(step) / 8))
            try await host.settle()
            try await macBrowseWaitIdle(loader: loader, probe: probe)
        }
        try await Task.sleep(for: .milliseconds(120))
        try await macBrowseWaitIdle(loader: loader, probe: probe)
        #expect(probe.decodeCount >= 120)
        #expect(probe.maximumDecodedDimension == MacArtworkRendition.poster.maxPixel)
        #expect(probe.liveImageCount <= 64)
        #expect(probe.liveImageCount < probe.decodeCount)
        try await macBrowseWaitForArtwork(host)

        let beforeReturn = probe.decodeCount
        for step in stride(from: 7, through: 0, by: -1) {
            #expect(host.scrollVertically(toFraction: CGFloat(step) / 8))
            try await host.settle()
            try await macBrowseWaitIdle(loader: loader, probe: probe)
        }
        try await Task.sleep(for: .milliseconds(120))
        try await macBrowseWaitIdle(loader: loader, probe: probe)
        #expect(probe.decodeCount > beforeReturn)
        #expect(probe.liveImageCount <= 64)
        try await macBrowseWaitForArtwork(host)
    }

    @Test("nested vertical Home rails release offscreen artwork and render restored rails")
    func nestedRailsReleaseOffscreenArtwork() async throws {
        let imageData = try macBrowseTestArtworkData()
        let (stub, session) = try macBrowseStubSession(imageData: imageData)
        defer { await stub.invalidate() }
        let metrics = MacHomeLayoutMetrics(
            viewport: CGSize(width: 900, height: 500),
            layout: MarinerThemeLayout(),
            typeSize: .large
        )
        let rails: [(id: Int, items: [MacHomePosterCardData])] = (0..<6).map { row in
            let items = (0..<12).map { column in
                let id = "rail-\(row)-card-\(column)"
                return MacHomePosterCardData(
                    id: id,
                    title: "Card \(row)-\(column)",
                    subtitle: nil,
                    artPath: "/api/v1/items/\(id)/images/poster",
                    progress: nil,
                    target: .item(id)
                )
            }
            return (row, items)
        }
        let probe = MacBrowseArtworkProbe()
        let loader = MacArtworkLoader(
            namespace: session.client.cacheNamespace,
            cacheCostLimit: 2 * 1024 * 1024,
            decoder: MacBrowseProbeDecoder(
                probe: probe,
                inner: MacArtworkDecoder(
                    maxSourcePixels: MacArtworkLoader.defaultMaxDecodedPixels
                )
            ),
            waitForRetry: { _ in }
        )
        let root = ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(rails, id: \.id) { rail in
                    MacHomeRow(
                        title: "Rail \(rail.id)",
                        items: rail.items,
                        metrics: metrics
                    ) { data in
                        MacHomeCardArtwork(
                            client: session.client,
                            path: data.artPath,
                            rendition: .poster
                        )
                        .frame(
                            width: metrics.cardWidth,
                            height: metrics.cardWidth / metrics.cardAspectRatio
                        )
                    }
                }
            }
        }
        .coordinateSpace(name: MacHomeViewport.coordinateSpaceName)
        .environment(\.macArtworkLoader, loader)
        .environment(\.macHomeViewportHeight, 500)
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.dynamicTypeSize, .large)
        .environment(\.marinerLayout, MarinerThemeLayout())
        .marinerThemeContext(.marinerDark)
        .background(MarinerPalette.background)
        .frame(width: 900, height: 500)
        let host = MacPartyHost(root: root, size: CGSize(width: 900, height: 500))
        defer { host.tearDown() }

        try await macPartyWait("initial nested rail artwork", timeout: .seconds(8)) {
            probe.decodeCount >= 2
        }
        try await host.settle()
        try await macBrowseWaitIdle(loader: loader, probe: probe)
        #expect(probe.liveImageCount <= 64)

        let initial = probe.decodeCount
        #expect(host.scrollHorizontally(at: 0, toFraction: 1))
        try await host.settle()
        try await macBrowseWaitIdle(loader: loader, probe: probe)
        #expect(probe.decodeCount > initial)
        #expect(probe.liveImageCount <= 64)

        let beforeVertical = probe.decodeCount
        for fraction in [0.35, 0.7, 1.0] {
            #expect(host.scrollVertically(toFraction: CGFloat(fraction)))
            try await host.settle()
            try await macBrowseWaitIdle(loader: loader, probe: probe)
        }
        #expect(probe.decodeCount > beforeVertical)
        #expect(probe.liveImageCount <= 64)
        try await macBrowseWaitForArtwork(host)

        let beforeBottomRail = probe.decodeCount
        #expect(host.scrollHorizontally(at: rails.count - 1, toFraction: 1))
        try await host.settle()
        try await macBrowseWaitIdle(loader: loader, probe: probe)
        #expect(probe.decodeCount > beforeBottomRail)
        #expect(probe.liveImageCount <= 64)

        for fraction in [0.7, 0.35, 0] {
            #expect(host.scrollVertically(toFraction: CGFloat(fraction)))
            try await host.settle()
            try await macBrowseWaitIdle(loader: loader, probe: probe)
        }
        try await macBrowseWaitForArtwork(host)
        #expect(probe.liveImageCount <= 64)
    }

    @Test("pointer clicks pass through decorative artwork to the browse card and list actions")
    func artworkPassesClicksThroughToResultActions() async throws {
        let imageData = try macBrowseTestArtworkData()
        let (stub, session) = try macBrowseStubSession(imageData: imageData)
        defer { await stub.invalidate() }
        let row = try #require(macBrowseMakeRows(1, prefix: "click-").first)

        for isList in [false, true] {
            var opened: [MacMediaTarget] = []
            let probe = MacBrowseArtworkProbe()
            let loader = MacArtworkLoader(
                namespace: session.client.cacheNamespace,
                decoder: MacBrowseProbeDecoder(
                    probe: probe,
                    inner: MacArtworkDecoder(
                        maxSourcePixels: MacArtworkLoader.defaultMaxDecodedPixels
                    )
                ),
                waitForRetry: { _ in }
            )
            let root = ScrollView {
                MacBrowseResultsView(
                    items: [row],
                    isListView: isList,
                    client: session.client,
                    onOpen: { opened.append($0) }
                )
                .padding(20)
            }
            .environment(\.macArtworkLoader, loader)
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.dynamicTypeSize, isList ? .large : .accessibility3)
            .environment(\.marinerLayout, MarinerThemeLayout())
            .marinerThemeContext(.marinerDark)
            .background(MarinerPalette.background)
            .frame(width: isList ? 700 : 420, height: isList ? 300 : 700)
            let size = CGSize(width: isList ? 700 : 420, height: isList ? 300 : 700)
            let host = MacPartyHost(root: root, size: size)
            defer { host.tearDown() }

            try await macPartyWait("click-through artwork decoded", timeout: .seconds(6)) {
                probe.decodeCount >= 1
            }
            try await host.settle()
            try await macBrowseWaitIdle(loader: loader, probe: probe)
            let cardFrame = try #require(host.frame(label: row.data.accessibilityLabel))
            let windowFrame = try #require(host.windowAXFrame())
            let targetPoint: NSPoint
            if isList {
                targetPoint = NSPoint(
                    x: cardFrame.minX + 42 - windowFrame.minX,
                    y: windowFrame.maxY - cardFrame.midY
                )
            } else {
                targetPoint = NSPoint(
                    x: cardFrame.midX - windowFrame.minX,
                    y: windowFrame.maxY - (cardFrame.minY + cardFrame.height * 0.3)
                )
            }
            host.click(at: targetPoint)
            try await macPartyWait("browse result click handled through artwork") {
                opened == [.item(row.id)]
            }
        }
    }
}

// MARK: - Lazy browse row derivation

private final class MacBrowseSpyCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var perItem: [String: Int] = [:]

    func record(_ id: String) {
        lock.withLock { perItem[id, default: 0] += 1 }
    }

    var totalCalls: Int {
        lock.withLock { perItem.values.reduce(0, +) }
    }

    var distinctItems: Int {
        lock.withLock { perItem.count }
    }

    func calls(for ids: [String]) -> Int {
        lock.withLock { ids.reduce(0) { $0 + (perItem[$1] ?? 0) } }
    }
}

private struct MacBrowseSpyItem: MacBrowseRowConvertible {
    let id: String
    let index: Int
    let counter: MacBrowseSpyCounter

    func macBrowseRow(in strings: AppStrings, locale: Locale) -> MacBrowseRowModel {
        counter.record(id)
        let data = MacLibraryPosterData(
            id: id,
            title: "Spy Title \(index)",
            subtitle: locale.identifier,
            artPath: nil,
            aspect: 2.0 / 3.0,
            progress: nil
        )
        return MacBrowseRowModel(id: id, data: data, target: .item(id))
    }
}

@MainActor
@Observable
private final class MacBrowseSpyModel {
    var items: [MacBrowseSpyItem]
    var locale = Locale(identifier: "en")
    var revision = 0

    init(items: [MacBrowseSpyItem]) {
        self.items = items
    }
}

@MainActor
private struct MacBrowseSpyHost: View {
    let model: MacBrowseSpyModel
    let client: MarinerClient

    var body: some View {
        ScrollView {
            MacBrowseResultsView(
                items: model.items,
                isListView: false,
                client: client,
                onOpen: { _ in }
            )
            .padding(20)
        }
        .accessibilityIdentifier("mac-browse-spy-\(model.revision)")
        .environment(\.locale, model.locale)
        .environment(
            \.layoutDirection,
            model.locale.identifier.hasPrefix("ar") ? .rightToLeft : .leftToRight
        )
        .environment(\.dynamicTypeSize, .large)
        .environment(\.marinerLayout, MarinerThemeLayout())
        .marinerThemeContext(.marinerDark)
        .background(MarinerPalette.background)
        .frame(width: 900, height: 500)
    }
}

@Suite("Mac browse lazy rows", .serialized)
@MainActor
struct MacBrowseLazyRowTests {
    private func spyItems(
        _ range: Range<Int>,
        counter: MacBrowseSpyCounter
    ) -> [MacBrowseSpyItem] {
        range.map { MacBrowseSpyItem(id: "spy-\($0)", index: $0, counter: counter) }
    }

    @Test("source rows derive as cells realize and refresh for locale and appended data")
    func lazyRowsLocalizeAndAppend() async throws {
        let counter = MacBrowseSpyCounter()
        let model = MacBrowseSpyModel(items: spyItems(0..<400, counter: counter))
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797"))
        )
        let host = MacPartyHost(
            root: MacBrowseSpyHost(model: model, client: client),
            size: CGSize(width: 900, height: 500)
        )
        defer { host.tearDown() }

        try await macPartyWait("spy browse rows visible", timeout: .seconds(6)) {
            host.accessibilitySnapshot().contains("Spy Title 0, en")
        }
        try await host.settle()
        let initialCalls = counter.totalCalls
        #expect(initialCalls > 0)
        #expect(initialCalls <= model.items.count)
        #expect(counter.distinctItems <= model.items.count)

        model.revision += 1
        try await host.settle()
        #expect(host.accessibilitySnapshot().contains("Spy Title 0, en"))

        model.locale = Locale(identifier: "ar")
        try await macPartyWait("spy browse rows relocalize", timeout: .seconds(6)) {
            host.accessibilitySnapshot().contains("Spy Title 0, ar")
        }
        try await host.settle()
        let localizedCalls = counter.totalCalls
        #expect(localizedCalls > initialCalls)

        model.locale = Locale(identifier: "en")
        try await macPartyWait("spy browse rows restore english", timeout: .seconds(6)) {
            host.accessibilitySnapshot().contains("Spy Title 0, en")
        }
        try await host.settle()
        #expect(counter.totalCalls > localizedCalls)

        let appendedIDs = (400..<440).map { "spy-\($0)" }
        model.items.append(contentsOf: spyItems(400..<440, counter: counter))
        try await host.settle()
        #expect(host.scrollVertically(toFraction: 1))
        try await macPartyWait("spy last appended row visible", timeout: .seconds(6)) {
            host.accessibilitySnapshot().contains("Spy Title 439, en")
        }
        try await host.settle()
        #expect(counter.calls(for: appendedIDs) > 0)
        #expect(counter.distinctItems <= 440)

        #expect(host.scrollVertically(toFraction: 0))
        try await macPartyWait("spy top row visible after scroll back", timeout: .seconds(6)) {
            host.accessibilitySnapshot().contains("Spy Title 0, en")
        }
        try await host.settle()
        #expect(host.accessibilitySnapshot().contains("Spy Title 0, en"))
    }
}
