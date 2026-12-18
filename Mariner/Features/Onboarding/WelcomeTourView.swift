import MarinerKit
import SwiftUI

/// Three-step first-run tour; completion is account-scoped through the
/// `onboarding.tour_completed` preference.
struct WelcomeTourView: View {
    let onFinish: () -> Void

    var body: some View {
        MarinerViewportContainer {
            ScrollView {
                WelcomeTourContent(onFinish: onFinish)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
            .background(MarinerPalette.maritimeGradient.ignoresSafeArea())
        }
    }
}

/// Tour composition shared by the sheet wrapper and rendering tests. The
/// viewport selects a vertical or horizontal arrangement through `AnyLayout`
/// so the current step stays attached to the same view identity on rotation.
struct WelcomeTourContent: View {
    @MarinerStrings private var strings
    @Environment(\.marinerViewport) private var viewport
    @Environment(\.marinerLayout) private var themeLayout
    let onFinish: () -> Void
    @State private var step = 0

    private var steps: [(title: String, body: String, icon: String)] {
        [
            (strings.tour.step1Title, strings.tour.step1Body, "externaldrive.fill"),
            (strings.tour.step2Title, strings.tour.step2Body, "play.rectangle.fill"),
            (strings.tour.step3Title, strings.tour.step3Body, "paintpalette.fill"),
        ]
    }

    private var responsiveLayout: MarinerResponsiveLayout {
        MarinerResponsiveLayout(
            viewport: viewport,
            density: themeLayout.density,
            targets: themeLayout.targets
        )
    }

    var body: some View {
        let layout = responsiveLayout
        let composition = layout.isHorizontal
            ? AnyLayout(HStackLayout(alignment: .center, spacing: layout.columnSpacing))
            : AnyLayout(VStackLayout(alignment: .center, spacing: layout.sectionSpacing))
        composition {
            brand(layout: layout)
                .frame(width: viewport.isMeasured && layout.isHorizontal ? layout.brandColumnWidth : nil)
            details(layout: layout)
                .frame(width: viewport.isMeasured ? layout.contentColumnWidth : nil)
                .frame(maxWidth: MarinerResponsiveLayout.contentMaxWidth)
        }
        .padding(.horizontal, layout.horizontalMargin)
        .padding(.vertical, layout.isHorizontal ? MarinerSpacing.lg : MarinerSpacing.xxl)
        .frame(maxWidth: .infinity)
    }

    private func brand(layout: MarinerResponsiveLayout) -> some View {
        let markSize = layout.brandMarkSize(preferred: 96)
        return VStack(spacing: MarinerSpacing.md) {
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(width: markSize, height: markSize)
                .shadow(color: MarinerPalette.accent.opacity(0.3), radius: 32)
                .accessibilityHidden(true)
            Text(strings.tour.title)
                .font(MarinerTypography.hero)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func details(layout: MarinerResponsiveLayout) -> some View {
        VStack(spacing: layout.isHorizontal ? MarinerSpacing.md : MarinerSpacing.xxl) {
            Image(systemName: steps[step].icon)
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.accent)
                .frame(width: 76, height: 76)
                .background(Circle().fill(MarinerPalette.accent.opacity(0.12)))
                .accessibilityHidden(true)

            Text(steps[step].title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(steps[step].body)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                ForEach(steps.indices, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? MarinerPalette.accent : MarinerPalette.outlineVariant)
                        .frame(width: index == step ? 24 : 8, height: 8)
                }
            }

            HStack(spacing: 12) {
                Button(strings.tour.skip, action: onFinish)
                    .buttonStyle(SecondaryButtonStyle())
                Spacer(minLength: 0)
                Button(step == steps.count - 1 ? strings.tour.done : strings.tour.next) {
                    if step == steps.count - 1 {
                        onFinish()
                    } else {
                        step += 1
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
    }
}
