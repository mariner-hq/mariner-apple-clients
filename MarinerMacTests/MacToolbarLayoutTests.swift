import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

// MARK: - Toolbar layout policy

@Suite("Mac toolbar layout policy")
struct MacToolbarLayoutPolicyTests {
    @Test("semantic groups stay beside the sidebar with primary actions opposite")
    func semanticPlacement() {
        #expect(MacToolbarLayoutPolicy.slot(for: .navigation, layoutDirection: .leftToRight) == .leading)
        #expect(MacToolbarLayoutPolicy.slot(for: .primaryAction, layoutDirection: .leftToRight) == .trailing)
        #expect(MacToolbarLayoutPolicy.slot(for: .navigation, layoutDirection: .rightToLeft) == .trailing)
        #expect(MacToolbarLayoutPolicy.slot(for: .primaryAction, layoutDirection: .rightToLeft) == .leading)
    }

    @Test("toolbar item order reverses only in right-to-left layouts")
    func mirroredOrder() {
        let items = ["back", "sidebar", "search", "refresh"]
        #expect(
            MacToolbarLayoutPolicy.ordered(items, layoutDirection: .leftToRight)
                == ["back", "sidebar", "search", "refresh"]
        )
        #expect(
            MacToolbarLayoutPolicy.ordered(items, layoutDirection: .rightToLeft)
                == ["refresh", "search", "sidebar", "back"]
        )
        #expect(!MacToolbarLayoutPolicy.reversesOrder(layoutDirection: .leftToRight))
        #expect(MacToolbarLayoutPolicy.reversesOrder(layoutDirection: .rightToLeft))
    }
}

// MARK: - Hosted toolbar geometry

private let macToolbarHomeJSON = """
{
  "libraries": [
    {"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},
    {"id":"shows","name":"Shows","type":"tv","path":"/media/tv","scan_status":"idle","item_count":1}
  ],
  "featured": [
    {"kind":"movie","item":{"id":"featured","library_id":"movies","title":"Beacon","year":2019,"favorited":true}},
    {"kind":"tv","show":{"id":"harbor","library_id":"shows","title":"Harbor Lights","year":2020},"episode_count":6}
  ],
  "continue_watching": [
    {"id":"voyage","library_id":"movies","title":"The Long Voyage","year":2021,"overview":"A quiet crossing.","position_seconds":1500,"duration_seconds":3600,"content_rating":"PG-13","runtime":120,"favorited":false}
  ],
  "up_next": [
    {"id":"ep-2","library_id":"shows","title":"Episode 2","episode_number":2,"season_number":1,"show_title":"Harbor Lights","favorited":false}
  ],
  "favorites": [
    {"id":"favorite","library_id":"movies","title":"Beacon","year":2019,"favorited":true}
  ],
  "recently_added": [
    {"library":{"id":"movies","name":"Movies","type":"movie","path":"/media/movies","scan_status":"idle","item_count":3},"recently_added":[
      {"kind":"movie","item":{"id":"beacon","library_id":"movies","title":"Beacon","year":2019,"favorited":true}}
    ]}
  ]
}
"""

private let macToolbarPreferencesJSON = """
{"preferences":[{"key":"onboarding.tour_completed","value":true,"source":"profile","kind":"bool","section":"onboarding","options":[],"hidden":true,"min":null,"max":null}]}
"""

private let macToolbarBrowseJSON = """
{"items":[{"kind":"movie","item":{"id":"favorite","library_id":"movies","title":"Beacon","year":2019,"favorited":true}}],"total":1,"offset":0,"limit":40,"next_cursor":null}
"""

private func macToolbarHandler(_ request: URLRequest) -> MacPartyURLProtocol.Response {
    let path = request.url?.path ?? ""
    switch path {
    case "/api/v1/home":
        return .init(json: macToolbarHomeJSON)
    case "/api/v1/parties":
        return .init(json: "[]")
    case "/api/v1/me/preferences":
        return .init(json: macToolbarPreferencesJSON)
    case "/api/v1/browse":
        return .init(json: macToolbarBrowseJSON)
    case "/api/v1/items/voyage":
        return .init(json: macDetailMovieJSON("voyage", title: "The Long Voyage"))
    case "/api/v1/items/voyage/technical-info":
        return .init(json: macDetailTechnicalJSON)
    default:
        return .init(status: 404, json: macDetailNotFoundJSON)
    }
}

