import Foundation
import MarinerKit
import SwiftUI
import Testing
import UIKit
@testable import Mariner

@Suite("Accessibility rendering")
@MainActor
struct AccessibilityRenderingTests {
    @Test("settings rows distinguish selected state visually and via labels")
    func settingsRowSelectedState() throws {
        func row(selected: Bool) -> some View {
            SettingsChoiceRow(
                title: "English",
                description: AppStrings.english.preferences.matchDevice,
                isSelected: selected,
                isBusy: false,
                action: {}
            )
            .padding(20)
            .background(MarinerPalette.background)
        }

        let unselected = try #require(
            RenderHarness.withLocale(.en) {
                RenderHarness.render(row(selected: false), width: 390, height: 100)
            }
        )
        let selected = try #require(
            RenderHarness.withLocale(.en) {
                RenderHarness.render(row(selected: true), width: 390, height: 100)
            }
        )
        #expect(unselected.hasVisibleContent)
        #expect(selected.hasVisibleContent)
        #expect(unselected.pixelSize == selected.pixelSize)
        #expect(unselected.sha256 != selected.sha256)

        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            let label = catalog.selected("English")
            #expect(label.contains("English"), "\(locale.rawValue)")
            #expect(label != "English", "\(locale.rawValue)")
        }
    }

    @Test("favorite and load-more controls distinguish their action states")
    func actionControlStates() throws {
        let controls: [RenderSnapshot] = try RenderHarness.withLocale(.en) {
            let add = try #require(
                RenderHarness.render(
                    FavoriteButton(isFavorite: false, isUpdating: false, action: {})
                        .padding(12)
                        .background(MarinerPalette.background),
                    width: 220,
                    height: 72
                )
            )
            let remove = try #require(
                RenderHarness.render(
                    FavoriteButton(isFavorite: true, isUpdating: false, action: {})
                        .padding(12)
                        .background(MarinerPalette.background),
                    width: 220,
                    height: 72
                )
            )
            let loadMore = try #require(
                RenderHarness.render(
                    MarinerPageFooter(state: .failed("Offline"), action: {})
                        .padding(12)
                        .background(MarinerPalette.background),
                    width: 220,
                    height: 72
                )
            )
            let loading = try #require(
                RenderHarness.render(
                    MarinerPageFooter(state: .automatic(UUID(), isLoading: true), action: {})
                        .padding(12)
                        .background(MarinerPalette.background),
                    width: 220,
                    height: 72
                )
            )
            return [add, remove, loadMore, loading]
        }
        for snapshot in controls {
            #expect(snapshot.hasVisibleContent)
            #expect(snapshot.pixelSize == CGSize(width: 220, height: 72))
        }
        #expect(controls[0].sha256 != controls[1].sha256)
        #expect(controls[2].sha256 != controls[3].sha256)

        let strings = AppStrings.english
        let labels = [
            strings.common.addFavorite,
            strings.common.removeFavorite,
            strings.common.loadMore,
            strings.common.loadingMore,
        ]
        #expect(Set(labels).count == labels.count)
        #expect(labels.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    @Test("label helpers keep item names and state in every locale")
    func localizedLabelHelpers() {
        for locale in AppLocale.allCases {
            let catalog = AppStrings.forLocale(locale)
            #expect(catalog.playNamed("Arrival").contains("Arrival"), "\(locale.rawValue)")
            #expect(catalog.selected("English").contains("English"), "\(locale.rawValue)")
            #expect(catalog.welcome("Ada").contains("Ada"), "\(locale.rawValue)")
            #expect(!catalog.player.seek.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!catalog.player.closePlayer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!catalog.preferences.reset.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!catalog.common.addFavorite.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!catalog.common.removeFavorite.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!catalog.login.signInHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!catalog.account.avatarInitials.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!catalog.account.avatarTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!catalog.browse.sortTitles.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @Test("provider logos are bundled and have localized alt text")
    func providerLogosBundled() {
        let assets = [
            "ProviderTMDb",
            "ProviderTVDB",
            "ProviderTVmaze",
            "ProviderSubDL",
            "ProviderMusicBrainz",
            "ProviderWikipedia",
        ]
        for asset in assets {
            let image = UIImage(named: asset)
            #expect(image != nil, "\(asset) should be bundled")
            #expect((image?.size.width ?? 0) > 0 && (image?.size.height ?? 0) > 0, "\(asset) size")
        }
        for locale in AppLocale.allCases {
            let meta = AppStrings.forLocale(locale).meta
            let alts = [
                meta.tmdbLogoAlt,
                meta.tvdbLogoAlt,
                meta.tvmazeLogoAlt,
                meta.subdlLogoAlt,
                meta.musicbrainzLogoAlt,
                meta.wikipediaLogoAlt,
            ]
            for alt in alts {
                #expect(!alt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale.rawValue)")
            }
        }
    }
}
