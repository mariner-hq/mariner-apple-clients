import MarinerKit
import SwiftUI

/// Pure arrow orientation for the tour's pointer controls. RTL mirrors both
/// the forward and back chevrons, matching the shared keyboard rules.
enum MacWelcomeTourArrow {
    static func symbol(isForward: Bool, isRightToLeft: Bool) -> String {
        let pointsRight = (isForward && !isRightToLeft)
            || (!isForward && isRightToLeft)
        return pointsRight ? "chevron.right" : "chevron.left"
    }
}

/// Native macOS five-step welcome tour adapted from the iOS sheet. It reuses
/// the shared `WelcomeTourProgress` rules for RTL-mirrored arrows, Escape and
/// last-step completion, while a measured viewport switches composition and a
/// ScrollView keeps every size and accessibility text size reachable.
struct MacWelcomeTourView: View {
    let mode: MacOnboardingPresentation
    var isSaving: Bool = false
    var saveFailed: Bool = false
    let onFinish: () -> Void
    var onDismissWithoutSaving: (() -> Void)?

    @Environment(\.marinerLayout) private var themeLayout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { proxy in
            let layout = MarinerResponsiveLayout(
                size: proxy.size,
                density: themeLayout.density,
                usesLargeText: typeSize.isAccessibilitySize
            )
            ScrollView {
                MacWelcomeTourContent(
                    layout: layout,
                    isSaving: isSaving,
                    saveFailed: saveFailed,
                    onFinish: onFinish,
                    onDismissWithoutSaving: onDismissWithoutSaving
                )
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .center)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
            .background(MarinerPalette.maritimeGradient)
        }
        .frame(
            minWidth: 560,
            idealWidth: 720,
            maxWidth: 900,
            minHeight: 440,
            idealHeight: 560,
            maxHeight: 820
        )
        .background(MarinerPalette.background)
    }
}

private struct MacWelcomeTourStep: Equatable {
    let title: String
    let body: String
    let icon: String
}

/// Tour composition shared by the sheet wrapper and rendering tests. The
/// adaptive layout keeps the brand and step regions in stable slots while the
/// measured viewport chooses a vertical or horizontal arrangement.
struct MacWelcomeTourContent: View {
    @MarinerStrings private var strings
    let layout: MarinerResponsiveLayout
    var isSaving: Bool = false
    var saveFailed: Bool = false
    let onFinish: () -> Void
    var onDismissWithoutSaving: (() -> Void)?
    @State private var progress = WelcomeTourProgress()
    @FocusState private var receivesKeyPresses: Bool
    @Environment(\.layoutDirection) private var direction

    private var steps: [MacWelcomeTourStep] {
        [
            MacWelcomeTourStep(
                title: strings.tour.step1Title,
                body: strings.tour.step1Body,
                icon: "house.fill"
            ),
            MacWelcomeTourStep(
                title: strings.tour.step2Title,
                body: strings.tour.step2Body,
                icon: "rectangle.stack.fill"
            ),
            MacWelcomeTourStep(
                title: strings.tour.step3Title,
                body: strings.tour.step3Body,
                icon: "magnifyingglass"
            ),
            MacWelcomeTourStep(
                title: strings.tour.step4Title,
                body: strings.tour.step4Body,
                icon: "person.2.fill"
            ),
            MacWelcomeTourStep(
                title: strings.tour.step5Title,
                body: strings.tour.step5Body,
                icon: "person.crop.circle.fill"
            ),
        ]
    }

    private var currentStep: MacWelcomeTourStep {
        let index = min(max(progress.stepIndex, 0), steps.count - 1)
        return steps[index]
    }

    private var primaryTitle: String {
        progress.isLastStep ? strings.tour.done : strings.tour.next
    }

    var body: some View {
        let horizontal = layout.isHorizontal
        let composition = horizontal
            ? AnyLayout(HStackLayout(alignment: .center, spacing: layout.sectionSpacing))
            : AnyLayout(VStackLayout(alignment: .center, spacing: layout.sectionSpacing))
        composition {
            brand
                .frame(width: layout.isMeasured && horizontal ? layout.brandColumnWidth : nil)
            details
                .frame(width: layout.isMeasured ? layout.contentColumnWidth : nil)
                .frame(maxWidth: MarinerResponsiveLayout.contentMaxWidth)
        }
        .padding(.horizontal, layout.horizontalMargin)
        .padding(.vertical, horizontal ? MarinerSpacing.lg : MarinerSpacing.xxl)
        .frame(maxWidth: .infinity)
        .focusable()
        .focused($receivesKeyPresses)
        .onAppear { receivesKeyPresses = true }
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
        .accessibilityElement(children: .contain)
    }

