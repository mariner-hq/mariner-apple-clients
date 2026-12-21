import Foundation
import MarinerKit
import SwiftUI
import Testing
import UIKit
@testable import Mariner

/// Hosted UIKit renderer for views that SwiftUI's `ImageRenderer` cannot
/// flatten (UIKit-backed controls such as `Slider`) or whose layout depends on
/// a real view hierarchy (horizontal `ScrollView` rails, navigation stacks and
/// safe areas). The view is mounted in a real `UIWindow` through a
/// `UIHostingController`, laid out, allowed to settle, then captured from the
/// window hierarchy.
@MainActor
final class HostedRenderHost<Content: View> {
    let window: UIWindow
    let controller: UIHostingController<Content>
    private weak var previousKeyWindow: UIWindow?

    init(root: Content, size: CGSize, scale: CGFloat = 1) {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window: UIWindow
        if let scene {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.backgroundColor = UIColor(MarinerPalette.background)
        window.windowLevel = .normal + 1
        let controller = UIHostingController(rootView: root)
        controller.view.frame = window.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.backgroundColor = UIColor(MarinerPalette.background)
        controller.viewRespectsSystemMinimumLayoutMargins = false
        controller.safeAreaRegions = []
        self.window = window
        self.controller = controller
        previousKeyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow && $0 !== window }
        window.rootViewController = controller
        window.isHidden = false
        window.makeKeyAndVisible()
        layout()
    }

    func layout() {
        window.setNeedsLayout()
        window.layoutIfNeeded()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        controller.view.layer.displayIfNeeded()
    }

    func settle(milliseconds: Int = 80) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
        layout()
        try await Task.sleep(for: .milliseconds(milliseconds / 2))
        layout()
    }

    func snapshot(scale: CGFloat = 1) throws -> RenderSnapshot {
        layout()
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else {
            throw HostedRenderError.unrenderable
        }
        return RenderSnapshot(image: image, pngData: data)
    }

    /// Real UIKit slider controls hosted after SwiftUI layout.
    func sliders() -> [UISlider] {
        var found: [UISlider] = []
        func visit(_ view: UIView) {
            if let slider = view as? UISlider { found.append(slider) }
            for subview in view.subviews { visit(subview) }
        }
        visit(controller.view)
        return found
    }

    func sliderCount() -> Int {
        sliders().count
    }

    /// Sliders hosted inside a SwiftUI popover presentation, which UIKit
    /// mounts in a separate presentation controller above the host window.
    func presentedSliders() -> [UISlider] {
        guard let view = controller.presentedViewController?.view else { return [] }
        var found: [UISlider] = []
        func visit(_ view: UIView) {
            if let slider = view as? UISlider { found.append(slider) }
            for subview in view.subviews { visit(subview) }
        }
        visit(view)
        return found
    }

    func hasPresentedContent() -> Bool {
        controller.presentedViewController?.view != nil
    }

    /// Captures the live popover content controller, including the real
    /// UIKit slider, without flattening it through `ImageRenderer`.
    func presentedSnapshot(scale: CGFloat = 1) throws -> RenderSnapshot? {
        guard let view = controller.presentedViewController?.view else { return nil }
        layout()
        view.setNeedsLayout()
        view.layoutIfNeeded()
        view.layer.displayIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
        let image = renderer.image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else {
            throw HostedRenderError.unrenderable
        }
        return RenderSnapshot(image: image, pngData: data)
    }

    /// Activity indicator views hosted after SwiftUI layout. Player loading
    /// and buffering use the branded Port Light mark, never a system spinner.
    func activityIndicatorCount() -> Int {
        var count = 0
        func visit(_ view: UIView) {
            if view is UIActivityIndicatorView { count += 1 }
            for subview in view.subviews { visit(subview) }
        }
        visit(controller.view)
        return count
    }

    func tearDown() {
        window.isHidden = true
        window.rootViewController = nil
        controller.view.removeFromSuperview()
        previousKeyWindow?.makeKey()
    }
}

enum HostedRenderError: Error, CustomStringConvertible {
    case unrenderable

    var description: String {
        switch self {
        case .unrenderable: "Hosted view did not produce a bitmap"
        }
    }
}

@MainActor
enum HostedRenderHarness {
    /// Prepares a view with the app's locale, direction, theme and Dynamic Type
    /// modifiers for mounting in a hosted window.
    static func prepared<V: View>(
        _ view: V,
        locale: AppLocale,
        easyReading: Bool = false,
        typeSize: DynamicTypeSize = .large
    ) -> some View {
        localized(
            view
                .modifier(EasyReadingModifier(enabled: easyReading))
                .dynamicTypeSize(typeSize),
            locale: locale
        )
    }

