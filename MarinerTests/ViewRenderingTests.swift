import MarinerKit
import SwiftUI
import Testing
@testable import Mariner

@Suite("View rendering smoke")
@MainActor
struct ViewRenderingTests {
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
}

@Suite("Responsive auth and onboarding rendering")
@MainActor
struct ResponsiveAuthRenderingTests {
    private func login(
        viewport: MarinerViewport,
        locale: AppLocale = .en
    ) -> some View {
        LoginContent()
            .environment(SessionStore(persistence: InMemorySessionPersistence()))
            .environment(\.marinerViewport, viewport)
            .background(MarinerPalette.background)
    }

    private func tour(viewport: MarinerViewport) -> some View {
        WelcomeTourContent(onFinish: {})
            .environment(\.marinerViewport, viewport)
            .background(MarinerPalette.background)
    }

    @Test("login composes for portrait, short landscape and resized iPad widths")
    func loginAdaptsToViewport() throws {
        let viewports: [MarinerViewport] = [
            MarinerViewport(size: CGSize(width: 390, height: 844)),
            MarinerViewport(size: CGSize(width: 844, height: 390)),
            MarinerViewport(size: CGSize(width: 667, height: 375)),
            MarinerViewport(size: CGSize(width: 320, height: 568)),
            MarinerViewport(size: CGSize(width: 1194, height: 834)),
            MarinerViewport(size: CGSize(width: 678, height: 890)),
            MarinerViewport(
                size: CGSize(width: 844, height: 390),
                safeAreaInsets: MarinerViewportInsets(top: 0, leading: 47, bottom: 21, trailing: 47)
            ),
        ]
        for viewport in viewports {
            let snapshot = try #require(
                RenderHarness.renderLocalized(
                    login(viewport: viewport),
                    locale: .en,
                    width: viewport.width,
                    height: viewport.height
                )
            )
            #expect(snapshot.pixelSize == viewport.size)
            #expect(snapshot.hasVisibleContent)
        }
    }

    @Test("horizontal landscape login is materially shorter than stacked portrait")
    func loginLandscapeIsShorter() {
        let landscapeViewport = MarinerViewport(size: CGSize(width: 844, height: 390))
        let stackedViewport = MarinerViewport(size: CGSize(width: 844, height: 844))

        func height(_ viewport: MarinerViewport) -> CGFloat {
            RenderHarness.fittedHeight(
                LoginContent()
                    .environment(SessionStore(persistence: InMemorySessionPersistence()))
                    .environment(\.marinerViewport, viewport)
                    .background(MarinerPalette.background)
                    .dynamicTypeSize(.large),
                width: 844
            )
        }
        let horizontal = height(landscapeViewport)
        let stacked = height(stackedViewport)
        #expect(horizontal > 0)
        #expect(stacked > 0)
        #expect(horizontal < stacked - 80)
    }

    @Test("landscape login mirrors Arabic RTL and keeps identical bounds")
    func loginLandscapeRTL() throws {
        let viewport = MarinerViewport(size: CGSize(width: 844, height: 390))
        let english = try #require(
            RenderHarness.renderLocalized(login(viewport: viewport), locale: .en, width: 844, height: 390)
        )
        let arabic = try #require(
            RenderHarness.renderLocalized(login(viewport: viewport), locale: .ar, width: 844, height: 390)
        )
        #expect(english.pixelSize == CGSize(width: 844, height: 390))
        #expect(arabic.pixelSize == english.pixelSize)
        #expect(english.hasVisibleContent)
        #expect(arabic.hasVisibleContent)
        #expect(english.sha256 != arabic.sha256)
    }

    @Test("Easy Reading raises the landscape login floor without clamping larger text")
    func loginEasyReadingFloor() {
        let viewport = MarinerViewport(size: CGSize(width: 844, height: 390))
        func height(size: DynamicTypeSize, easyReading: Bool) -> CGFloat {
            RenderHarness.fittedHeight(
                LoginContent()
                    .environment(SessionStore(persistence: InMemorySessionPersistence()))
                    .environment(\.marinerViewport, viewport)
                    .background(MarinerPalette.background)
                    .modifier(EasyReadingModifier(enabled: easyReading))
                    .dynamicTypeSize(size),
                width: 844
            )
        }
        let largePlain = height(size: .large, easyReading: false)
        let largeEasy = height(size: .large, easyReading: true)
        let xxLargePlain = height(size: .xxLarge, easyReading: false)
        let accessibilityPlain = height(size: .accessibility3, easyReading: false)
        let accessibilityEasy = height(size: .accessibility3, easyReading: true)
        #expect(largePlain > 0)
        #expect(abs(largeEasy - xxLargePlain) < 0.5)
        #expect(largeEasy > largePlain)
        #expect(abs(accessibilityEasy - accessibilityPlain) < 0.5)
    }

    @Test("large Dynamic Type renders both auth surfaces at landscape sizes")
    func landscapeAccessibilityRendering() throws {
        let viewport = MarinerViewport(size: CGSize(width: 844, height: 390))
        for locale in [AppLocale.en, .ar] {
            let loginSnapshot = try #require(
                RenderHarness.renderLocalized(
                    login(viewport: viewport).dynamicTypeSize(.accessibility5),
                    locale: locale,
                    width: 844,
                    height: 390
                )
            )
            #expect(loginSnapshot.pixelSize == CGSize(width: 844, height: 390))
            #expect(loginSnapshot.hasVisibleContent)
        }
        let tourSnapshot = try #require(
            RenderHarness.render(
                tour(viewport: viewport)
                    .dynamicTypeSize(.accessibility5),
                width: 844,
                height: 390
            )
        )
        #expect(tourSnapshot.pixelSize == CGSize(width: 844, height: 390))
        #expect(tourSnapshot.hasVisibleContent)
    }

    @Test("onboarding tour composes for portrait, landscape phone and wide iPad")
    func tourAdaptsToViewport() throws {
        let viewports: [MarinerViewport] = [
            MarinerViewport(size: CGSize(width: 390, height: 844)),
            MarinerViewport(size: CGSize(width: 844, height: 390)),
            MarinerViewport(size: CGSize(width: 667, height: 375)),
            MarinerViewport(size: CGSize(width: 1194, height: 834)),
            MarinerViewport(size: CGSize(width: 678, height: 890)),
        ]
        for viewport in viewports {
            let snapshot = try #require(
                RenderHarness.renderLocalized(
                    tour(viewport: viewport),
                    locale: .en,
                    width: viewport.width,
                    height: viewport.height
                )
            )
            #expect(snapshot.pixelSize == viewport.size)
            #expect(snapshot.hasVisibleContent)
        }

        let arabicLandscape = try #require(
            RenderHarness.renderLocalized(
                tour(viewport: MarinerViewport(size: CGSize(width: 844, height: 390))),
                locale: .ar,
                width: 844,
                height: 390
            )
        )
        #expect(arabicLandscape.pixelSize == CGSize(width: 844, height: 390))
        #expect(arabicLandscape.hasVisibleContent)
    }

    @Test("landscape onboarding is shorter than its stacked composition")
    func tourLandscapeIsShorter() {
        func height(_ viewport: MarinerViewport) -> CGFloat {
            RenderHarness.fittedHeight(
                WelcomeTourContent(onFinish: {})
                    .environment(\.marinerViewport, viewport)
                    .background(MarinerPalette.background)
                    .dynamicTypeSize(.large),
                width: 844
            )
        }
        let horizontal = height(MarinerViewport(size: CGSize(width: 844, height: 390)))
        let stacked = height(MarinerViewport(size: CGSize(width: 844, height: 844)))
        #expect(horizontal > 0)
        #expect(stacked > 0)
        #expect(horizontal < stacked)
    }

    @Test("viewport container wrappers render at landscape phone dimensions")
    func wrappersRenderInLandscape() throws {
        let session = SessionStore(persistence: InMemorySessionPersistence())
        let loginSnapshot = try #require(
            RenderHarness.render(
                LoginView()
                    .environment(session)
                    .frame(width: 844, height: 390),
                width: 844,
                height: 390
            )
        )
        #expect(loginSnapshot.pixelSize == CGSize(width: 844, height: 390))

        let tourSnapshot = try #require(
            RenderHarness.render(
                WelcomeTourView(onFinish: {})
                    .frame(width: 844, height: 390),
                width: 844,
                height: 390
            )
        )
        #expect(tourSnapshot.pixelSize == CGSize(width: 844, height: 390))
        #expect(loginSnapshot.hasVisibleContent)
        #expect(tourSnapshot.hasVisibleContent)
    }
}
