import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private struct MacCollectionRuleRenderProbe: View {
    @State private var draft: SmartPlaylistDraft
    @State private var personQuery = ""
    let options: MacRuleEditorOptions

    init(playlist: SmartPlaylist?, options: MacRuleEditorOptions) {
        self.options = options
        _draft = State(initialValue: SmartPlaylistDraft(playlist))
    }

    var body: some View {
        if case let .group(group) = draft.root.kind {
            MacRuleGroupEditorView(
                group: group,
                depth: 0,
                isRoot: true,
                groupNumber: nil,
                options: options,
                draft: $draft,
                personQuery: $personQuery
            )
        }
    }
}

@Suite("Mac collections rendering smoke")
@MainActor
struct MacCollectionRenderingTests {
    private let richRules = """
    {
      "kind": "group",
      "conjunction": "and",
      "children": [
        {
          "kind": "clause",
          "field": "title",
          "operator": "contains",
          "value": {"type": "text", "value": "Harbor"}
        },
        {
          "kind": "clause",
          "field": "kind",
          "operator": "in",
          "value": {"type": "text_list", "value": ["movie", "tv"]}
        },
        {
          "kind": "clause",
          "field": "person",
          "operator": "in",
          "value": {"type": "text_list", "value": ["p1"]}
        },
        {
          "kind": "clause",
          "field": "provider_score",
          "operator": "gte",
          "value": {
            "type": "provider_score",
            "value": {"provider": "tmdb", "metric": "user_rating", "threshold": 80}
          }
        },
        {
          "kind": "group",
          "conjunction": "or",
          "children": [
            {
              "kind": "clause",
              "field": "mariner_score",
              "operator": "gte",
              "value": {"type": "float", "value": 90}
            }
          ]
        },
        {
          "kind": "future_rule",
          "payload": {"x": 1}
        }
      ]
    }
    """

