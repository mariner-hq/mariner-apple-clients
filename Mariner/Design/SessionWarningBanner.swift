import MarinerKit
import SwiftUI

extension View {
    func sessionWarningInset(_ warning: SessionStore.PersistenceWarning?) -> some View {
        // Reserve real space above the shell, including custom navigation
        // chrome that doesn't consume SwiftUI safe-area insets.
        VStack(spacing: 0) {
            if let warning {
                // Retry feedback belongs to one warning, not the whole login.
                SessionWarningBanner(warning: warning)
                    .id(warning.id)
                    .layoutPriority(1)
            }
            self
        }
    }
}

struct SessionWarningBanner: View {
    let warning: SessionStore.PersistenceWarning
    @Environment(SessionStore.self) private var store
    @MarinerStrings private var strings
    @State private var feedback = SessionWarningFeedback()

    var body: some View {
        HStack(spacing: MarinerSpacing.sm) {
            // Keep both actions in reach even when the explanation needs to
            // scroll in a narrow window at accessibility text sizes.
            ViewThatFits(in: .vertical) {
                explanation
                ScrollView { explanation }
                    .id(feedback.failures)
            }
            .frame(maxWidth: .infinity, idealHeight: 96, maxHeight: 96, alignment: .leading)

            Button {
                if let announcement = feedback.retry(warning, in: store, strings: strings) {
                    AccessibilityNotification.Announcement(announcement).post()
                }
            } label: {
                action(strings.common.retrySave, icon: "arrow.clockwise")
            }
            .accessibilityLabel(strings.common.retrySave)

            Button {
                store.dismissPersistenceWarning(warning)
            } label: {
                action(strings.common.dismiss, icon: "xmark")
            }
            .accessibilityLabel(strings.common.dismiss)
        }
        .padding(.horizontal, MarinerSpacing.md)
        .padding(.vertical, MarinerSpacing.xs)
        .foregroundStyle(MarinerPalette.textFoam)
        .background(MarinerPalette.surfaceContainerHigh)
        .accessibilityElement(children: .contain)
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: MarinerSpacing.xs) {
            if let failure = feedback.failureMessage(strings) {
                Text(failure)
                    .font(MarinerTypography.footnoteSemibold)
                    .foregroundStyle(MarinerPalette.warning)
            }
            Text(Self.message(for: warning.kind, strings: strings))
                .font(MarinerTypography.subheadline)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func action(_ title: String, icon: String) -> some View {
        #if os(macOS)
        Text(title)
            .fixedSize()
            .frame(minWidth: 44, minHeight: 44)
        #else
        Label(title, systemImage: icon)
            .labelStyle(.iconOnly)
            .font(MarinerTypography.iconHeadline)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        #endif
    }

    static func message(for kind: SessionStore.PersistenceWarning.Kind, strings: AppStrings) -> String {
        switch kind {
        case .unsavedSession: strings.errors.unsavedSession
        case .staleProfile: strings.errors.staleProfile
        }
    }
}

struct SessionWarningFeedback {
    private(set) var failures = 0

    @MainActor
    mutating func retry(
        _ warning: SessionStore.PersistenceWarning, in store: SessionStore, strings: AppStrings
    ) -> String? {
        guard !store.retryPersistenceWarning(warning), store.persistenceWarning == warning else {
            failures = 0
            return nil
        }
        failures += 1
        return failureMessage(strings)
    }

    func failureMessage(_ strings: AppStrings) -> String? {
        guard failures > 0 else { return nil }
        return String(format: strings.errors.saveRetryFailedFormat, failures)
    }
}
