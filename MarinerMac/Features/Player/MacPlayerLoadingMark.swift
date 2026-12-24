import MarinerKit
import SwiftUI

enum MacPlayerLoadingPhase: Equatable, Sendable {
    case preparing
    case starting
    case buffering

    func accessibilityLabel(_ strings: AppStrings) -> String {
        switch self {
        case .preparing: strings.player.preparingAccessibility
        case .starting: strings.player.starting
        case .buffering: strings.player.bufferingAccessibility
        }
    }
}

struct MacPlayerLoadingMark: View {
    @MarinerStrings private var strings
    let phase: MacPlayerLoadingPhase
    var compact = false

    var body: some View {
        let label = switch phase {
        case .preparing: strings.player.preparing
        case .starting: strings.player.starting
        case .buffering: strings.player.bufferingAccessibility
        }
        PlayerLoadingView(
            label: label,
            accessibilityLabel: phase.accessibilityLabel(strings),
            compact: compact
        )
    }
}
