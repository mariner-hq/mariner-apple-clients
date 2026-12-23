import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import Mariner
import UIKit

private struct DynamicTypeSizeProbe: View {
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Text(label)
            .font(MarinerTypography.bodySemibold)
            .foregroundStyle(MarinerPalette.textFoam)
            .padding(12)
            .frame(width: 200, height: 56)
            .background(MarinerPalette.background)
    }

    private var label: String {
        switch size {
        case .large: "large"
        case .xxLarge: "xxLarge"
        case .accessibility3: "accessibility3"
        case .accessibility5: "accessibility5"
        default: "other"
        }
    }
}

@Suite("Dynamic Type rendering")
@MainActor
struct DynamicTypeRenderingTests {
    private let client = MarinerClient(baseURL: URL(string: "http://mariner.test:7797")!)

    private func probeSnapshot(
        size: DynamicTypeSize,
        easyReading: Bool
    ) throws -> RenderSnapshot {
        let probe = DynamicTypeSizeProbe()
            .modifier(EasyReadingModifier(enabled: easyReading))
            .dynamicTypeSize(size)
        return try #require(RenderHarness.render(probe, width: 240, height: 96))
    }

    @Test("Easy Reading raises the Dynamic Type floor without clamping larger sizes")
    func easyReadingFloor() throws {
        let largePlain = try probeSnapshot(size: .large, easyReading: false)
        let largeEasy = try probeSnapshot(size: .large, easyReading: true)
        let xxLargePlain = try probeSnapshot(size: .xxLarge, easyReading: false)
        let xxLargeEasy = try probeSnapshot(size: .xxLarge, easyReading: true)
        let accessibilityPlain = try probeSnapshot(size: .accessibility3, easyReading: false)
        let accessibilityEasy = try probeSnapshot(size: .accessibility3, easyReading: true)
        let largestPlain = try probeSnapshot(size: .accessibility5, easyReading: false)
        let largestEasy = try probeSnapshot(size: .accessibility5, easyReading: true)

        #expect(largePlain.sha256 != xxLargePlain.sha256)
        #expect(largeEasy.sha256 == xxLargePlain.sha256)
        #expect(xxLargeEasy.sha256 == xxLargePlain.sha256)
        #expect(accessibilityEasy.sha256 == accessibilityPlain.sha256)
        #expect(largestEasy.sha256 == largestPlain.sha256)
    }