private struct MacToolbarTestRoot: View {
    let model: MacAppModel
    let session: SessionStore.Session
    let locale: AppLocale

    var body: some View {
        MacLibraryShell(session: session)
            .environment(model.session)
            .environment(model.theme)
            .environment(model.language)
            .tint(MarinerPalette.accent)
            .environment(\.layoutDirection, locale.direction == .rtl ? .rightToLeft : .leftToRight)
            .environment(\.locale, locale.foundationLocale)
            .modifier(MacTypeScaleModifier())
            .modifier(MacEasyReadingModifier(enabled: false))
            .marinerThemeContext(.marinerDark)
            .preferredColorScheme(.dark)
            .frame(minWidth: MacWindowMetrics.minWidth, minHeight: MacWindowMetrics.minHeight)
    }
}

private struct MacToolbarAXNode {
    let role: String
    let identifier: String
    let title: String
    let description: String
    let value: String
    let frame: CGRect
}

private func macToolbarAXAttribute(_ element: AXUIElement, _ attribute: String) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macToolbarAXString(_ element: AXUIElement, _ attribute: String) -> String {
    guard let value = macToolbarAXAttribute(element, attribute) else { return "" }
    if let string = value as? String {
        return string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let number = value as? NSNumber {
        return number.stringValue
    }
    return ""
}

private func macToolbarAXFrame(_ element: AXUIElement) -> CGRect? {
    guard let positionValue = macToolbarAXAttribute(element, kAXPositionAttribute),
          let sizeValue = macToolbarAXAttribute(element, kAXSizeAttribute)
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: point, size: size)
}

private func macToolbarAXCollect(
    _ element: AXUIElement,
    depth: Int = 0,
    into nodes: inout [MacToolbarAXNode]
) {
    guard depth < 24 else { return }
    let rawValue = macToolbarAXString(element, kAXValueAttribute)
    let value = rawValue.isEmpty
        ? macToolbarAXString(element, kAXValueDescriptionAttribute)
        : rawValue
    nodes.append(MacToolbarAXNode(
        role: macToolbarAXString(element, kAXRoleAttribute),
        identifier: macToolbarAXString(element, kAXIdentifierAttribute),
        title: macToolbarAXString(element, kAXTitleAttribute),
        description: macToolbarAXString(element, kAXDescriptionAttribute),
        value: value,
        frame: macToolbarAXFrame(element) ?? .zero
    ))
    if let children = macToolbarAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            macToolbarAXCollect(child, depth: depth + 1, into: &nodes)
        }
    }
}

@MainActor
private final class MacToolbarTestHost {
    let window: NSWindow
    let hosting: NSHostingView<AnyView>
    private let identifier: String

    init<Content: View>(root: Content, size: CGSize) {
        let identifier = "MarinerMacToolbar-\(UUID().uuidString)"
        let hosting = NSHostingView(rootView: AnyView(root))
        hosting.sizingOptions = [.minSize]
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = identifier
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.alphaValue = 0
        window.toolbar = NSToolbar(identifier: "MarinerMacToolbarTests")
        window.toolbarStyle = .unified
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

    func layoutWindow() {
        window.updateConstraintsIfNeeded()
        window.layoutIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        layout()
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(160))
        layoutWindow()
    }

    private func applicationWindow() -> AXUIElement? {
        let application = AXUIElementCreateApplication(getpid())
        guard let windows = macToolbarAXAttribute(application, kAXWindowsAttribute) as? [AXUIElement]
        else { return nil }
        for window in windows {
            let windowIdentifier = macToolbarAXString(window, kAXIdentifierAttribute)
            let windowTitle = macToolbarAXString(window, kAXTitleAttribute)
            if windowIdentifier == identifier || windowTitle == identifier {
                return window
            }
        }
        return nil
    }

    func nodes() -> [MacToolbarAXNode] {
        guard let window = applicationWindow() else { return [] }
        var nodes: [MacToolbarAXNode] = []
        macToolbarAXCollect(window, into: &nodes)
        return nodes
    }

    func windowFrame() -> CGRect? {
        nodes().first { $0.role == "AXWindow" }?.frame
    }

    func snapshotContains(_ text: String) -> Bool {
        nodes().contains {
            $0.title.contains(text)
                || $0.description.contains(text)
                || $0.value.contains(text)
        }
    }

