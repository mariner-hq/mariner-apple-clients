import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import Mariner
import UIKit

private struct RepresentativeScreen: View {
    let client: MarinerClient

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(strings.tabs.home)
                .font(MarinerTypography.screenTitle)
                .foregroundStyle(MarinerPalette.textFoam)
            MarinerMessageView(
                title: strings.home.noLibrariesTitle,
                message: strings.home.noLibrariesMessage,
                actionTitle: strings.common.tryAgain,
                action: {}
            )
            DetailCardView {
                VStack(alignment: .leading, spacing: 8) {
                    DetailInfoRow(label: strings.more.about, value: strings.meta.aboutTitle)
                    Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
                    DetailInfoRow(label: strings.more.roadmap, value: strings.meta.roadmapTitle)
                }
            }
            HStack(spacing: 12) {
                PosterCardView(
                    data: PosterCardData(
                        id: "m1",
                        title: strings.more.favorites,
                        subtitle: "2024",
                        artPath: nil,
                        aspect: 2.0 / 3.0,
                        progress: 0.4
                    ),
                    client: client
                )
                .frame(width: 120)
                VStack(alignment: .leading, spacing: 10) {
                    FavoriteButton(isFavorite: true, isUpdating: false, action: {})
                    MarinerPageFooter(state: .failed(strings.errors.requestRejected), action: {})
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)
    }
}

@Suite("Snapshot regression")
@MainActor
struct SnapshotRegressionTests {
    private let client = MarinerClient(baseURL: URL(string: "http://mariner.test:7797")!)

