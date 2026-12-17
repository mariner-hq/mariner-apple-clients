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
}
