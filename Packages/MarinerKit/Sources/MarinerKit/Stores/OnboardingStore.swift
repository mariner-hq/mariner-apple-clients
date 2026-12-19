import Foundation
import Observation

/// Pure five-step welcome-tour progress and keyboard direction rules shared
/// by the first-run sheet and manual Help replay.
public struct WelcomeTourProgress: Equatable, Sendable {
    public enum Key: Sendable, Equatable {
        case leftArrow
        case rightArrow
        case escape
    }

    public enum Command: Equatable, Sendable {
        case next
        case back
        case finish
    }

    public let stepCount: Int
    public private(set) var stepIndex = 0

    public init(stepCount: Int = 5) {
        self.stepCount = max(1, stepCount)
    }

    public var stepNumber: Int { stepIndex + 1 }
    public var isLastStep: Bool { stepIndex >= stepCount - 1 }

    /// Advances one step, returning true when the final step should finish.
    @discardableResult
    public mutating func next() -> Bool {
        guard !isLastStep else { return true }
        stepIndex += 1
        return false
    }

    public mutating func back() {
        if stepIndex > 0 { stepIndex -= 1 }
    }

    public mutating func reset() {
        stepIndex = 0
    }

    /// Maps hardware arrow keys with RTL mirroring and Escape to a tour
    /// command. Forward on the last step finishes, matching the Web dialog.
    public func command(for key: Key, isRightToLeft: Bool) -> Command {
        switch key {
        case .escape:
            return .finish
        case .leftArrow:
            return isRightToLeft ? forwardCommand : .back
        case .rightArrow:
            return isRightToLeft ? .back : forwardCommand
        }
    }

    private var forwardCommand: Command {
        isLastStep ? .finish : .next
    }
}

/// Tracks the account-scoped welcome-tour preference. Local completion only
/// changes after the server confirms the write; failures stay retryable.
@MainActor
@Observable
public final class OnboardingStore {
    public private(set) var isLoaded = false
    public private(set) var tourCompleted = false
    public private(set) var isSaving = false
    public private(set) var saveFailed = false
    public private(set) var authExpired = false

    public init() {}

    public var shouldShowTour: Bool {
        isLoaded && !tourCompleted
    }

    public func load(client: MarinerClient) async {
        let outcome = await StoreOperation.run { try await client.preferences() }
        switch outcome {
        case let .success(snapshot):
            if let pref = snapshot.preferences.first(where: { $0.key == "onboarding.tour_completed" }) {
                if case let .bool(value) = pref.value {
                    tourCompleted = value
                }
            }
            isLoaded = true
            saveFailed = false
            authExpired = false
        case .unauthorized:
            authExpired = true
        case .failure:
            // A missing preferences read must not block Home.
            MarinerLog.store.info("Onboarding preferences unavailable; keeping local state")
            isLoaded = true
        }
    }

    public func complete(client: MarinerClient) async {
        guard !isSaving, !tourCompleted else { return }
        isSaving = true
        saveFailed = false
        defer { isSaving = false }
        let outcome = await StoreOperation.cancellable {
            try await client.setPreference(
                key: "onboarding.tour_completed",
                value: .bool(true)
            )
        }
        guard let outcome else {
            // Cancellation leaves completion untouched and retryable.
            return
        }
        switch outcome {
        case .success:
            tourCompleted = true
            saveFailed = false
        case .unauthorized:
            authExpired = true
        case .failure:
            saveFailed = true
        }
    }
}
