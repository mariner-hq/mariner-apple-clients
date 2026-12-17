import CryptoKit
import Foundation
import MarinerKit
import SwiftUI
import Testing
import UIKit

/// A rendered SwiftUI snapshot with structural invariants that stay stable
/// across simulator runs. Exact pixel hashes are intentionally compared only
/// between renders produced by the same test process (font rasterization and
/// simulator runtimes can differ across machines), while dimensions, content
/// variation and hash determinism are asserted everywhere.
@MainActor
struct RenderSnapshot {
    let image: UIImage
    let pngData: Data

    var pixelWidth: Int { image.cgImage?.width ?? 0 }
    var pixelHeight: Int { image.cgImage?.height ?? 0 }
    var pixelSize: CGSize { image.size }
    var sha256: String { RenderSnapshot.hash(pngData) }

    /// True when the rendered bitmap contains more than one sampled colour,
    /// proving the view painted content rather than a blank or transparent
    /// canvas.
    var hasVisibleContent: Bool {
        guard let cgImage = image.cgImage,
              let data = cgImage.dataProvider?.data as Data?,
              !data.isEmpty
        else { return false }
        let pixelCount = cgImage.width * cgImage.height
        guard pixelCount > 0 else { return false }
        let bytesPerPixel = max(1, data.count / pixelCount)
        let sampleStep = max(1, pixelCount / 4096)
        var colors = Set<UInt64>()
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var pixel = 0
            while pixel < pixelCount {
                let offset = pixel * bytesPerPixel
                if offset + bytesPerPixel <= bytes.count {
                    var value: UInt64 = 0
                    for byte in 0..<bytesPerPixel {
                        value = (value << 8) | UInt64(bytes[offset + byte])
                    }
                    colors.insert(value)
                }
                pixel += sampleStep
            }
        }
        return colors.count > 1
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
enum RenderHarness {
    static func render<V: View>(
        _ view: V,
        width: CGFloat,
        height: CGFloat,
        scale: CGFloat = 1
    ) -> RenderSnapshot? {
        let renderer = ImageRenderer(content: view.frame(width: width, height: height))
        renderer.scale = scale
        guard let image = renderer.uiImage, let data = image.pngData() else { return nil }
        return RenderSnapshot(image: image, pngData: data)
    }

    /// Applies the global language snapshot for views that read `strings`,
    /// restoring the previous language when the synchronous body returns.
    static func withLocale<T>(_ locale: AppLocale, _ body: () throws -> T) rethrows -> T {
        let previous = AppLanguage.locale
        AppLanguage.apply(locale)
        defer { AppLanguage.apply(previous) }
        return try body()
    }

    static func localized<V: View>(_ view: V, locale: AppLocale) -> some View {
        view
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.locale, Locale(identifier: locale.rawValue))
            .environment(\.colorScheme, .dark)
    }

    static func renderLocalized<V: View>(
        _ view: V,
        locale: AppLocale,
        width: CGFloat,
        height: CGFloat
    ) -> RenderSnapshot? {
        withLocale(locale) {
            render(localized(view, locale: locale), width: width, height: height)
        }
    }

    /// Measures a view's proposed fitting height so Dynamic Type tests can
    /// prove content grows instead of being clipped.
    static func fittedHeight<V: View>(_ view: V, width: CGFloat) -> CGFloat {
        let controller = UIHostingController(
            rootView: view
                .frame(width: width)
                .environment(\.colorScheme, .dark)
        )
        controller.view.layoutIfNeeded()
        return controller.sizeThatFits(
            in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        ).height
    }
}

@Suite("Render harness")
@MainActor
struct RenderHarnessTests {
    @Test("renders deterministic non-empty snapshots at the requested size")
    func rendersDeterministically() throws {
        let content = Text("Mariner")
            .font(MarinerTypography.hero)
            .foregroundStyle(MarinerPalette.textFoam)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MarinerPalette.background)
        let first = try #require(
            RenderHarness.render(content, width: 160, height: 96)
        )
        let second = try #require(
            RenderHarness.render(content, width: 160, height: 96)
        )
        #expect(first.pixelSize == CGSize(width: 160, height: 96))
        #expect(first.pixelWidth == 160)
        #expect(first.pixelHeight == 96)
        #expect(first.hasVisibleContent)
        #expect(first.sha256 == second.sha256)
        #expect(!first.sha256.isEmpty)
    }
}
