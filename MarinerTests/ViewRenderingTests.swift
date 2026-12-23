import CoreText
import Foundation
import MarinerKit
import SwiftUI
import Testing
import UIKit
@testable import Mariner

@Suite("View rendering smoke")
@MainActor
struct ViewRenderingTests {
    @Test("Native login hints retain their placeholders and readable glyphs on the rendered field")
    func loginHintContrast() async throws {
        let light = ThemeSnapshot(
            id: "light", name: "Light", colorScheme: "light",
            layout: ThemeLayout(), capabilities: ThemeCapabilities(), tokens: [:]
        )
        let custom = ThemeSnapshot(
            id: "ocean", name: "Ocean", colorScheme: "dark",
            layout: ThemeLayout(), capabilities: ThemeCapabilities(),
            tokens: ["surface-container": "#233548", "text-muted": "#a5bbd1"]
        )
        for (theme, locale) in [(ThemeSnapshot.marinerDark, AppLocale.en), (light, .en), (custom, .ar)] {
            let hints = try await loginContrast(theme: theme, locale: locale, entered: false)
            let entered = try await loginContrast(theme: theme, locale: locale, entered: true)
            #expect(entered > hints, "\(theme.id): entered address should stand out from the example")
        }
    }

    private func loginContrast(theme: ThemeSnapshot, locale: AppLocale, entered: Bool) async throws -> Double {
        let size = CGSize(width: UIDevice.current.userInterfaceIdiom == .pad ? 834 : 390, height: 1000)
        let login = AppStrings.forLocale(locale).login
        let host = HostedRenderHost(
            root: LoginContent(initialServerAddress: entered ? login.serverPlaceholder : "")
                .environment(SessionStore(persistence: InMemorySessionPersistence()))
                .environment(\.marinerViewportSize, size)
                .marinerThemeContext(theme)
                .environment(\.colorScheme, theme.colorScheme == "light" ? .light : .dark)
                .environment(\.locale, locale.foundationLocale)
                .environment(\.layoutDirection, locale == .ar ? .rightToLeft : .leftToRight)
                .modifier(EasyReadingModifier(enabled: locale == .ar)),
            size: size
        )
        defer { host.tearDown() }
        host.window.traitOverrides.accessibilityContrast = locale == .ar ? .high : .normal
        try await host.settle()
        let scale = host.window.traitCollection.displayScale
        let snapshot = try host.snapshot(scale: scale)
        Attachment.record(snapshot.pngData, named: "\(theme.id)-\(entered ? "entered" : "hints").png")
        func fields(in view: UIView) -> [UITextField] {
            if let field = view as? UITextField { return [field] }
            return view.subviews.flatMap { fields(in: $0) }
        }
        let inputs = fields(in: host.controller.view)
        #expect(inputs.count == 3)
        var ratios: [String: Double] = [:]
        for hint in [login.serverPlaceholder, login.usernamePlaceholder, login.passwordPlaceholder] {
            let field = try #require(inputs.first { $0.placeholder == hint })
            #expect(field.isSecureTextEntry == (hint == login.passwordPlaceholder))
            let rect = field.convert(field.bounds, to: host.window)
                .applying(CGAffineTransform(scaleX: scale, y: scale))
            let ratio = try hintContrast(snapshot, in: rect)
            ratios[hint] = ratio
            #expect(ratio >= 4.5, "\(theme.id): \(hint)")
        }
        Attachment.record(try JSONEncoder().encode(ratios), named: "\(theme.id)-\(entered ? "entered" : "hints").json")
        return try #require(ratios[login.serverPlaceholder])
    }

    // Sample only the native input, excluding the label, icon and border.
    // Ignore isolated pixels and antialiased edges when finding solid ink.
    private func hintContrast(_ snapshot: RenderSnapshot, in rect: CGRect) throws -> Double {
        var counts: [Double: Int] = [:]
        func linear(_ byte: UInt8) -> Double {
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let image = try #require(snapshot.image.cgImage?.cropping(to: rect))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = Data(bytes: try #require(context.data), count: image.width * image.height * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let luminance = 0.2126 * linear(pixels[index]) + 0.7152 * linear(pixels[index + 1])
                + 0.0722 * linear(pixels[index + 2])
            counts[luminance, default: 0] += 1
        }
        let solid = counts.sorted { $0.value > $1.value }.prefix(2).map(\.key)
        let high = try #require(solid.max())
        let low = try #require(solid.min())
        return (high + 0.05) / (low + 0.05)
    }

