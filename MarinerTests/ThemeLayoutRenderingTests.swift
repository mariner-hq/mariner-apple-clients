import MarinerKit
import SwiftUI
import Testing
@testable import Mariner

@Suite("Theme layout rendering smoke")
@MainActor
struct ThemeLayoutRenderingTests {
    private func snapshot(
        layout: ThemeLayout,
        showRatingText: Bool = true
    ) -> ThemeSnapshot {
        ThemeSnapshot(
            id: "test-theme",
            name: "Test Theme",
            colorScheme: "dark",
            layout: layout,
            capabilities: ThemeCapabilities(showRatingText: showRatingText),
            tokens: [:]
        )
    }

    private func renderedSize<V: View>(_ view: V, width: CGFloat, height: CGFloat) -> CGSize? {
        let renderer = ImageRenderer(content: view.frame(width: width, height: height))
        renderer.scale = 1
        return renderer.uiImage?.size
    }

    @Test("landscape compact cards render under theme layout environment")
    func cardsRenderWithLayout() {
        let layout = ThemeLayout(
            density: "compact",
            content: "boxed",
            cards: "landscape",
            motion: "reduced",
            chrome: "flat",
            focus: "bold"
        )
        let theme = snapshot(layout: layout)
        let card = PosterCardView(
            data: PosterCardData(
                id: "item-1",
                title: "The Lighthouse",
                subtitle: "2026",
                artPath: nil,
                aspect: 2.0 / 3.0,
                progress: 0.4
            ),
            client: MarinerClient(baseURL: URL(fileURLWithPath: "/"))
        )
        .padding()
        .marinerThemeContext(theme)
        .modifier(MarinerTypeScaleModifier())
        let size = renderedSize(card, width: 390, height: 260)
        #expect(size != nil)
        #expect((size?.width ?? 0) == 390)
    }

    @Test("spotlight renders for cinema and simple hero roles")
    func spotlightRendersForHeroRoles() {
        let client = MarinerClient(baseURL: URL(fileURLWithPath: "/"))
        for hero in ["cinema", "simple"] {
            let theme = snapshot(layout: ThemeLayout(density: "spacious", hero: hero))
            let view = SpotlightCardView(
                label: "Featured",
                title: "Deep Water",
                subtitle: "Drama",
                overview: "A calm maritime story.",
                artPath: nil,
                progress: 0.25,
                client: client
            )
            .marinerThemeContext(theme)
            let size = renderedSize(view, width: 390, height: 420)
            #expect(size != nil)
            #expect((size?.width ?? 0) == 390)
        }
    }

    @Test("flat chrome detail header and focused field render with bold layout")
    func detailAndFieldRenderWithLayout() {
        let layout = ThemeLayout(
            density: "comfortable",
            content: "boxed",
            hero: "none",
            motion: "reduced",
            chrome: "flat",
            focus: "bold",
            typeScale: "large"
        )
        let theme = snapshot(layout: layout, showRatingText: false)
        let client = MarinerClient(baseURL: URL(fileURLWithPath: "/"))
        let view = VStack(alignment: .leading, spacing: 16) {
            DetailHeroView(
                title: "Deep Water",
                eyebrow: "Film",
                metadata: ["2026", "PG-13"],
                overview: "A calm maritime story.",
                client: client
            )
            DetailSectionView(title: "Details") {
                DetailCardView {
                    DetailInfoRow(label: "Studio", value: "Mariner")
                }
            }
            MarinerField(label: "Server") {
                TextField("http://localhost:7797", text: .constant("http://localhost:7797"))
            }
        }
        .padding()
        .marinerThemeContext(theme)
        .modifier(MarinerTypeScaleModifier())
        let size = renderedSize(view, width: 390, height: 620)
        #expect(size != nil)
        #expect((size?.width ?? 0) == 390)
    }
}