    func frame(label: String) -> CGRect? {
        nodes().first {
            $0.role == "AXButton"
                && ($0.description == label || $0.title == label || $0.value == label)
                && $0.frame.width > 0
                && $0.frame.height > 0
        }?.frame
    }

    func toolbarButtonFrames(label: String, windowFrame: CGRect) -> [CGRect] {
        nodes().filter {
            $0.role == "AXButton"
                && ($0.description == label || $0.title == label || $0.value == label)
                && $0.frame.width > 0
                && $0.frame.minY < windowFrame.minY + 70
        }.map(\.frame)
    }

    func frame(identifier: String) -> CGRect? {
        nodes().first { $0.identifier == identifier && $0.frame.width > 0 }?.frame
    }

    @discardableResult
    func press(label: String) -> Bool {
        guard let window = applicationWindow(),
              let element = macToolbarAXFindButton(window, label: label)
        else { return false }
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    private func macToolbarAXFindButton(_ element: AXUIElement, label: String) -> AXUIElement? {
        let role = macToolbarAXString(element, kAXRoleAttribute)
        let labels = [
            macToolbarAXString(element, kAXTitleAttribute),
            macToolbarAXString(element, kAXDescriptionAttribute),
            macToolbarAXString(element, kAXValueAttribute),
        ]
        if role == "AXButton", labels.contains(label) {
            return element
        }
        if let children = macToolbarAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
            for child in children {
                if let match = macToolbarAXFindButton(child, label: label) {
                    return match
                }
            }
        }
        return nil
    }