    private func decodedPlaylist() throws -> SmartPlaylist {
        let json = """
        {"id":"sp1","name":"Recent","rules":\(richRules),"sorts":"added_desc,custom_sort"}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SmartPlaylist.self, from: Data(json.utf8))
    }

    private func options() -> MacRuleEditorOptions {
        MacRuleEditorOptions(
            genres: [
                MacCollectionChoice(
                    id: "g1",
                    label: AppStrings.english.genres.scienceFiction
                ),
            ],
            libraries: [MacCollectionChoice(id: "lib1", label: "Films")],
            personNames: ["p1": "Ada"],
            peopleResults: [Person(id: "p2", name: "Grace", creditCount: 2)]
        )
    }

    private func render<V: View>(
        _ view: V,
        locale: AppLocale,
        size: DynamicTypeSize,
        width: CGFloat
    ) throws -> CGImage {
        let styled = view
            .environment(\.locale, Locale(identifier: locale.rawValue))
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.dynamicTypeSize, size)
            .marinerThemeContext(.marinerDark)
            .frame(width: width)
            .background(MarinerPalette.background)
        let renderer = ImageRenderer(content: styled)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    @Test("overview cards render in left-to-right, right-to-left and accessibility sizes")
    func overviewCardsRender() throws {
        let manual = CollectionOverviewItem(
            rawId: "c1",
            name: "Noir",
            itemCount: 3,
            kind: .collection
        )
        let smart = CollectionOverviewItem(
            rawId: "sp1",
            name: "Recent",
            itemCount: nil,
            kind: .smartPlaylist
        )
        let manualView = MacCollectionOverviewCard(item: manual, strings: .english)
        let smartView = MacCollectionOverviewCard(item: smart, strings: .english)
        let standard = try render(manualView, locale: .en, size: .large, width: 240)
        let rtl = try render(
            MacCollectionOverviewCard(item: smart, strings: .arabic),
            locale: .ar,
            size: .large,
            width: 240
        )
        let accessible = try render(manualView, locale: .en, size: .accessibility3, width: 240)
        let smartAccessible = try render(smartView, locale: .fr, size: .large, width: 240)

        #expect(standard.width == 240)
        #expect(rtl.width == 240)
        #expect(accessible.width == 240)
        #expect(smartAccessible.width == 240)
        #expect(standard.height >= 156)
        #expect(rtl.height >= 156)
        #expect(accessible.height >= standard.height)
    }

    @Test("entry rows and rule editors render across locales and accessibility sizes")
    func entryRowAndRuleEditorRender() throws {
        let client = MarinerClient(
            baseURL: try #require(URL(string: "http://mariner.test:7797"))
        )
        let rowData = MacLibraryPosterData(
            id: "m1",
            title: "Arrival",
            subtitle: "2016",
            artPath: nil,
            aspect: 2.0 / 3.0,
            progress: nil
        )
        let row = MacCollectionEntryRow(data: rowData, client: client, onOpen: {})
        let rowStandard = try render(row, locale: .en, size: .large, width: 520)
        let rowRTL = try render(row, locale: .ar, size: .large, width: 520)
        let rowAccessible = try render(row, locale: .en, size: .accessibility3, width: 520)
        #expect(rowStandard.width == 520)
        #expect(rowRTL.width == 520)
        #expect(rowAccessible.width == 520)
        #expect(rowStandard.height >= 84)
        #expect(rowAccessible.height >= rowStandard.height)

        let playlist = try decodedPlaylist()
        let probe = MacCollectionRuleRenderProbe(playlist: playlist, options: options())
        let standard = try render(probe, locale: .en, size: .large, width: 460)
        let rtl = try render(probe, locale: .ar, size: .large, width: 460)
        let accessible = try render(probe, locale: .en, size: .accessibility2, width: 460)
        #expect(standard.width == 460)
        #expect(rtl.width == 460)
        #expect(accessible.width == 460)
        #expect(standard.height > 200)
        #expect(rtl.height > 200)
        #expect(accessible.height > 200)
    }

    @Test("item detail actions wrap onto new lines at narrow widths and accessibility sizes")
    func itemDetailActionsWrap() throws {
        let item = MediaItem(
            id: "long-film",
            libraryId: "movies",
            title: "The Extraordinarily Long Voyage of the Harbor",
            year: 2021
        )
        let actions = MacItemDetailActionButtons(
            item: item,
            isFavorite: false,
            isUpdatingFavorite: false,
            showsPlay: true,
            showsDownload: true,
            showsAddToCollection: true,
            onPlay: {},
            onFavorite: {},
            onDownload: {},
            onAddToCollection: {}
        )
        let wide = try render(actions, locale: .en, size: .large, width: 820)
        let narrow = try render(actions, locale: .en, size: .large, width: 260)
        let arabicNarrow = try render(actions, locale: .ar, size: .large, width: 260)
        let accessible = try render(actions, locale: .de, size: .accessibility3, width: 260)
        #expect(wide.width == 820)
        #expect(narrow.width == 260)
        #expect(arabicNarrow.width == 260)
        #expect(accessible.width == 260)
        #expect(wide.height < narrow.height)
        #expect(accessible.height >= narrow.height)
        #expect(accessible.height > wide.height)
        #expect(arabicNarrow.height > 0)
    }

    @Test("collection action buttons wrap long localized labels at narrow widths")
    func collectionActionLabelWrapping() throws {
        let strings = AppStrings.german
        let title = strings.collections.addToCollection
        let button = MacCollectionActionButton(
            title: title,
            symbol: "rectangle.stack.badge.plus",
            primary: false,
            accessibilityLabel: title,
            action: {}
        )
        let wide = try render(button, locale: .de, size: .large, width: 420)
        let narrow = try render(button, locale: .de, size: .large, width: 140)
        let accessible = try render(button, locale: .de, size: .accessibility3, width: 140)
        #expect(wide.width == 420)
        #expect(narrow.width == 140)
        #expect(accessible.width == 140)
        #expect(narrow.height > wide.height)
        #expect(accessible.height >= narrow.height)
    }

    @Test("all six locales resolve localized collection screen copy")
    func sixLocaleCopy() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let values = [
                strings.collections.title,
                strings.collections.new,
                strings.collections.newPlaylist,
                strings.collections.addToCollection,
                strings.collections.deleteConfirm,
                strings.collections.autoUpdating,
                strings.smartPlaylists.title,
                strings.smartPlaylists.edit,
                strings.smartPlaylists.deleteConfirm,
                strings.collections.previewFailed,
                strings.collections.ruleFieldProviderScore,
                strings.smartPlaylistSortFieldLabel(.marinerScore),
            ]
            for value in values {
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}


// MARK: - Collection flow geometry

private struct MacCollectionFlowGeometryProbe: View {
    let locale: AppLocale
    let width: CGFloat
    let titles: [String]

    var body: some View {
        MacBrowseFlowLayout(spacing: MarinerSpacing.sm) {
            ForEach(titles, id: \.self) { title in
                MacCollectionActionButton(
                    title: title,
                    primary: false,
                    accessibilityLabel: title,
                    action: {}
                )
            }
        }
        .frame(width: width, alignment: .leading)
        .environment(\.locale, locale.foundationLocale)
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .environment(\.dynamicTypeSize, .large)
        .marinerThemeContext(.marinerDark)
        .frame(width: width, alignment: .leading)
        .background(MarinerPalette.background)
    }
}

private func macCollectionGeometryAXAttribute(
    _ element: AXUIElement,
    _ attribute: String
) -> Any? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func macCollectionGeometryAXFind(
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
        if let text = macCollectionGeometryAXAttribute(element, attribute) as? String,
           text.trimmingCharacters(in: .whitespacesAndNewlines) == label {
            return element
        }
    }
    if let children = macCollectionGeometryAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children {
            if let found = macCollectionGeometryAXFind(child, label: label, depth: depth + 1) {
                return found
            }
        }
    }
    return nil
}

private func macCollectionGeometryAXFrame(_ element: AXUIElement) -> CGRect? {
    guard let positionValue = macCollectionGeometryAXAttribute(element, kAXPositionAttribute),
          let sizeValue = macCollectionGeometryAXAttribute(element, kAXSizeAttribute)
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: point, size: size)
}

private enum MacCollectionGeometryWaitError: Error {
    case unmet(String)
}

@MainActor
private func macCollectionGeometryWait(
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
    throw MacCollectionGeometryWaitError.unmet(description)
}

@MainActor
private final class MacCollectionGeometryHost<Content: View> {
    private let window: NSWindow
    private let hosting: NSHostingView<Content>
    private let identifier: String

    init(root: Content, size: CGSize) {
        let identifier = "MarinerMacCollectionGeometry-\(UUID().uuidString)"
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

    private func applicationWindow() -> AXUIElement? {
        let application = AXUIElementCreateApplication(getpid())
        guard let windows = macCollectionGeometryAXAttribute(
            application,
            kAXWindowsAttribute
        ) as? [AXUIElement] else { return nil }
        for window in windows {
            let windowIdentifier = macCollectionGeometryAXAttribute(
                window,
                kAXIdentifierAttribute
            ) as? String
            let windowTitle = macCollectionGeometryAXAttribute(
                window,
                kAXTitleAttribute
            ) as? String
            if windowIdentifier == identifier || windowTitle == identifier {
                return window
            }
        }
        return nil
    }

    func windowFrame() -> CGRect? {
        guard let window = applicationWindow() else { return nil }
        return macCollectionGeometryAXFrame(window)
    }

    func frame(label: String) -> CGRect? {
        guard let window = applicationWindow(),
              let element = macCollectionGeometryAXFind(window, label: label)
        else { return nil }
        return macCollectionGeometryAXFrame(element)
    }

    func tearDown() {
        window.orderOut(nil)
        window.contentView = nil
        hosting.removeFromSuperview()
    }
}

@Suite("Mac collections flow geometry", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MacCollectionFlowGeometryTests {
    private func assertNoOverlaps(_ frames: [CGRect], _ context: String) {
        for index in frames.indices {
            for other in frames.indices where other > index {
                #expect(!frames[index].intersects(frames[other]), "\(context)")
            }
        }
    }

    @Test("Arabic collection controls flow right-to-left and English left-to-right with original spacing")
    func flowOrderByDirection() async throws {
        let titles = ["Alpha Action", "Beta Action", "Gamma Action"]
        for locale in [AppLocale.ar, .en] {
            let host = MacCollectionGeometryHost(
                root: MacCollectionFlowGeometryProbe(
                    locale: locale,
                    width: 700,
                    titles: titles
                ),
                size: CGSize(width: 700, height: 300)
            )
            defer { host.tearDown() }
            try await macCollectionGeometryWait("collection flow frames \(locale.rawValue)") {
                titles.allSatisfy { host.frame(label: $0) != nil }
            }
            try await host.settle()
            let frames = try titles.map { title in
                try #require(host.frame(label: title))
            }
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
                #expect(abs((frames[0].minX - frames[1].maxX) - MarinerSpacing.sm) <= 2)
                #expect(abs((frames[1].minX - frames[2].maxX) - MarinerSpacing.sm) <= 2)
                #expect(window.maxX - frames[0].maxX <= 2)
            } else {
                #expect(frames[0].minX < frames[1].minX)
                #expect(frames[1].minX < frames[2].minX)
                #expect(abs((frames[1].minX - frames[0].maxX) - MarinerSpacing.sm) <= 2)
                #expect(abs((frames[2].minX - frames[1].maxX) - MarinerSpacing.sm) <= 2)
                #expect(frames[0].minX - window.minX <= 2)
            }
        }
    }

    @Test("collection controls wrap onto rows and long labels wrap without overlap at narrow widths")
    func narrowWrapping() async throws {
        let longTitle = "Extraordinarily Long Collection Action Label"
        let wideHost = MacCollectionGeometryHost(
            root: MacCollectionFlowGeometryProbe(
                locale: .en,
                width: 520,
                titles: [longTitle]
            ),
            size: CGSize(width: 520, height: 240)
        )
        defer { wideHost.tearDown() }
        try await macCollectionGeometryWait("wide long collection action") {
            wideHost.frame(label: longTitle) != nil
        }
        try await wideHost.settle()
        let wideFrame = try #require(wideHost.frame(label: longTitle))

        let narrowHost = MacCollectionGeometryHost(
            root: MacCollectionFlowGeometryProbe(
                locale: .en,
                width: 140,
                titles: [longTitle]
            ),
            size: CGSize(width: 140, height: 320)
        )
        defer { narrowHost.tearDown() }
        try await macCollectionGeometryWait("narrow long collection action") {
            narrowHost.frame(label: longTitle) != nil
        }
        try await narrowHost.settle()
        let narrowFrame = try #require(narrowHost.frame(label: longTitle))
        let narrowWindow = try #require(narrowHost.windowFrame())
        #expect(narrowFrame.height > wideFrame.height + 2)
        #expect(narrowFrame.height >= 44)
        #expect(narrowFrame.minX >= narrowWindow.minX - 1)
        #expect(narrowFrame.maxX <= narrowWindow.maxX + 1)

        let rows = [
            "First Collection Action",
            "Second Collection Action",
            "Third Collection Action",
        ]
        let wrapHost = MacCollectionGeometryHost(
            root: MacCollectionFlowGeometryProbe(
                locale: .en,
                width: 160,
                titles: rows
            ),
            size: CGSize(width: 160, height: 500)
        )
        defer { wrapHost.tearDown() }
        try await macCollectionGeometryWait("narrow collection flow rows") {
            rows.allSatisfy { wrapHost.frame(label: $0) != nil }
        }
        try await wrapHost.settle()
        let frames = try rows.map { title in try #require(wrapHost.frame(label: title)) }
        let window = try #require(wrapHost.windowFrame())
        #expect(Set(frames.map { Int($0.minY.rounded()) }).count >= 2)
        assertNoOverlaps(frames, "narrow collection flow")
        for frame in frames {
            #expect(frame.height >= 44)
            #expect(frame.minX >= window.minX - 1)
            #expect(frame.maxX <= window.maxX + 1)
        }
    }
}
