import MarinerKit
import SwiftUI

enum MacAppStorageKeys {
    static let easyReading = "mariner.easyReading"
}

/// Easy Reading and theme type scale only raise the system text size. They
/// never clamp a larger macOS accessibility text size.
enum MacEasyReadingPolicy {
    static let floor: DynamicTypeSize = .xxLarge

    static func resolvedSize(systemSize: DynamicTypeSize, enabled: Bool) -> DynamicTypeSize {
        guard enabled, systemSize < floor else { return systemSize }
        return floor
    }
}

enum MacTypeScalePolicy {
    static func resolvedSize(
        systemSize: DynamicTypeSize,
        scale: MarinerTypeScaleMode
    ) -> DynamicTypeSize {
        let scaled = scale.scaledDynamicTypeSize(systemSize)
        return scaled > systemSize ? scaled : systemSize
    }
}

struct MacEasyReadingModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.dynamicTypeSize) private var currentSize

    @ViewBuilder
    func body(content: Content) -> some View {
        let resolved = MacEasyReadingPolicy.resolvedSize(
            systemSize: currentSize,
            enabled: enabled
        )
        if resolved != currentSize {
            content.dynamicTypeSize(resolved)
        } else {
            content
        }
    }
}

/// Maps the active theme's `typeScale` role onto the system text size as an
/// upward-only step, mirroring the iOS shell.
struct MacTypeScaleModifier: ViewModifier {
    @Environment(\.marinerLayout) private var layout
    @Environment(\.dynamicTypeSize) private var currentSize

    @ViewBuilder
    func body(content: Content) -> some View {
        let resolved = MacTypeScalePolicy.resolvedSize(
            systemSize: currentSize,
            scale: layout.typeScale
        )
        if resolved != currentSize {
            content.dynamicTypeSize(resolved)
        } else {
            content
        }
    }
}