    @Test("Arabic hours appear to the right of minutes even after a Latin rating")
    func mixedDirectionRuntime() throws {
        let text = MediaFormatting.metadataLine(["2024", "PG-13", "12س 49د"], locale: AppLocale.ar.foundationLocale)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text))
        func digitPosition(_ pair: String) throws -> CGFloat {
            let range = try #require(text.range(of: pair))
            let start = range.lowerBound.utf16Offset(in: text)
            return CTLineGetOffsetForStringIndex(line, start + 1, nil)
        }
        let hours = try digitPosition("12")
        let minutes = try digitPosition("49")
        #expect(hours > minutes)
    }

    @Test("login screen renders with the Port Light and server fields")
    func loginRenders() {
        let session = SessionStore(persistence: InMemorySessionPersistence())
        let renderer = ImageRenderer(
            content: LoginView()
                .environment(session)
                .frame(width: 390, height: 844)
        )
        renderer.scale = 1
        let image = renderer.uiImage
        #expect(image != nil)
        #expect((image?.size.width ?? 0) > 0)
        #expect((image?.size.height ?? 0) > 0)
    }

    @Test("login server placeholder resolves and renders across all six locales")
    func loginServerPlaceholderLocalized() throws {
        let session = SessionStore(persistence: InMemorySessionPersistence())
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            #expect(catalog.login.serverPlaceholder == "https://media.example.com", "\(locale.rawValue)")
            #expect(
                catalog.login.serverPlaceholder != catalog.login.server,
                "\(locale.rawValue)"
            )
            #expect(
                !catalog.login.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(locale.rawValue)"
            )
            let snapshot = try #require(
                RenderHarness.renderLocalized(
                    LoginContent()
                        .environment(session)
                        .background(MarinerPalette.background),
                    locale: locale,
                    width: 390,
                    height: 844
                ),
                "\(locale.rawValue) login should render"
            )
            #expect(snapshot.hasVisibleContent, "\(locale.rawValue)")
        }
    }

    @Test("login identifies effective HTTP including inferred local hosts across locales, RTL, Dynamic Type and Easy Reading")
    func loginEffectiveHTTPIndicator() throws {
        let session = SessionStore(persistence: InMemorySessionPersistence())
        let inferred = "printer.local:7797/mount/prefix/"
        let secure = "https://printer.local:7797/mount/prefix/"
        for locale in AppLocale.allCases {
            let warning = try #require(
                RenderHarness.renderLocalized(
                    LoginContent(initialServerAddress: inferred)
                        .environment(session)
                        .background(MarinerPalette.background),
                    locale: locale,
                    width: 320,
                    height: 700
                ),
                "\(locale.rawValue) HTTP warning"
            )
            let secureSnapshot = try #require(
                RenderHarness.renderLocalized(
                    LoginContent(initialServerAddress: secure)
                        .environment(session)
                        .background(MarinerPalette.background),
                    locale: locale,
                    width: 320,
                    height: 700
                ),
                "\(locale.rawValue) HTTPS"
            )
            #expect(warning.hasVisibleContent, "\(locale.rawValue)")
            #expect(warning.sha256 != secureSnapshot.sha256, "\(locale.rawValue) warning")
        }

        let longAddress = "self-hosted-media-server-with-a-long-name.local:7797/very/long/mount/prefix/"
        func fittedHeight(_ address: String) -> CGFloat {
            RenderHarness.fittedHeight(
                LoginContent(initialServerAddress: address)
                    .environment(session)
                    .modifier(EasyReadingModifier(enabled: true))
                    .dynamicTypeSize(.accessibility5)
                    .environment(\.marinerViewportSize, CGSize(width: 320, height: 1200)),
                width: 320
            )
        }
        #expect(fittedHeight(longAddress) > fittedHeight("https://" + longAddress))

        for locale in [AppLocale.en, .ar] {
            let snapshot = try #require(
                RenderHarness.renderLocalized(
                    LoginContent(initialServerAddress: longAddress)
                        .environment(session)
                        .modifier(EasyReadingModifier(enabled: true))
                        .dynamicTypeSize(.accessibility5)
                        .background(MarinerPalette.background),
                    locale: locale,
                    width: 320,
                    height: 900
                ),
                "\(locale.rawValue) long HTTP warning"
            )
            #expect(snapshot.pixelSize == CGSize(width: 320, height: 900))
            #expect(snapshot.hasVisibleContent, "\(locale.rawValue)")
        }
    }

    @Test("shared empty state renders with an action")
    func messageStateRenders() {
        let renderer = ImageRenderer(
            content: MarinerMessageView(
                title: "No titles",
                message: "Add media on the server.",
                actionTitle: "Try again",
                action: {}
            )
            .frame(width: 390, height: 400)
            .background(MarinerPalette.background)
        )
        renderer.scale = 1
        let image = renderer.uiImage
        #expect(image != nil)
        #expect((image?.size.width ?? 0) == 390)
    }

    @Test("party lobby shows ended only for a confirmed end and retries failures")
    func partyLobbyPresentation() {
        let loading = PartyLobbyPresentation(
            endedReason: nil,
            hasDetail: false,
            errorMessage: nil
        )
        #expect(loading == .loading)
        #expect(loading.isStandaloneState)

        let ended = PartyLobbyPresentation(
            endedReason: "not_found",
            hasDetail: false,
            errorMessage: nil
        )
        #expect(ended == .ended)
        #expect(ended.isStandaloneState)
        #expect(
            PartyLobbyPresentation(endedReason: "not_found", hasDetail: true, errorMessage: nil)
                == .ended
        )

        let failed = PartyLobbyPresentation(
            endedReason: nil,
            hasDetail: false,
            errorMessage: "Offline"
        )
        #expect(failed == .failed("Offline"))
        #expect(failed.isStandaloneState)

        let lobby = PartyLobbyPresentation(
            endedReason: nil,
            hasDetail: true,
            errorMessage: "stale"
        )
        #expect(lobby == .lobby)
        #expect(!lobby.isStandaloneState)
    }

    @Test("preferences presentation has honest loading, failure, empty and populated states")
    func preferencesPresentation() {
        let loading = PreferencesPresentation(
            isLoading: true,
            hasPreferences: false,
            errorMessage: nil
        )
        #expect(loading == .loading)
        #expect(loading.isStandaloneState)

        let failed = PreferencesPresentation(
            isLoading: false,
            hasPreferences: false,
            errorMessage: "Offline"
        )
        #expect(failed == .failed("Offline"))
        #expect(failed.isStandaloneState)

        let empty = PreferencesPresentation(
            isLoading: false,
            hasPreferences: false,
            errorMessage: nil
        )
        #expect(empty == .empty)
        #expect(empty.isStandaloneState)

        let populated = PreferencesPresentation(
            isLoading: false,
            hasPreferences: true,
            errorMessage: nil
        )
        #expect(populated == .populated)
        #expect(!populated.isStandaloneState)
    }

    @Test("activity presentation keeps entries visible across pagination failures")
    func activityPresentation() {
        let loading = ActivityPresentation(
            hasEntries: false,
            hasLoaded: false,
            errorMessage: nil
        )
        #expect(loading == .loading)
        #expect(loading.isStandaloneState)

        let failed = ActivityPresentation(
            hasEntries: false,
            hasLoaded: false,
            errorMessage: "Offline"
        )
        #expect(failed == .failed("Offline"))
        #expect(failed.isStandaloneState)

        let empty = ActivityPresentation(
            hasEntries: false,
            hasLoaded: true,
            errorMessage: nil
        )
        #expect(empty == .empty)
        #expect(empty.isStandaloneState)

        let entries = ActivityPresentation(
            hasEntries: true,
            hasLoaded: true,
            errorMessage: "Page failed"
        )
        #expect(entries == .entries)
        #expect(!entries.isStandaloneState)
    }

    @Test("shared inline error renders with its retry action")
    func inlineErrorRenders() throws {
        let snapshot = try #require(
            RenderHarness.render(
                MarinerInlineErrorView(message: "Page failed", retry: {})
                    .padding(16)
                    .background(MarinerPalette.background),
                width: 390,
                height: 180
            )
        )
        #expect(snapshot.pixelSize == CGSize(width: 390, height: 180))
        #expect(snapshot.hasVisibleContent)
    }

    @Test("list and search presentations keep populated content non-standalone")
    func feedPresentations() throws {
        let idle = ListStatePresentation(
            hasItems: false,
            hasLoaded: false,
            isLoading: false,
            errorMessage: nil
        )
        #expect(idle == .loading)
        #expect(idle.isStandaloneState)

        let failed = ListStatePresentation(
            hasItems: false,
            hasLoaded: false,
            isLoading: false,
            errorMessage: "Offline"
        )
        #expect(failed == .failed("Offline"))
        #expect(failed.isStandaloneState)

        let empty = ListStatePresentation(
            hasItems: false,
            hasLoaded: true,
            isLoading: false,
            errorMessage: nil
        )
        #expect(empty == .empty)
        #expect(empty.isStandaloneState)

        let populated = ListStatePresentation(
            hasItems: true,
            hasLoaded: true,
            isLoading: true,
            errorMessage: "Page failed"
        )
        #expect(populated == .populated)
        #expect(!populated.isStandaloneState)

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let emptySearch = try decoder.decode(
            SearchResponse.self,
            from: Data(#"{"items":[],"people":[],"suggestion":null,"total":0,"offset":0,"limit":20}"#.utf8)
        )
        let peopleSearch = try decoder.decode(
            SearchResponse.self,
            from: Data(#"{"items":[],"people":[{"id":"p1","name":"Ada","credit_count":2}],"suggestion":null,"total":1,"offset":0,"limit":20}"#.utf8)
        )
        let movieSearch = try decoder.decode(
            SearchResponse.self,
            from: Data(#"{"items":[{"kind":"movie","item":{"id":"m1","library_id":"lib","title":"Film","favorited":false}}],"people":[],"suggestion":null,"total":1,"offset":0,"limit":20}"#.utf8)
        )

        let discovery = SearchPresentation(
            hasQuery: false,
            scope: .all,
            isCurrent: false,
            results: nil,
            errorMessage: nil,
            hasMore: false
        )
        #expect(discovery == .discovery)
        #expect(!discovery.isStandaloneState)

        let pending = SearchPresentation(
            hasQuery: true,
            scope: .all,
            isCurrent: false,
            results: peopleSearch,
            errorMessage: "stale",
            hasMore: false
        )
        #expect(pending == .loading)
        #expect(pending.isStandaloneState)

        let searchFailed = SearchPresentation(
            hasQuery: true,
            scope: .all,
            isCurrent: true,
            results: nil,
            errorMessage: "Offline",
            hasMore: false
        )
        #expect(searchFailed == .failed("Offline"))
        #expect(searchFailed.isStandaloneState)

        let staleEmpty = SearchPresentation(
            hasQuery: true,
            scope: .all,
            isCurrent: true,
            results: emptySearch,
            errorMessage: "Offline",
            hasMore: false
        )
        #expect(staleEmpty == .failed("Offline"))

        let searchEmpty = SearchPresentation(
            hasQuery: true,
            scope: .all,
            isCurrent: true,
            results: emptySearch,
            errorMessage: nil,
            hasMore: false
        )
        #expect(searchEmpty == .empty(emptySearch))
        #expect(searchEmpty.isStandaloneState)

        let peopleOnly = SearchPresentation(
            hasQuery: true,
            scope: .all,
            isCurrent: true,
            results: peopleSearch,
            errorMessage: nil,
            hasMore: false
        )
        #expect(peopleOnly == .peopleOnly(peopleSearch))
        #expect(peopleOnly.isStandaloneState)

        let searchResults = SearchPresentation(
            hasQuery: true,
            scope: .all,
            isCurrent: true,
            results: movieSearch,
            errorMessage: "Refresh failed",
            hasMore: false
        )
        #expect(searchResults == .results(movieSearch))
        #expect(!searchResults.isStandaloneState)

        let personLoading = PersonDetailPresentation(
            person: nil,
            personError: nil,
            creditsPopulated: false
        )
        #expect(personLoading == .loading)
        #expect(personLoading.isStandaloneState)

        let personFailed = PersonDetailPresentation(
            person: nil,
            personError: "Offline",
            creditsPopulated: false
        )
        #expect(personFailed == .failed("Offline"))
        #expect(personFailed.isStandaloneState)

        let mixedResult = PersonDetailPresentation(
            person: nil,
            personError: "Offline",
            creditsPopulated: true
        )
        #expect(mixedResult == .content(nil))
        #expect(!mixedResult.isStandaloneState)

        let person = Person(id: "p1", name: "Ada", creditCount: 2)
        let personLoaded = PersonDetailPresentation(
            person: person,
            personError: "Refresh failed",
            creditsPopulated: false
        )
        #expect(personLoaded == .content(person))
        #expect(!personLoaded.isStandaloneState)
        #expect(
            PersonDetailPresentation(
                person: person,
                personError: nil,
                creditsPopulated: true
            ) == .content(person)
        )
    }
}

@Suite("Responsive auth and onboarding rendering")
@MainActor
struct ResponsiveAuthRenderingTests {
    private static let viewportSizes: [CGSize] = [
        CGSize(width: 390, height: 844),
        CGSize(width: 844, height: 390),
        CGSize(width: 667, height: 375),
        CGSize(width: 568, height: 320),
        CGSize(width: 320, height: 568),
        CGSize(width: 390, height: 300),
        CGSize(width: 1194, height: 834),
        CGSize(width: 678, height: 890),
    ]

    private func login(size: CGSize) -> some View {
        LoginContent()
            .environment(SessionStore(persistence: InMemorySessionPersistence()))
            .environment(\.marinerViewportSize, size)
            .background(MarinerPalette.background)
    }

    private func tour(size: CGSize) -> some View {
        WelcomeTourContent(onFinish: {})
            .environment(\.marinerViewportSize, size)
            .background(MarinerPalette.background)
    }

    private func tourState(
        size: CGSize,
        isSaving: Bool = false,
        saveFailed: Bool = false
    ) -> some View {
        var progress = WelcomeTourProgress()
        for _ in 1..<progress.stepCount { progress.next() }
        return WelcomeTourContent(onFinish: {}, isSaving: isSaving, saveFailed: saveFailed, progress: progress)
            .environment(\.marinerViewportSize, size)
            .background(MarinerPalette.background)
    }

    private func fittedHeight<V: View>(_ view: V, width: CGFloat) -> CGFloat {
        RenderHarness.fittedHeight(view, width: width)
    }

    @Test("viewport environment defaults to unmeasured")
    func viewportEnvironmentDefault() {
        #expect(EnvironmentValues().marinerViewportSize == .zero)
    }

    @Test("login composes across portrait, landscape, keyboard-height and iPad sizes")
    func loginAdaptsToViewport() throws {
        for size in Self.viewportSizes {
            let snapshot = try #require(
                RenderHarness.renderLocalized(
                    login(size: size),
                    locale: .en,
                    width: size.width,
                    height: size.height
                )
            )
            #expect(snapshot.pixelSize == size)
            #expect(snapshot.hasVisibleContent)
        }
    }

    @Test("horizontal landscape login is materially shorter than stacked portrait")
    func loginLandscapeIsShorter() {
        let horizontal = fittedHeight(
            login(size: CGSize(width: 844, height: 390)).dynamicTypeSize(.large),
            width: 844
        )
        let stacked = fittedHeight(
            login(size: CGSize(width: 844, height: 844)).dynamicTypeSize(.large),
            width: 844
        )
        #expect(horizontal > 0)
        #expect(stacked > 0)
        #expect(horizontal < stacked)
    }

    @Test("landscape login mirrors Arabic RTL and keeps identical bounds")
    func loginLandscapeRTL() throws {
        let size = CGSize(width: 844, height: 390)
        let english = try #require(
            RenderHarness.renderLocalized(login(size: size), locale: .en, width: size.width, height: size.height)
        )
        let arabic = try #require(
            RenderHarness.renderLocalized(login(size: size), locale: .ar, width: size.width, height: size.height)
        )
        #expect(english.pixelSize == size)
        #expect(arabic.pixelSize == english.pixelSize)
        #expect(english.hasVisibleContent)
        #expect(arabic.hasVisibleContent)
        #expect(english.sha256 != arabic.sha256)
    }

    @Test("Easy Reading raises the landscape login floor without clamping larger text")
    func loginEasyReadingFloor() {
        let size = CGSize(width: 844, height: 390)
        func height(textSize: DynamicTypeSize, easyReading: Bool) -> CGFloat {
            fittedHeight(
                login(size: size)
                    .modifier(EasyReadingModifier(enabled: easyReading))
                    .dynamicTypeSize(textSize),
                width: size.width
            )
        }
        let largePlain = height(textSize: .large, easyReading: false)
        let largeEasy = height(textSize: .large, easyReading: true)
        let xxLargePlain = height(textSize: .xxLarge, easyReading: false)
        let accessibilityPlain = height(textSize: .accessibility3, easyReading: false)
        let accessibilityEasy = height(textSize: .accessibility3, easyReading: true)
        #expect(largePlain > 0)
        #expect(abs(largeEasy - xxLargePlain) < 0.5)
        #expect(largeEasy > largePlain)
        #expect(abs(accessibilityEasy - accessibilityPlain) < 0.5)
    }

    @Test("large Dynamic Type renders both auth surfaces on landscape and keyboard-height viewports")
    func largeTextRendering() throws {
        let sizes = [CGSize(width: 844, height: 390), CGSize(width: 390, height: 300)]
        for size in sizes {
            for locale in [AppLocale.en, .ar] {
                let snapshot = try #require(
                    RenderHarness.renderLocalized(
                        login(size: size).dynamicTypeSize(.accessibility5),
                        locale: locale,
                        width: size.width,
                        height: size.height
                    )
                )
                #expect(snapshot.pixelSize == size)
                #expect(snapshot.hasVisibleContent)
            }
            let tourSnapshot = try #require(
                RenderHarness.render(
                    tour(size: size).dynamicTypeSize(.accessibility5),
                    width: size.width,
                    height: size.height
                )
            )
            #expect(tourSnapshot.pixelSize == size)
            #expect(tourSnapshot.hasVisibleContent)
        }
    }

    @Test("onboarding tour composes across portrait, landscape and resized iPad sizes")
    func tourAdaptsToViewport() throws {
        for size in Self.viewportSizes {
            let snapshot = try #require(
                RenderHarness.renderLocalized(
                    tour(size: size),
                    locale: .en,
                    width: size.width,
                    height: size.height
                )
            )
            #expect(snapshot.pixelSize == size)
            #expect(snapshot.hasVisibleContent)
        }

        let arabicSize = CGSize(width: 844, height: 390)
        let arabic = try #require(
            RenderHarness.renderLocalized(
                tour(size: arabicSize),
                locale: .ar,
                width: arabicSize.width,
                height: arabicSize.height
            )
        )
        #expect(arabic.pixelSize == arabicSize)
        #expect(arabic.hasVisibleContent)
    }

    @Test("tour renders save progress, retryable failure and RTL in every locale")
    func tourSaveFailureStates() throws {
        let size = CGSize(width: 390, height: 844)
        let ordinary = try #require(
            RenderHarness.renderLocalized(tourState(size: size), locale: .en, width: size.width, height: size.height)
        )
        let saving = try #require(
            RenderHarness.renderLocalized(
                tourState(size: size, isSaving: true),
                locale: .en,
                width: size.width,
                height: size.height
            )
        )
        let failed = try #require(
            RenderHarness.renderLocalized(
                tourState(size: size, saveFailed: true),
                locale: .en,
                width: size.width,
                height: size.height
            )
        )
        #expect(saving.hasVisibleContent)
        #expect(failed.hasVisibleContent)
        #expect(saving.sha256 != ordinary.sha256)
        #expect(failed.sha256 != ordinary.sha256)

        for locale in AppLocale.allCases {
            let pending = try #require(
                RenderHarness.renderLocalized(
                    tourState(size: size, isSaving: true).dynamicTypeSize(.accessibility3),
                    locale: locale,
                    width: size.width,
                    height: size.height
                )
            )
            #expect(pending.hasVisibleContent, "\(locale.rawValue)")
            let snapshot = try #require(
                RenderHarness.renderLocalized(
                    tourState(size: size, saveFailed: true),
                    locale: locale,
                    width: size.width,
                    height: size.height
                )
            )
            #expect(snapshot.pixelSize == size)
            #expect(snapshot.hasVisibleContent, "\(locale.rawValue)")
        }
    }

    @Test("landscape onboarding is shorter than its stacked composition")
    func tourLandscapeIsShorter() {
        let horizontal = fittedHeight(
            tour(size: CGSize(width: 844, height: 390)).dynamicTypeSize(.large),
            width: 844
        )
        let stacked = fittedHeight(
            tour(size: CGSize(width: 844, height: 844)).dynamicTypeSize(.large),
            width: 844
        )
        #expect(horizontal > 0)
        #expect(stacked > 0)
        #expect(horizontal < stacked)
    }

    @Test("viewport container wrappers render at landscape phone dimensions")
    func wrappersRenderInLandscape() throws {
        let size = CGSize(width: 844, height: 390)
        let session = SessionStore(persistence: InMemorySessionPersistence())
        let loginSnapshot = try #require(
            RenderHarness.render(
                LoginView()
                    .environment(session)
                    .frame(width: size.width, height: size.height),
                width: size.width,
                height: size.height
            )
        )
        let tourSnapshot = try #require(
            RenderHarness.render(
                WelcomeTourView(onFinish: {})
                    .frame(width: size.width, height: size.height),
                width: size.width,
                height: size.height
            )
        )
        #expect(loginSnapshot.pixelSize == size)
        #expect(tourSnapshot.pixelSize == size)
        #expect(loginSnapshot.hasVisibleContent)
        #expect(tourSnapshot.hasVisibleContent)
    }
}