    @Test("Easy Reading floors a real component and preserves accessibility sizes")
    func easyReadingOnMessageView() throws {
        let longMessage = String(repeating: "Add media on the server. ", count: 6)

        func message(size: DynamicTypeSize, easyReading: Bool) -> some View {
            MarinerMessageView(
                title: AppStrings.english.home.couldNotLoad,
                message: longMessage,
                actionTitle: AppStrings.english.common.tryAgain,
                action: {}
            )
            .frame(maxWidth: .infinity)
            .background(MarinerPalette.background)
            .modifier(EasyReadingModifier(enabled: easyReading))
            .dynamicTypeSize(size)
        }

        let largePlain = try #require(
            RenderHarness.render(message(size: .large, easyReading: false), width: 320, height: 600)
        )
        let floored = try #require(
            RenderHarness.render(message(size: .large, easyReading: true), width: 320, height: 600)
        )
        let xxLarge = try #require(
            RenderHarness.render(message(size: .xxLarge, easyReading: false), width: 320, height: 600)
        )
        #expect(largePlain.sha256 != xxLarge.sha256)
        #expect(floored.sha256 == xxLarge.sha256)

        let largestEasy = try #require(
            RenderHarness.render(message(size: .accessibility5, easyReading: true), width: 320, height: 600)
        )
        let largestPlain = try #require(
            RenderHarness.render(message(size: .accessibility5, easyReading: false), width: 320, height: 600)
        )
        #expect(largestEasy.sha256 == largestPlain.sha256)
        #expect(largestEasy.pixelSize == CGSize(width: 320, height: 600))
        #expect(largestEasy.hasVisibleContent)
    }

    @Test("original actions and active export grow for accessibility text in both directions",
          arguments: [AppLocale.en, .ar])
    func originalActionSizing(locale: AppLocale) {
        RenderHarness.withLocale(locale) {
            for exporting in [false, true] {
                let section = DownloadOriginalSectionView(
                    storedItem: nil, savedItem: nil, savedURL: nil,
                    transfer: nil, playbackValidation: .notChecked,
                    isStagingExport: exporting,
                    exportTransfer: exporting
                        ? DownloadLocalTransfer(phase: .saving, receivedBytes: 512, expectedBytes: 1024)
                        : nil,
                    exportErrorMessage: nil, title: "Interstellar",
                    onSave: {}, onCancelSave: { _ in }, onExport: {}, onCancelExport: {},
                    onViewDownloads: {}, onClose: {}
                )
                let view = RenderHarness.localized(section, locale: locale)
                    .modifier(EasyReadingModifier(enabled: true))
                for width: CGFloat in [300, 540] {
                    let normal = RenderHarness.fittedHeight(view.dynamicTypeSize(.large), width: width)
                    let large = RenderHarness.fittedHeight(view.dynamicTypeSize(.accessibility3), width: width)
                    #expect(normal >= 88)
                    #expect(large > normal)
                }
            }
        }
    }

    @Test("large Dynamic Type layouts render without clipping or crashing")
    func largeDynamicTypeLayoutsRender() throws {
        let session = SessionStore(persistence: InMemorySessionPersistence())
        let login = LoginView()
            .environment(session)
            .background(MarinerPalette.background)
            .dynamicTypeSize(.accessibility5)
        let loginSnapshot = try #require(
            RenderHarness.render(login, width: 390, height: 844)
        )
        #expect(loginSnapshot.pixelSize == CGSize(width: 390, height: 844))
        #expect(loginSnapshot.pixelWidth == 390)
        #expect(loginSnapshot.hasVisibleContent)

        let message = MarinerMessageView(
            title: AppStrings.english.home.couldNotLoad,
            message: AppStrings.english.home.noLibrariesMessage,
            actionTitle: AppStrings.english.common.tryAgain,
            action: {}
        )
        .frame(maxWidth: .infinity)
        .background(MarinerPalette.background)
        let largeMessage = try #require(
            RenderHarness.render(
                message.dynamicTypeSize(.large),
                width: 320,
                height: 640
            )
        )
        let messageSnapshot = try #require(
            RenderHarness.render(
                message.dynamicTypeSize(.accessibility5),
                width: 320,
                height: 640
            )
        )
        #expect(messageSnapshot.pixelSize == CGSize(width: 320, height: 640))
        #expect(messageSnapshot.hasVisibleContent)
        #expect(largeMessage.sha256 != messageSnapshot.sha256)

        let row = SettingsChoiceRow(
            title: AppStrings.english.preferences.language,
            description: AppStrings.english.preferences.matchDevice,
            isSelected: true,
            isBusy: false,
            action: {}
        )
        .padding(20)
        .background(MarinerPalette.background)
        .dynamicTypeSize(.accessibility5)
        let rowSnapshot = try #require(
            RenderHarness.render(row, width: 390, height: 220)
        )
        #expect(rowSnapshot.pixelSize == CGSize(width: 390, height: 220))
        #expect(rowSnapshot.hasVisibleContent)

        let poster = PosterCardView(
            data: PosterCardData(
                id: "m1",
                title: AppStrings.arabic.more.favorites,
                subtitle: "2024",
                artPath: nil,
                aspect: 2.0 / 3.0,
                progress: 0.4
            ),
            client: client
        )
        .frame(width: 132)
        .background(MarinerPalette.background)
        .dynamicTypeSize(.accessibility5)
        let posterSnapshot = try #require(
            RenderHarness.render(poster, width: 132, height: 320)
        )
        #expect(posterSnapshot.pixelSize == CGSize(width: 132, height: 320))
        #expect(posterSnapshot.hasVisibleContent)

        let hero = DetailHeroView(
            title: AppStrings.english.home.featured,
            eyebrow: AppStrings.english.common.tv,
            metadata: ["2024", "PG-13"],
            overview: AppStrings.english.home.noLibrariesMessage,
            client: client
        )
        .background(MarinerPalette.background)
        .dynamicTypeSize(.accessibility5)
        let heroSnapshot = try #require(
            RenderHarness.render(hero, width: 390, height: 640)
        )
        #expect(heroSnapshot.pixelSize == CGSize(width: 390, height: 640))
        #expect(heroSnapshot.hasVisibleContent)

        let avatar = InitialsAvatarView(initials: "AB")
            .frame(width: 64, height: 64)
            .padding(12)
            .background(MarinerPalette.background)
            .dynamicTypeSize(.accessibility5)
        let avatarSnapshot = try #require(
            RenderHarness.render(avatar, width: 88, height: 88)
        )
        #expect(avatarSnapshot.hasVisibleContent)

        let progress = ProgressLine(value: 0.55)
            .frame(width: 200)
            .padding(20)
            .background(MarinerPalette.background)
            .dynamicTypeSize(.accessibility5)
        let progressSnapshot = try #require(
            RenderHarness.render(progress, width: 240, height: 40)
        )
        #expect(progressSnapshot.hasVisibleContent)
    }

    @Test("wrapping text grows vertically at large Dynamic Type instead of clipping")
    func fittingHeightGrows() {
        let longMessage = String(repeating: "Add media on the server. ", count: 8)
        let message = MarinerMessageView(
            title: AppStrings.english.home.couldNotLoad,
            message: longMessage,
            actionTitle: AppStrings.english.common.tryAgain,
            action: {}
        )
        let messageLarge = RenderHarness.fittedHeight(
            message.dynamicTypeSize(.large),
            width: 320
        )
        let messageAccessibility = RenderHarness.fittedHeight(
            message.dynamicTypeSize(.accessibility5),
            width: 320
        )
        #expect(messageLarge > 0)
        #expect(messageAccessibility > messageLarge)

        let row = SettingsChoiceRow(
            title: AppStrings.english.preferences.language,
            description: longMessage,
            isSelected: false,
            isBusy: false,
            action: {}
        )
        let rowLarge = RenderHarness.fittedHeight(
            row.dynamicTypeSize(.large),
            width: 320
        )
        let rowAccessibility = RenderHarness.fittedHeight(
            row.dynamicTypeSize(.accessibility5),
            width: 320
        )
        #expect(rowLarge > 0)
        #expect(rowAccessibility > rowLarge)
    }
}