    @MainActor
    @discardableResult
    private func expectStableSnapshot<V: View>(
        _ view: V,
        width: CGFloat,
        height: CGFloat,
        label: String
    ) throws -> RenderSnapshot {
        let first = try #require(
            RenderHarness.render(view, width: width, height: height),
            "\(label) should render"
        )
        let second = try #require(
            RenderHarness.render(view, width: width, height: height),
            "\(label) should render repeatedly"
        )
        #expect(first.pixelSize == CGSize(width: width, height: height), "\(label) dimensions")
        #expect(first.pixelWidth == Int(width), "\(label) pixel width")
        #expect(first.pixelHeight == Int(height), "\(label) pixel height")
        #expect(first.hasVisibleContent, "\(label) should paint non-empty content")
        #expect(!first.pngData.isEmpty, "\(label) PNG bytes")
        #expect(first.sha256 == second.sha256, "\(label) should be deterministic")
        return first
    }

    @Test("English and Arabic RTL login screens render with stable dimensions")
    func loginScreensLocalized() throws {
        let session = SessionStore(persistence: InMemorySessionPersistence())
        // ImageRenderer skips scroll view contents. Snapshot the actual
        // content, while XCUITest exercises scrolling and UIKit input.
        let login = LoginContent()
            .environment(session)
            .background(MarinerPalette.background)

        func snapshot(_ locale: AppLocale) throws -> RenderSnapshot {
            let first = try expectStableSnapshot(
                RenderHarness.localized(login, locale: locale),
                width: 390, height: 844, label: "Login \(locale.rawValue)"
            )
            Attachment.record(first.pngData, named: "login-\(locale.rawValue).png")
            return first
        }
        let english = try snapshot(.en)
        let arabic = try snapshot(.ar)
        #expect(english.pixelSize == arabic.pixelSize)
        #expect(english.hasVisibleContent)
        #expect(arabic.hasVisibleContent)
        #expect(english.sha256 != arabic.sha256)
    }

    @Test("English and Arabic RTL representative screens render with stable dimensions")
    func representativeScreenLocalized() throws {
        let screen = RepresentativeScreen(client: client)

        let english = try RenderHarness.withLocale(.en) {
            try expectStableSnapshot(
                RenderHarness.localized(screen, locale: .en),
                width: 390,
                height: 844,
                label: "English representative screen"
            )
        }
        let arabic = try RenderHarness.withLocale(.ar) {
            try expectStableSnapshot(
                RenderHarness.localized(screen, locale: .ar),
                width: 390,
                height: 844,
                label: "Arabic representative screen"
            )
        }
        #expect(english.pixelSize == arabic.pixelSize)
        #expect(english.hasVisibleContent)
        #expect(arabic.hasVisibleContent)
        #expect(english.sha256 != arabic.sha256)
    }

    @Test("shared chrome and card components render in English and Arabic")
    func sharedComponentsLocalized() throws {
        let englishStrings = AppStrings.english
        let arabicStrings = AppStrings.arabic

        func message(_ catalog: AppStrings) -> some View {
            MarinerMessageView(
                title: catalog.home.couldNotLoad,
                message: catalog.home.noLibrariesMessage,
                actionTitle: catalog.common.tryAgain,
                action: {}
            )
            .frame(maxWidth: .infinity)
            .background(MarinerPalette.background)
        }

        let enMessage = try expectStableSnapshot(
            message(englishStrings),
            width: 390,
            height: 360,
            label: "English message"
        )
        let arMessage = try expectStableSnapshot(
            RenderHarness.localized(message(arabicStrings), locale: .ar),
            width: 390,
            height: 360,
            label: "Arabic message"
        )
        #expect(enMessage.sha256 != arMessage.sha256)

        let enRow = try expectStableSnapshot(
            SettingsChoiceRow(
                title: "English",
                description: englishStrings.preferences.matchDevice,
                isSelected: true,
                isBusy: false,
                action: {}
            )
            .padding(20)
            .background(MarinerPalette.background),
            width: 390,
            height: 120,
            label: "English settings row"
        )
        let arRow = try expectStableSnapshot(
            RenderHarness.localized(
                SettingsChoiceRow(
                    title: arabicStrings.preferences.language,
                    description: arabicStrings.preferences.matchDevice,
                    isSelected: true,
                    isBusy: false,
                    action: {}
                ),
                locale: .ar
            )
            .padding(20)
            .background(MarinerPalette.background),
            width: 390,
            height: 120,
            label: "Arabic settings row"
        )
        #expect(enRow.sha256 != arRow.sha256)

        let poster = PosterCardView(
            data: PosterCardData(
                id: "m1",
                title: arabicStrings.more.favorites,
                subtitle: "2024",
                artPath: nil,
                aspect: 2.0 / 3.0,
                progress: 0.4
            ),
            client: client
        )
        .frame(width: 132)
        .background(MarinerPalette.background)
        let enPoster = try expectStableSnapshot(
            poster,
            width: 132,
            height: 250,
            label: "English poster card"
        )
        let arPoster = try expectStableSnapshot(
            RenderHarness.localized(poster, locale: .ar),
            width: 132,
            height: 250,
            label: "Arabic poster card"
        )
        #expect(enPoster.sha256 != arPoster.sha256)

        let wide = WideCardView(
            item: MediaItem(
                id: "m1",
                libraryId: "lib",
                title: arabicStrings.more.favorites,
                year: 2024,
                overview: arabicStrings.home.noLibrariesMessage,
                positionSeconds: 900,
                durationSeconds: 7200,
                contentRating: "PG-13",
                favorited: false
            ),
            client: client
        )
        .background(MarinerPalette.background)
        let enWide = try expectStableSnapshot(
            wide,
            width: 280,
            height: 250,
            label: "English wide card"
        )
        let arWide = try expectStableSnapshot(
            RenderHarness.localized(wide, locale: .ar),
            width: 280,
            height: 250,
            label: "Arabic wide card"
        )
        #expect(enWide.sha256 != arWide.sha256)

        let hero = DetailHeroView(
            title: arabicStrings.home.featured,
            eyebrow: arabicStrings.common.tv,
            metadata: ["2024", "PG-13"],
            overview: arabicStrings.home.noLibrariesMessage,
            client: client
        )
        .background(MarinerPalette.background)
        let enHero = try expectStableSnapshot(
            hero,
            width: 390,
            height: 520,
            label: "English detail hero"
        )
        let arHero = try expectStableSnapshot(
            RenderHarness.localized(hero, locale: .ar),
            width: 390,
            height: 520,
            label: "Arabic detail hero"
        )
        #expect(enHero.sha256 != arHero.sha256)
    }

    @Test("RTL layout mirrors shared cards without changing their dimensions")
    func rtlMirrorsSharedLayout() throws {
        let row = DetailCardView {
            DetailInfoRow(label: "Runtime", value: "1h 52m")
            Divider().overlay(MarinerPalette.outlineVariant.opacity(0.35))
            DetailInfoRow(label: "Rating", value: "PG-13")
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(MarinerPalette.background)

        let english = try RenderHarness.withLocale(.en) {
            try expectStableSnapshot(
                row.environment(\.layoutDirection, .leftToRight),
                width: 320,
                height: 160,
                label: "LTR detail card"
            )
        }
        let mirrored = try expectStableSnapshot(
            row.environment(\.layoutDirection, .rightToLeft),
            width: 320,
            height: 160,
            label: "RTL detail card"
        )
        #expect(english.pixelSize == mirrored.pixelSize)
        #expect(english.hasVisibleContent)
        #expect(mirrored.hasVisibleContent)
        #expect(english.sha256 != mirrored.sha256)
    }

    @Test("GeometryReader components and flow layouts render content")
    func geometryAndFlowComponents() throws {
        let progress = ProgressLine(value: 0.65)
            .frame(width: 200)
            .padding(20)
            .background(MarinerPalette.background)
        _ = try expectStableSnapshot(
            progress,
            width: 240,
            height: 40,
            label: "progress line"
        )

        let avatar = InitialsAvatarView(initials: "ع")
            .frame(width: 64, height: 64)
            .padding(12)
            .background(MarinerPalette.background)
        _ = try expectStableSnapshot(
            avatar,
            width: 88,
            height: 88,
            label: "initials avatar"
        )

        let chips = FlowLayout(spacing: 8) {
            ForEach(["Drama", "Science Fiction", "Arabic"], id: \.self) { label in
                TagChipView(text: label)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MarinerPalette.background)
        _ = try expectStableSnapshot(
            RenderHarness.localized(chips, locale: .ar),
            width: 280,
            height: 120,
            label: "RTL flow chips"
        )
    }
}
