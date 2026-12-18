import MarinerKit
import SwiftUI
import Testing
import UIKit
@testable import Mariner

@Suite("Theme layout rendering smoke")
@MainActor
struct ThemeLayoutRenderingTests {
    private struct AppearanceProbe: View {
        @MarinerStrings private var strings

        var body: some View {
            Text(strings.tabs.home)
                .foregroundStyle(MarinerPalette.textFoam)
                .frame(width: 180, height: 60)
                .background(MarinerPalette.background)
        }
    }

    @Test("The same view renders the palette and language supplied by its environment")
    func scopedAppearance() throws {
        let view = AppearanceProbe()
        let baseline = ThemeSnapshot.marinerDark
        let variant = ThemeSnapshot(
            id: baseline.id, name: baseline.name, colorScheme: baseline.colorScheme,
            layout: baseline.layout, capabilities: baseline.capabilities, tokens: ["background": "#123456"]
        )
        func render(_ theme: ThemeSnapshot, _ locale: AppLocale) throws -> Data {
            let content = view.marinerThemeContext(theme)
                .environment(\.locale, Locale(identifier: locale.rawValue))
            return try #require(ImageRenderer(content: content).uiImage?.pngData())
        }
        let initial = try render(baseline, .en)
        #expect(try render(variant, .en) != initial)
        #expect(try render(baseline, .fr) != initial)
        #expect(try render(baseline, .en) == initial)
    }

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
    func spotlightRendersForHeroRoles() throws {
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
                client: client,
                destination: .item("movie"),
                playableID: "movie"
            )
            .marinerThemeContext(theme)
            func render(_ size: DynamicTypeSize) throws -> UIImage {
                let content = view
                    .environment(\.dynamicTypeSize, size)
                    .frame(width: 375)
                    .background(MarinerPalette.background)
                return try #require(ImageRenderer(content: content).uiImage)
            }
            let standard = try render(.large)
            let accessible = try render(.accessibility3)
            #expect(standard.size.width == 375)
            #expect(accessible.size.width == standard.size.width)
            #expect(accessible.size.height > standard.size.height + 44)
            let png = try #require(accessible.pngData())
            Attachment.record(png, named: "\(hero)-accessible.png")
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