@Suite("Account sign-out confirmation")
@MainActor
struct AccountSignOutConfirmationTests {
    @Test("sign-out requires an explicit confirmation from the requesting client")
    func clientFencedConfirmation() throws {
        let url = try #require(URL(string: "http://mariner.test:7797"))
        let active = MarinerClient(baseURL: url, token: "active")
        let replacement = MarinerClient(baseURL: url, token: "replacement")
        var confirmation = AccountSignOutConfirmation()
        #expect(!confirmation.isPresented)
        let unrequestedConfirm = confirmation.confirm(for: active)
        #expect(!unrequestedConfirm)

        confirmation.request(for: active)
        #expect(confirmation.isPresented)
        let replacementConfirm = confirmation.confirm(for: replacement)
        #expect(!replacementConfirm)
        #expect(!confirmation.isPresented)
        let afterMismatchConfirm = confirmation.confirm(for: active)
        #expect(!afterMismatchConfirm)

        confirmation.request(for: active)
        confirmation.cancel()
        #expect(!confirmation.isPresented)
        let cancelledConfirm = confirmation.confirm(for: active)
        #expect(!cancelledConfirm)

        confirmation.request(for: active)
        let confirmed = confirmation.confirm(for: active)
        #expect(confirmed)
        #expect(!confirmation.isPresented)
        let repeatedConfirm = confirmation.confirm(for: active)
        #expect(!repeatedConfirm)
    }

    @Test("sign-out keeps downloads on this device for the same account and server")
    func localizedSignOutCopy() {
        let english = AppStrings.forLocale(.en)
        let message = english.account.signOutConfirmDeviceMessage
        #expect(message.contains("Saved downloads stay on this device"))
        #expect(message.contains("only when you sign in with the same account on this server"))
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            #expect(
                !strings.account.signOutConfirmTitle
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(locale.rawValue)"
            )
            #expect(!strings.account.signOutConfirmDeviceMessage.contains("Mac"))
            #expect(strings.account.signOutConfirmAction == strings.account.signOut)
            #expect(
                !strings.collections.cancel
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(locale.rawValue)"
            )
            #expect(
                strings.account.signOutConfirmDeviceMessage
                    .localizedCaseInsensitiveContains(strings.downloads.title),
                "\(locale.rawValue)"
            )
        }
    }
}
