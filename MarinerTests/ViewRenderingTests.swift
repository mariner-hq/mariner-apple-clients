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

        let discovery = SearchPresentation(
            hasQuery: false,
            isCurrent: false,
            results: nil,
            errorMessage: nil
        )
        #expect(discovery == .discovery)
        #expect(!discovery.isStandaloneState)

        let pending = SearchPresentation(
            hasQuery: true,
            isCurrent: false,
            results: peopleSearch,
            errorMessage: "stale"
        )
        #expect(pending == .loading)
        #expect(pending.isStandaloneState)

        let searchFailed = SearchPresentation(
            hasQuery: true,
            isCurrent: true,
            results: nil,
            errorMessage: "Offline"
        )
        #expect(searchFailed == .failed("Offline"))
        #expect(searchFailed.isStandaloneState)

        let staleEmpty = SearchPresentation(
            hasQuery: true,
            isCurrent: true,
            results: emptySearch,
            errorMessage: "Offline"
        )
        #expect(staleEmpty == .failed("Offline"))

        let searchEmpty = SearchPresentation(
            hasQuery: true,
            isCurrent: true,
            results: emptySearch,
            errorMessage: nil
        )
        #expect(searchEmpty == .empty(emptySearch))
        #expect(searchEmpty.isStandaloneState)

        let searchResults = SearchPresentation(
            hasQuery: true,
            isCurrent: true,
            results: peopleSearch,
            errorMessage: "Refresh failed"
        )
        #expect(searchResults == .results(peopleSearch))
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
