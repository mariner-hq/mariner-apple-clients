import MarinerKit
import SwiftUI

/// Three-step first-run tour; completion is account-scoped through the
/// `onboarding.tour_completed` preference.
struct WelcomeTourView: View {
    @MarinerStrings private var strings
    let onFinish: () -> Void
    @State private var step = 0

    private var steps: [(title: String, body: String, icon: String)] {
        [
            (strings.tour.step1Title, strings.tour.step1Body, "externaldrive.fill"),
            (strings.tour.step2Title, strings.tour.step2Body, "play.rectangle.fill"),
            (strings.tour.step3Title, strings.tour.step3Body, "paintpalette.fill"),
        ]
    }

    var body: some View {
        ScrollView {
            tour
                .frame(maxWidth: 480)
                .padding(MarinerSpacing.xxl)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(MarinerPalette.maritimeGradient.ignoresSafeArea())
    }

    private var tour: some View {
        VStack(spacing: MarinerSpacing.xxl) {
            Spacer(minLength: 12)
            Image("PortLight")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .shadow(color: MarinerPalette.accent.opacity(0.3), radius: 32)
                .accessibilityHidden(true)
            Text(strings.tour.title)
                .font(MarinerTypography.hero)
                .foregroundStyle(MarinerPalette.textFoam)
                .multilineTextAlignment(.center)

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
            Text(steps[step].body)
                .font(.subheadline)
                .foregroundStyle(MarinerPalette.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 12)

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
