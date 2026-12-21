import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

@MainActor
private func macPartySeededDiscovery(
    client: MarinerClient
) throws -> PartyDiscoveryStore {
    let discovery = PartyDiscoveryStore(client: client)
    let json = try macPartyDetailJSON(
        id: "p1",
        itemTitle: "Arrival",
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
    _ json: String
) throws -> (snapshot: MacHomeFeedSnapshot, selection: HomeSpotlight) {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let feed = try decoder.decode(HomeResponse.self, from: Data(json.utf8))
    let now = Date(timeIntervalSince1970: 0)
    let snapshot = MacHomeFeedSnapshot(
        feed: feed,
        date: now,
        strings: AppStrings.forLocale(.en),
        locale: AppLocale.en.foundationLocale,
        showsRating: true,
        showsSpotlight: true
    )
    return (snapshot, feed.videoFeed.spotlight(at: now))
}

@MainActor
private func macPartyHomeCompositionRoot(
    snapshot: MacHomeFeedSnapshot,
    selection: HomeSpotlight,
    client: MarinerClient,
    discovery: PartyDiscoveryStore,
    metrics: MacHomeLayoutMetrics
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
    .environment(\.locale, Locale(identifier: "en"))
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
}
