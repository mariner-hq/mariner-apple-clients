import CoreGraphics
import Foundation
import MarinerKit
import SwiftUI
import Testing
@testable import MarinerMac

private func macDownloadsRenderItem(
    id: String = "d1",
    mediaItemId: String = "m1",
    title: String = "Arrival",
    status: String = "ready",
    error: String? = nil,
    expiresAt: Int? = 1_800_000_000
) throws -> DownloadItem {
    var object: [String: Any] = [
        "id": id,
        "user_id": "u1",
        "media_item_id": mediaItemId,
        "title": title,
        "status": status,
        "tier_name": "720p",
        "container": "mp4",
        "video_codec": "h264",
        "audio_codec": "aac",
        "estimated_bytes": 1_000_000,
        "created_at": 1_700_000_000,
    ]
    if let error { object["error"] = error }
    if let expiresAt { object["expires_at"] = expiresAt }
    let data = try JSONSerialization.data(withJSONObject: object)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(DownloadItem.self, from: data)
}

@MainActor
@Suite("Mac downloads rendering")
struct MacDownloadsRenderingTests {
    private func render(
        model: MacDownloadRowModel,
        locale: AppLocale,
        easyReading: Bool,
        size: DynamicTypeSize
    ) throws -> CGImage {
        let view = MacDownloadRowView(
            model: model,
            isDeleting: false,
            onPlay: {},
            onSave: {},
            onCancelSave: {},
            onCancel: {},
            onRetry: {},
            onCheckAgain: {},
            onDelete: {}
        )
        .environment(\.locale, Locale(identifier: locale.rawValue))
        .environment(
            \.layoutDirection,
            locale.direction == .rtl ? .rightToLeft : .leftToRight
        )
        .environment(\.dynamicTypeSize, size)
        .modifier(MacEasyReadingModifier(enabled: easyReading))
        .marinerThemeContext(.marinerDark)
        .frame(width: 560)
        .background(MarinerPalette.background)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    @Test("saved row renders in English, Arabic RTL, Easy Reading and accessibility sizes")
    func savedRowRendering() throws {
        let item = try macDownloadsRenderItem()
        let model = MacDownloadRowModel(
            download: item,
            isSaved: true,
            isBusy: false,
            playbackValidation: .playable
        )
        let standard = try render(
            model: model,
            locale: .en,
            easyReading: false,
            size: .large
        )
        let rtl = try render(
            model: model,
            locale: .ar,
            easyReading: false,
            size: .large
        )
        let easy = try render(
            model: model,
            locale: .en,
            easyReading: true,
            size: .large
        )
        let accessible = try render(
            model: model,
            locale: .en,
            easyReading: false,
            size: .accessibility3
        )

        #expect(standard.width == 560)
        #expect(rtl.width == 560)
        #expect(easy.width == 560)
        #expect(accessible.width == 560)
        #expect(standard.height > 100)
        #expect(rtl.height >= standard.height)
        #expect(easy.height >= standard.height)
        #expect(accessible.height > standard.height)
    }

    @Test("server-ready row renders locally save action without playback")
    func readyToSaveRowRendering() throws {
        let item = try macDownloadsRenderItem(status: "ready")
        let model = MacDownloadRowModel(
            download: item,
            isSaved: false,
            isBusy: false
        )
        let image = try render(
            model: model,
            locale: .en,
            easyReading: false,
            size: .large
        )
        #expect(image.width == 560)
        #expect(image.height > 100)
    }

    @Test("playback validation and device transfer states render in all locales")
    func playbackValidationAndTransferStates() throws {
        let item = try macDownloadsRenderItem()
        let states: [MacDownloadRowModel] = [
            MacDownloadRowModel(
                download: item,
                isSaved: true,
                isBusy: false,
                playbackValidation: .checking
            ),
            MacDownloadRowModel(
                download: item,
                isSaved: true,
                isBusy: false,
                playbackValidation: .unsupported
            ),
            MacDownloadRowModel(
                download: item,
                isSaved: true,
                isBusy: false,
                playbackValidation: .failed
            ),
            MacDownloadRowModel(
                download: item,
                isSaved: false,
                isBusy: false,
                localTransfer: DownloadLocalTransfer(
                    phase: .saving,
                    receivedBytes: 25,
                    expectedBytes: 100
                )
            ),
            MacDownloadRowModel(
                download: item,
                isSaved: false,
                isBusy: false,
                localTransfer: DownloadLocalTransfer(
                    phase: .failed,
                    receivedBytes: 25,
                    expectedBytes: 100,
                    message: AppStrings.forLocale(.en).downloads.transferFailed
                )
            ),
            MacDownloadRowModel(
                download: item,
                isSaved: false,
                isBusy: false,
                localTransfer: DownloadLocalTransfer(
                    phase: .cancelled,
                    receivedBytes: 25,
                    expectedBytes: 100
                )
            ),
        ]
        for model in states {
            let standard = try render(
                model: model,
                locale: .en,
                easyReading: false,
                size: .large
            )
            let rtl = try render(
                model: model,
                locale: .ar,
                easyReading: true,
                size: .accessibility3
            )
            #expect(standard.width == 560)
            #expect(standard.height > 100)
            #expect(rtl.width == 560)
            #expect(rtl.height >= standard.height)
        }
        let strings = AppStrings.english
        #expect(MacDownloadsPresentation.symbol(
            for: states[0]
        ) == "hourglass")
        #expect(MacDownloadsPresentation.symbol(
            for: states[1]
        ) == "exclamationmark.triangle.fill")
        #expect(states[1].showsPlaybackGuidance)
        #expect(!states[1].canPlayOffline)
        #expect(states[2].canRetryPlaybackValidation)
        #expect(states[3].canCancelLocalTransfer)
        #expect(states[4].canRetryLocalTransfer)
        #expect(states[5].canRetryLocalTransfer)
        #expect(!strings.downloads.checkingPlayback.isEmpty)
        #expect(!strings.downloads.playbackUnsupported.isEmpty)
        #expect(!strings.downloads.copyUnsupportedGuidance.isEmpty)
        #expect(!strings.downloads.playbackCheckFailed.isEmpty)
        #expect(!strings.downloads.retryPlaybackCheck.isEmpty)
        #expect(!strings.downloads.cancelSave.isEmpty)
        #expect(!strings.downloads.retrySave.isEmpty)
    }

    @Test("failed rows replace raw server diagnostics with localized guidance in every locale")
    func failedRowFailureGuidance() throws {
        let rawDiagnostics = [
            "/var/lib/mariner/jobs/42/secret.log",
            "https://user:secret@example.test/job?token=abc",
            String(repeating: "ffmpeg failed at secret path ", count: 200),
            "failed\u{202E}gnp.exe\u{202C}",
            "\u{2066}spoofed\u{2069}",
            "<html>internal error secret</html>",
            "line one\nline two",
        ]
        for raw in rawDiagnostics {
            let item = try macDownloadsRenderItem(status: "failed", error: raw)
            for locale in AppLocale.allCases {
                let strings = AppStrings.forLocale(locale)
                let guidance = MacDownloadRowView.failureGuidance(for: item, strings: strings)
                #expect(guidance == strings.errors.downloadPreparationFailed)
                #expect(guidance != raw)
                #expect(guidance?.contains("secret") == false)
                #expect(guidance?.contains("\u{202E}") == false)
                #expect(guidance?.contains("\u{2066}") == false)
            }
        }

        let item = try macDownloadsRenderItem(status: "failed", error: "/var/lib/mariner/secret")
        let model = MacDownloadRowModel(
            download: item,
            isSaved: false,
            isBusy: false
        )
        let image = try render(
            model: model,
            locale: .ar,
            easyReading: true,
            size: .accessibility3
        )
        #expect(image.width == 560)
        #expect(image.height > 100)
    }

    @Test("failure guidance applies only to failed server rows")
    func failureGuidanceStatusSemantics() throws {
        let strings = AppStrings.english
        for status in ["queued", "waiting", "preparing", "ready", "cancelled"] {
            let item = try macDownloadsRenderItem(status: status, error: "/var/lib/mariner/secret")
            #expect(MacDownloadRowView.failureGuidance(for: item, strings: strings) == nil)
        }
        let failedWithoutError = try macDownloadsRenderItem(status: "failed")
        #expect(
            MacDownloadRowView.failureGuidance(for: failedWithoutError, strings: strings)
                == strings.errors.downloadPreparationFailed
        )
    }
}
