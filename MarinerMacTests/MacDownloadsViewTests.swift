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
            onCancel: {},
            onRetry: {},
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
            isSaving: false,
            isBusy: false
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
            isSaving: false,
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
}