    /// Mounts the localized view in a real window, settles async artwork and
    /// layout, then returns its rendered bitmap.
    static func render<V: View>(
        _ view: V,
        locale: AppLocale,
        width: CGFloat,
        height: CGFloat,
        scale: CGFloat = 1,
        easyReading: Bool = false,
        typeSize: DynamicTypeSize = .large,
        settleMilliseconds: Int = 80
    ) async throws -> RenderSnapshot {
        let previous = AppLanguage.locale
        AppLanguage.apply(locale)
        defer { AppLanguage.apply(previous) }
        let host = HostedRenderHost(
            root: prepared(
                view,
                locale: locale,
                easyReading: easyReading,
                typeSize: typeSize
            ),
            size: CGSize(width: width, height: height),
            scale: scale
        )
        defer { host.tearDown() }
        try await host.settle(milliseconds: settleMilliseconds)
        return try host.snapshot(scale: scale)
    }

    static func withLocale<T>(_ locale: AppLocale, _ body: () throws -> T) rethrows -> T {
        let previous = AppLanguage.locale
        AppLanguage.apply(locale)
        defer { AppLanguage.apply(previous) }
        return try body()
    }

    static func localized<V: View>(_ view: V, locale: AppLocale) -> some View {
        view
            .environment(\.marinerLayout, MarinerThemeLayout())
            .environment(
                \.layoutDirection,
                locale.direction == .rtl ? .rightToLeft : .leftToRight
            )
            .environment(\.locale, locale.foundationLocale)
            .environment(\.colorScheme, .dark)
            .marinerThemeContext(.marinerDark)
    }
}

extension RenderSnapshot {
    /// Decodes the bitmap into top-left-origin RGBA bytes so tests can make
    /// explicit pixel assertions independent of CGImage storage layout.
    func rgbaPixels() -> [UInt8] {
        guard let cgImage = image.cgImage else { return [] }
        let width = cgImage.width
        let height = cgImage.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: info
        ) else { return [] }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    /// Counts pixels matching a predicate over top-left-origin RGBA bytes.
    func pixelCount(
        in rect: CGRect? = nil,
        matching predicate: (UInt8, UInt8, UInt8) -> Bool
    ) -> Int {
        let pixels = rgbaPixels()
        let width = pixelWidth
        let height = pixelHeight
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return 0 }
        let bounds = rect ?? CGRect(x: 0, y: 0, width: width, height: height)
        let minX = max(0, Int(bounds.minX.rounded(.down)))
        let maxX = min(width, Int(bounds.maxX.rounded(.up)))
        let minY = max(0, Int(bounds.minY.rounded(.down)))
        let maxY = min(height, Int(bounds.maxY.rounded(.up)))
        guard minX < maxX, minY < maxY else { return 0 }
        var count = 0
        var y = minY
        while y < maxY {
            var x = minX
            while x < maxX {
                let offset = (y * width + x) * 4
                if predicate(pixels[offset], pixels[offset + 1], pixels[offset + 2]) {
                    count += 1
                }
                x += 1
            }
            y += 1
        }
        return count
    }

    /// Returns the top-left-origin RGBA colour of one pixel.
    func pixelColor(atX x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)? {
        let pixels = rgbaPixels()
        let width = pixelWidth
        let height = pixelHeight
        guard x >= 0, x < width, y >= 0, y < height,
              pixels.count == width * height * 4
        else { return nil }
        let offset = (y * width + x) * 4
        return (pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3])
    }

    /// Counts pixels that differ materially from a reference background colour.
    func nonBackgroundPixelCount(
        in rect: CGRect,
        background: (red: UInt8, green: UInt8, blue: UInt8),
        tolerance: Int = 12
    ) -> Int {
        pixelCount(in: rect) { red, green, blue in
            abs(Int(red) - Int(background.red)) > tolerance
                || abs(Int(green) - Int(background.green)) > tolerance
                || abs(Int(blue) - Int(background.blue)) > tolerance
        }
    }

    /// UIKit's unsupported `SystemSlider` placeholder is a saturated yellow
    /// box with a red prohibition glyph. Real Mariner media controls never
    /// paint bright yellow in the volume strip, so any hit here means the
    /// bitmap came from a flattened offscreen renderer instead of a hosted
    /// control.
    func sliderPlaceholderPixelCount(in rect: CGRect? = nil) -> Int {
        let yellow = pixelCount(in: rect) { red, green, blue in
            red > 200 && green > 150 && blue < 90
        }
        let prohibitionRed = pixelCount(in: rect) { red, green, blue in
            red > 180 && green < 100 && blue < 90
        }
        return min(yellow, prohibitionRed)
    }
}

@Suite("Hosted render support")
@MainActor
struct HostedRenderSupportTests {
    @Test("bitmap helpers use top-left-origin RGBA rows")
    func bitmapOrientation() throws {
        let content = VStack(spacing: 0) {
            MarinerPalette.accent
            MarinerPalette.background
        }
        .frame(width: 12, height: 20)
        let snapshot = try #require(RenderHarness.render(content, width: 12, height: 20))
        let top = try #require(snapshot.pixelColor(atX: 6, y: 2))
        let bottom = try #require(snapshot.pixelColor(atX: 6, y: 16))
        #expect(top.red != bottom.red || top.green != bottom.green || top.blue != bottom.blue)
        #expect(snapshot.sliderPlaceholderPixelCount() == 0)
    }
}
