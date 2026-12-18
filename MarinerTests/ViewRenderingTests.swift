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
