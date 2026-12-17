import Foundation
import Observation

/// Tracks the account-scoped welcome-tour preference.
@MainActor
@Observable
public final class OnboardingStore {
    public private(set) var isLoaded = false
    public private(set) var tourCompleted = false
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
        tourCompleted = true
        let outcome = await StoreOperation.run {
            try await client.setPreference(
                key: "onboarding.tour_completed",
                value: .bool(true)
            )
        }
        switch outcome {
        case .success:
            break
        case .unauthorized:
            authExpired = true
        case .failure:
            // Local completion still hides the tour for this session.
            MarinerLog.store.info("Onboarding completion preference could not be saved")
        }
    }
}