    /// Sends Command-[ through the window's key-equivalent path, matching the
    /// native Back shortcut the toolbar button declares.
    func performCommandBracket() -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "[",
            charactersIgnoringModifiers: "[",
            isARepeat: false,
            keyCode: 33
        ) else { return false }
        return window.performKeyEquivalent(with: event)
    }

    func tearDown() {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

private enum MacToolbarWaitError: Error, CustomStringConvertible {
    case unmet(String)

    var description: String {
        switch self {
        case let .unmet(description):
            "Timed out waiting for \(description)"
        }
    }
}

@MainActor
private func macToolbarWait(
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
    throw MacToolbarWaitError.unmet(description)
}

@MainActor
private func macToolbarMakeHost(
    locale: AppLocale,
    size: CGSize
) async throws -> (MacToolbarTestHost, MacPartyStubSession) {
    let stub = MacPartyStubSession { request in
        macToolbarHandler(request)
    }
    let (store, active) = try macPartyMakeSession(
        stub: stub,
        user: macPartyUser(displayName: "Ada Lovelace")
    )
    let model = MacAppModel(
        session: store,
        theme: ThemeStore(),
        language: LanguageStore(deviceLanguage: "en")
    )
    let host = MacToolbarTestHost(
        root: MacToolbarTestRoot(model: model, session: active, locale: locale),
        size: size
    )
    let strings = AppStrings.forLocale(locale)
    try await macToolbarWait("\(locale.rawValue) populated shell") {
        host.snapshotContains(strings.welcome("Ada Lovelace"))
    }
    try await host.settle()
    try await host.settle()
    return (host, stub)
}

@Suite("Mac toolbar RTL geometry", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct MacToolbarRTLGeometryTests {
    private let desktop = CGSize(width: 1280, height: 820)
    private let minimum = CGSize(width: 760, height: 520)

    @Test("signed-in shell mirrors collapse, back, search and refresh across LTR and RTL")
    func shellToolbarMirrors() async throws {
        for locale in [AppLocale.en, .ar] {
            let (host, stub) = try await macToolbarMakeHost(locale: locale, size: desktop)
            defer { host.tearDown() }
            let strings = AppStrings.forLocale(locale)
            let isRTL = locale.direction == .rtl
            let window = try #require(host.windowFrame())
            let divider = try #require(host.frame(identifier: "macLibrarySidebarDivider"))
            let toggle = try #require(
                host.toolbarButtonFrames(label: strings.tabs.hideSidebar, windowFrame: window).first
            )
            let search = try #require(
                host.toolbarButtonFrames(label: strings.more.search, windowFrame: window).first
            )
            let refresh = try #require(
                host.toolbarButtonFrames(label: strings.common.refresh, windowFrame: window).first
            )
            #expect(host.toolbarButtonFrames(label: strings.tabs.hideSidebar, windowFrame: window).count == 1)
            #expect(host.toolbarButtonFrames(label: strings.more.search, windowFrame: window).count == 1)
            #expect(host.toolbarButtonFrames(label: strings.common.refresh, windowFrame: window).count == 1)
            #expect(host.frame(label: strings.tour.back) == nil)

            if isRTL {
                #expect(divider.midX > window.midX)
                #expect(toggle.minX >= window.midX)
                #expect(toggle.minX >= divider.minX - 1)
                #expect(search.maxX <= window.midX)
                #expect(refresh.maxX <= window.midX)
                #expect(refresh.minX < search.minX)
            } else {
                #expect(divider.midX < window.midX)
                #expect(toggle.maxX <= window.midX)
                #expect(toggle.maxX <= divider.maxX + 1)
                #expect(search.minX >= window.midX)
                #expect(refresh.minX >= window.midX)
                #expect(search.minX < refresh.minX)
            }

            #expect(host.press(label: strings.openDetails("The Long Voyage")))
            try await macToolbarWait("\(locale.rawValue) detail pushed") {
                host.frame(label: strings.tour.back) != nil
                    && host.snapshotContains("The Long Voyage")
            }
            try await host.settle()
            let detailWindow = try #require(host.windowFrame())
            let detailDivider = try #require(host.frame(identifier: "macLibrarySidebarDivider"))
            let backFrames = host.toolbarButtonFrames(label: strings.tour.back, windowFrame: detailWindow)
            let back = try #require(backFrames.first)
            let detailToggle = try #require(
                host.toolbarButtonFrames(label: strings.tabs.hideSidebar, windowFrame: detailWindow).first
            )
            let detailSearch = try #require(
                host.toolbarButtonFrames(label: strings.more.search, windowFrame: detailWindow).first
            )
            let detailRefresh = try #require(
                host.toolbarButtonFrames(label: strings.common.refresh, windowFrame: detailWindow).first
            )
            #expect(backFrames.count == 1, "\(locale.rawValue) single back control")
            #expect(host.toolbarButtonFrames(label: strings.tabs.hideSidebar, windowFrame: detailWindow).count == 1)
            #expect(back.width >= 44 && back.height >= 44)
            if isRTL {
                #expect(back.minX >= detailWindow.midX)
                #expect(detailToggle.minX >= detailWindow.midX)
                #expect(detailToggle.maxX <= back.minX)
                #expect(detailToggle.minX >= detailDivider.minX - 1)
                #expect(back.maxX <= detailWindow.maxX)
                #expect(detailSearch.maxX <= detailWindow.midX)
                #expect(detailRefresh.maxX <= detailWindow.midX)
                #expect(detailRefresh.minX < detailSearch.minX)
            } else {
                #expect(back.maxX <= detailWindow.midX)
                #expect(detailToggle.maxX <= detailWindow.midX)
                #expect(back.maxX <= detailToggle.minX)
                #expect(detailToggle.maxX <= detailDivider.maxX + 1)
                #expect(detailSearch.minX >= detailWindow.midX)
                #expect(detailRefresh.minX >= detailWindow.midX)
                #expect(detailSearch.minX < detailRefresh.minX)
            }

            #expect(host.press(label: strings.tour.back))
            try await macToolbarWait("\(locale.rawValue) back popped detail") {
                host.snapshotContains(strings.welcome("Ada Lovelace"))
                    && host.frame(label: strings.tour.back) == nil
            }
            try await host.settle()

            #expect(host.press(label: strings.openDetails("The Long Voyage")))
            try await macToolbarWait("\(locale.rawValue) detail pushed for shortcut") {
                host.frame(label: strings.tour.back) != nil
            }
            try await host.settle()
            #expect(host.performCommandBracket())
            try await macToolbarWait("\(locale.rawValue) Command-[ popped detail") {
                host.snapshotContains(strings.welcome("Ada Lovelace"))
                    && host.frame(label: strings.tour.back) == nil
            }
            await stub.invalidate()
        }
    }

    @Test("compact width keeps mirrored toolbar controls ordered and inside the window")
    func compactToolbarMirrors() async throws {
        for locale in [AppLocale.en, .ar] {
            let (host, stub) = try await macToolbarMakeHost(locale: locale, size: minimum)
            defer { host.tearDown() }
            let strings = AppStrings.forLocale(locale)
            let window = try #require(host.windowFrame())
            let toggle = try #require(
                host.toolbarButtonFrames(label: strings.tabs.hideSidebar, windowFrame: window).first
            )
            let search = try #require(
                host.toolbarButtonFrames(label: strings.more.search, windowFrame: window).first
            )
            let refresh = try #require(
                host.toolbarButtonFrames(label: strings.common.refresh, windowFrame: window).first
            )
            #expect(abs(window.width - minimum.width) <= 1)
            #expect(toggle.width >= 44)
            #expect(search.width >= 44)
            #expect(refresh.width >= 44)
            #expect(toggle.minX >= window.minX)
            #expect(search.maxX <= window.maxX)
            #expect(refresh.maxX <= window.maxX)
            if locale.direction == .rtl {
                #expect(toggle.minX >= window.midX)
                #expect(refresh.maxX <= window.midX)
                #expect(refresh.minX < search.minX)
            } else {
                #expect(toggle.maxX <= window.midX)
                #expect(search.minX >= window.midX)
                #expect(search.minX < refresh.minX)
            }
            #expect(host.press(label: strings.openDetails("The Long Voyage")))
            try await macToolbarWait("\(locale.rawValue) compact detail pushed") {
                host.frame(label: strings.tour.back) != nil
            }
            try await host.settle()
            let detailWindow = try #require(host.windowFrame())
            let back = try #require(
                host.toolbarButtonFrames(label: strings.tour.back, windowFrame: detailWindow).first
            )
            #expect(back.width >= 44)
            #expect(back.height >= 44)
            #expect(back.minX >= detailWindow.minX)
            #expect(back.maxX <= detailWindow.maxX)
            if locale.direction == .rtl {
                #expect(back.minX >= detailWindow.midX)
            } else {
                #expect(back.maxX <= detailWindow.midX)
            }
            await stub.invalidate()
        }
    }

    @Test("surface filter and sort actions mirror onto the side opposite the sidebar")
    func surfacePrimaryToolbarMirrors() async throws {
        for locale in [AppLocale.en, .ar] {
            let (host, stub) = try await macToolbarMakeHost(locale: locale, size: desktop)
            defer { host.tearDown() }
            let strings = AppStrings.forLocale(locale)
            #expect(host.press(label: strings.libraryTypes.movie))
            try await macToolbarWait("\(locale.rawValue) Movies toolbar") {
                host.frame(label: strings.browse.filters) != nil
            }
            try await host.settle()
            let window = try #require(host.windowFrame())
            let divider = try #require(host.frame(identifier: "macLibrarySidebarDivider"))
            let toggle = try #require(
                host.toolbarButtonFrames(label: strings.tabs.hideSidebar, windowFrame: window).first
            )
            let search = try #require(
                host.toolbarButtonFrames(label: strings.more.search, windowFrame: window).first
            )
            let refresh = try #require(
                host.toolbarButtonFrames(label: strings.common.refresh, windowFrame: window).first
            )
            let list = try #require(
                host.toolbarButtonFrames(label: strings.browse.listView, windowFrame: window).first
            )
            let filters = try #require(
                host.toolbarButtonFrames(label: strings.browse.filters, windowFrame: window).first
            )
            let sort = try #require(
                host.toolbarButtonFrames(label: strings.browse.sortTitles, windowFrame: window).first
            )
            if locale.direction == .rtl {
                #expect(divider.midX > window.midX)
                #expect(toggle.minX >= divider.minX - 1)
                for action in [search, refresh, list, filters, sort] {
                    #expect(action.maxX <= window.midX)
                    #expect(action.width >= 44)
                }
                #expect(refresh.minX < search.minX)
                #expect(sort.minX < filters.minX)
                #expect(filters.minX < list.minX)
            } else {
                #expect(divider.midX < window.midX)
                #expect(toggle.maxX <= divider.maxX + 1)
                for action in [search, refresh, list, filters, sort] {
                    #expect(action.minX >= window.midX)
                    #expect(action.width >= 44)
                }
                #expect(search.minX < refresh.minX)
                #expect(list.minX < filters.minX)
                #expect(filters.minX < sort.minX)
            }
            await stub.invalidate()
        }
    }
}