    private var brand: some View {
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
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var details: some View {
        VStack(spacing: layout.isHorizontal ? MarinerSpacing.md : MarinerSpacing.xl) {
            Image(systemName: currentStep.icon)
                .font(MarinerTypography.iconHero)
                .foregroundStyle(MarinerPalette.accent)
                .frame(width: 76, height: 76)
                .background(Circle().fill(MarinerPalette.accent.opacity(0.12)))
                .accessibilityHidden(true)

            VStack(spacing: MarinerSpacing.sm) {
                Text(currentStep.title)
                    .font(MarinerTypography.sectionTitle)
                    .foregroundStyle(MarinerPalette.textFoam)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(currentStep.body)
                    .font(MarinerTypography.subheadline)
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
                        .fill(
                            index == progress.stepIndex
                                ? MarinerPalette.accent
                                : MarinerPalette.outlineVariant
                        )
                        .frame(width: index == progress.stepIndex ? 24 : 8, height: 8)
                }
            }
            .accessibilityHidden(true)

            if saveFailed {
                saveErrorBox
            }

            controls
        }
    }

    private var saveErrorBox: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.sm) {
            HStack(alignment: .top, spacing: MarinerSpacing.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(MarinerPalette.error)
                    .accessibilityHidden(true)
                Text(strings.tour.saveError)
                    .font(MarinerTypography.footnote)
                    .foregroundStyle(MarinerPalette.error)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: MarinerSpacing.sm) {
                Button(strings.common.tryAgain, action: finish)
                    .buttonStyle(MacLibrarySecondaryButtonStyle())
                    .disabled(isSaving)
                    .accessibilityLabel(strings.common.tryAgain)
                if let onDismissWithoutSaving {
                    Button(strings.common.close, action: onDismissWithoutSaving)
                        .buttonStyle(MacLibrarySecondaryButtonStyle())
                        .disabled(isSaving)
                        .accessibilityLabel(strings.common.close)
                }
            }
        }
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
            Button(action: advance) {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MarinerPalette.textMuted)
                        .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: 6) {
                        Text(primaryTitle)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: arrow(isForward: true))
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(MacWelcomeTourPrimaryButtonStyle())
            .disabled(isSaving)
            .accessibilityLabel(isSaving ? strings.common.loading : primaryTitle)

            HStack(spacing: MarinerSpacing.sm) {
                if progress.stepIndex > 0 {
                    Button(action: { progress.back() }) {
                        HStack(spacing: 6) {
                            Image(systemName: arrow(isForward: false))
                                .accessibilityHidden(true)
                            Text(strings.tour.back)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .buttonStyle(MacLibrarySecondaryButtonStyle())
                    .disabled(isSaving)
                    .accessibilityLabel(strings.tour.back)
                }
                Button(action: finish) {
                    Text(strings.tour.skip)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(MacLibrarySecondaryButtonStyle())
                .disabled(isSaving)
                .accessibilityLabel(strings.tour.skip)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func arrow(isForward: Bool) -> String {
        MacWelcomeTourArrow.symbol(
            isForward: isForward,
            isRightToLeft: direction == .rightToLeft
        )
    }

    private func advance() {
        if progress.next() {
            finish()
        }
    }

    private func finish() {
        guard !isSaving else { return }
        onFinish()
    }

    private func handleKey(_ key: WelcomeTourProgress.Key) {
        guard !isSaving else { return }
        switch progress.command(for: key, isRightToLeft: direction == .rightToLeft) {
        case .next:
            progress.next()
        case .back:
            progress.back()
        case .finish:
            onFinish()
        }
    }
}

/// Filled accent action for the tour, honoring Reduce Motion and the active
/// theme's target size and motion roles.
private struct MacWelcomeTourPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.marinerLayout) private var layout

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MarinerTypography.bodySemibold)
            .foregroundStyle(isEnabled ? MarinerPalette.onPrimary : MarinerPalette.textMuted)
            .frame(
                maxWidth: .infinity,
                minHeight: max(50, layout.targets.minimumTargetHeight)
            )
            .background(
                RoundedRectangle(cornerRadius: MarinerRadius.medium, style: .continuous)
                    .fill(isEnabled ? MarinerPalette.accent : MarinerPalette.surfaceContainerHigh)
            )
            .scaleEffect(
                configuration.isPressed && isEnabled && !reduceMotion && layout.motion.allowsMotion
                    ? 0.985
                    : 1
            )
            .animation(
                layout.motion.animation(.easeOut(duration: 0.12), reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
            .contentShape(Rectangle())
    }
}

/// Connects one live `MacOnboardingModel` to the tour sheet. The wrapper reads
/// the model's save state inside its body so progress, failure and retry
/// update the sheet without replacing its identity.
struct MacOnboardingSheet: View {
    let mode: MacOnboardingPresentation
    let model: MacOnboardingModel
    let session: SessionStore.Session
    @Environment(SessionStore.self) private var sessionStore

    var body: some View {
        switch mode {
        case .replay:
            MacWelcomeTourView(
                mode: .replay,
                onFinish: { model.finishReplay() }
            )
        case .firstRun:
            MacWelcomeTourView(
                mode: .firstRun,
                isSaving: model.isSaving,
                saveFailed: model.saveFailed,
                onFinish: completeFirstRun,
                onDismissWithoutSaving: model.isSaving ? nil : { model.deferFirstRun() }
            )
        }
    }

    private func completeFirstRun() {
        Task {
            await model.completeFirstRun(session: session, sessionStore: sessionStore)
        }
    }
}
