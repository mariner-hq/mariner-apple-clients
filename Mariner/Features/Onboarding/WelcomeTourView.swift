import MarinerKit
import SwiftUI

/// Five-step first-run tour; completion is account-scoped through the
/// `onboarding.tour_completed` preference, and manual replay closes locally
/// without writing that preference.
struct WelcomeTourView: View {
    let onFinish: () -> Void
    var isSaving: Bool = false
    var saveFailed: Bool = false
    var onSkip: (() -> Void)? = nil

    var body: some View {
        MarinerViewportContainer {
            ScrollView {
                WelcomeTourContent(
                    onFinish: onFinish,
                    isSaving: isSaving,
                    saveFailed: saveFailed,
                    onSkip: onSkip
                )
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
            .background(MarinerPalette.maritimeGradient.ignoresSafeArea())
        }
    }
}

struct WelcomeTourStep: Equatable {
    let title: String
    let body: String
    let icon: String
}

/// Tour composition shared by the sheet wrapper and rendering tests. The
/// viewport selects a vertical or horizontal arrangement through `AnyLayout`
/// so the current step stays attached to the same view identity on rotation.
struct WelcomeTourContent: View {
    @MarinerStrings private var strings
    let onFinish: () -> Void
    var isSaving: Bool = false
    var saveFailed: Bool = false
    var onSkip: (() -> Void)? = nil
    @State var progress = WelcomeTourProgress()
    @FocusState private var receivesKeyPresses: Bool
    @Environment(\.layoutDirection) private var direction
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var steps: [WelcomeTourStep] {
        [
            WelcomeTourStep(title: strings.tour.step1Title, body: strings.tour.step1Body, icon: "house.fill"),
            WelcomeTourStep(title: strings.tour.step2Title, body: strings.tour.step2Body, icon: "rectangle.stack.fill"),
            WelcomeTourStep(title: strings.tour.step3Title, body: strings.tour.step3Body, icon: "magnifyingglass"),
            WelcomeTourStep(title: strings.tour.step4Title, body: strings.tour.step4Body, icon: "person.2.fill"),
            WelcomeTourStep(title: strings.tour.step5Title, body: strings.tour.step5Body, icon: "person.crop.circle.fill"),
        ]
    }

    private var currentStep: WelcomeTourStep {
        let index = min(max(progress.stepIndex, 0), steps.count - 1)
        return steps[index]
    }

    private var primaryTitle: String {
        guard progress.isLastStep else { return strings.tour.next }
        return saveFailed ? strings.common.tryAgain : strings.tour.done
    }

    var body: some View {
        MarinerAdaptiveComposition(
            verticalInsets: { layout in
                let vertical = layout.isHorizontal ? MarinerSpacing.lg : MarinerSpacing.xxl
                return (top: vertical, bottom: vertical)
            },
            brand: { layout in
                brand(layout: layout)
            },
            content: { layout in
                details(layout: layout)
            }
        )
        .focusable()
        .focused($receivesKeyPresses)
        .onAppear { receivesKeyPresses = true }
        .onChange(of: isSaving) { _, saving in
            if saving {
                AccessibilityNotification.Announcement(strings.tour.saving).post()
            } else if saveFailed {
                AccessibilityNotification.Announcement(strings.tour.saveError).post()
            }
        }
        .accessibilityAction(.escape) { skip() }
        .onKeyPress(.leftArrow) {
            handleKey(.leftArrow)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            handleKey(.rightArrow)
            return .handled
        }
        .onKeyPress(.escape) {
            handleKey(.escape)
            return .handled
        }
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
            Image(systemName: currentStep.icon)
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.accent)
                .frame(width: 76, height: 76)
                .background(Circle().fill(MarinerPalette.accent.opacity(0.12)))
                .accessibilityHidden(true)

            VStack(spacing: MarinerSpacing.sm) {
                Text(currentStep.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(currentStep.body)
                    .font(.subheadline)
                    .foregroundStyle(MarinerPalette.textMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(strings.tourStepOf(progress.stepNumber, progress.stepCount))
                .font(MarinerTypography.captionSemibold)
                .foregroundStyle(MarinerPalette.textMuted)
                .accessibilityLabel(strings.tourStepOf(progress.stepNumber, progress.stepCount))

            HStack(spacing: 8) {
                ForEach(0..<progress.stepCount, id: \.self) { index in
                    Capsule()
                        .fill(index == progress.stepIndex ? MarinerPalette.accent : MarinerPalette.outlineVariant)
                        .frame(width: index == progress.stepIndex ? 24 : 8, height: 8)
                }
            }
            .accessibilityHidden(true)

            if saveFailed && progress.isLastStep {
                saveErrorBox
            }

            controls
        }
    }

    private var saveErrorBox: some View {
        HStack(alignment: .top, spacing: MarinerSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(MarinerPalette.error)
                .accessibilityHidden(true)
            Text(strings.tour.saveError)
                .font(.footnote)
                .foregroundStyle(MarinerPalette.error)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .padding(MarinerSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .fill(MarinerPalette.error.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                .stroke(MarinerPalette.error.opacity(0.35), lineWidth: 1)
        )
    }

    private var controls: some View {
        VStack(spacing: MarinerSpacing.sm) {
            if isSaving {
                HStack(spacing: MarinerSpacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.accent)
                        .accessibilityHidden(true)
                    Text(strings.tour.saving)
                        .font(MarinerTypography.bodySemibold)
                        .foregroundStyle(MarinerPalette.textFoam)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            } else {
                Button(action: advance) {
                    HStack(spacing: 6) {
                        Text(primaryTitle)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: arrow(isForward: true))
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityLabel(primaryTitle)
            }

            secondaryLayout {
                if progress.stepIndex > 0 {
                    Button(action: { progress.back() }) {
                        HStack(spacing: 6) {
                            Image(systemName: arrow(isForward: false))
                                .accessibilityHidden(true)
                            Text(strings.tour.back)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(isSaving)
                    .opacity(isSaving ? 0.5 : 1)
                    .accessibilityLabel(strings.tour.back)
                }
                Button(action: skip) {
                    Text(strings.tour.skip)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(strings.tour.skip)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var secondaryLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarinerSpacing.sm))
            : AnyLayout(HStackLayout(spacing: MarinerSpacing.sm))
    }

    private func arrow(isForward: Bool) -> String {
        let pointsRight = (isForward && direction != .rightToLeft)
            || (!isForward && direction == .rightToLeft)
        return pointsRight ? "chevron.right" : "chevron.left"
    }

    private func advance() {
        if progress.next() {
            finish()
        }
    }

    private func finish() {
        onFinish()
    }

    private func skip() {
        if let onSkip {
            onSkip()
        } else {
            finish()
        }
    }

    private func handleKey(_ key: WelcomeTourProgress.Key) {
        guard let action = progress.action(
            for: key,
            isRightToLeft: direction == .rightToLeft,
            isSaving: isSaving
        ) else { return }
        switch action {
        case .skipLocally:
            skip()
        case .next:
            progress.next()
        case .back:
            progress.back()
        case .finish:
            finish()
        }
    }
}
