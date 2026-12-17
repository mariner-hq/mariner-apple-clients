import SwiftUI

/// Applies Easy Reading only as an upward floor on the user's Dynamic Type
/// setting; it never clamps a larger system accessibility size.
struct EasyReadingModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.dynamicTypeSize) private var currentSize

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled, currentSize < .xxLarge {
            content.dynamicTypeSize(.xxLarge)
        } else {
            content
        }
    }
}
