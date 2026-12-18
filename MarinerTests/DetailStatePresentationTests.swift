import MarinerKit
import Testing
@testable import Mariner

@Suite("Detail state presentation")
@MainActor
struct DetailStatePresentationTests {
    private func item(_ id: String) -> MediaItem {
        MediaItem(id: id, libraryId: "lib", title: "Film")
    }

    private func show(_ id: String) -> ShowDetail {
        ShowDetail(show: Show(id: id, libraryId: "lib", title: "Show"))
    }

    private func season(_ id: String) -> SeasonDetail {
        SeasonDetail(
            season: Season(id: id, showId: "s1", seasonNumber: 1),
            show: ShowSummary(id: "s1", title: "Show")
        )
    }

    @Test("item detail reserves standalone states for loading and initial failure")
    func itemPresentation() {
        let loading = ItemDetailPresentation(state: .idle)
        #expect(loading == .loading)
        #expect(loading.isStandaloneState)
        #expect(ItemDetailPresentation(state: .loading).isStandaloneState)

        let failed = ItemDetailPresentation(state: .failed("Offline"))
        #expect(failed == .failed("Offline"))
        #expect(failed.isStandaloneState)

        let loaded = ItemDetailPresentation(state: .loaded(item("m1")))
        #expect(loaded == .loaded(item("m1")))
        #expect(!loaded.isStandaloneState)
    }

    @Test("show detail reserves standalone states for loading and initial failure")
    func showPresentation() {
        let loading = ShowDetailPresentation(state: .idle)
        #expect(loading == .loading)
        #expect(loading.isStandaloneState)
        #expect(ShowDetailPresentation(state: .loading).isStandaloneState)

        let failed = ShowDetailPresentation(state: .failed("Offline"))
        #expect(failed == .failed("Offline"))
        #expect(failed.isStandaloneState)

        let loaded = ShowDetailPresentation(state: .loaded(show("s1")))
        #expect(loaded == .loaded(show("s1")))
        #expect(!loaded.isStandaloneState)
    }

    @Test("season detail reserves standalone states for loading and initial failure")
    func seasonPresentation() {
        let loading = SeasonDetailPresentation(state: .idle)
        #expect(loading == .loading)
        #expect(loading.isStandaloneState)
        #expect(SeasonDetailPresentation(state: .loading).isStandaloneState)

        let failed = SeasonDetailPresentation(state: .failed("Offline"))
        #expect(failed == .failed("Offline"))
        #expect(failed.isStandaloneState)

        let loaded = SeasonDetailPresentation(state: .loaded(season("sea1")))
        #expect(loaded == .loaded(season("sea1")))
        #expect(!loaded.isStandaloneState)
    }
}
