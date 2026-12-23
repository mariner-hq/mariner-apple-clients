import Foundation
import MarinerKit
import Observation

/// Which local presentation of the five-step tour a sheet is showing.
enum MacOnboardingPresentation: String, Identifiable, Equatable, Sendable {
    case firstRun
    case replay

    var id: String { rawValue }
}

/// Account-scoped macOS first-run and Help tour state.
///
/// The shared `OnboardingStore` owns explicit completion writes, verified
/// local completion and retryable save failures. This model owns the
/// one-time preference read, manual replay and presentation policy. The
/// first-run sheet appears only after a successful preference read, so an
/// offline launch or an unreachable server never blocks the signed-in shell
/// or claims the tour was completed. Manual replay and local dismissal never
/// write `onboarding.tour_completed`.
@MainActor
@Observable
final class MacOnboardingModel {
    enum LoadState: Equatable, Sendable {
        case idle
        case loading
        case loaded
        case unavailable
    }

    private(set) var store: OnboardingStore
    private(set) var loadState: LoadState = .idle
    private(set) var tourCompleted = false
    private(set) var loadAuthExpired = false
    private(set) var loadedSessionID: UUID?
    private(set) var isReplayPresented = false
    private(set) var didDeferFirstRun = false

    init(store: OnboardingStore = OnboardingStore()) {
        self.store = store
    }

    var isSaving: Bool { store.isSaving }
    var saveFailed: Bool { store.saveFailed }
    var authExpired: Bool { loadAuthExpired || store.authExpired }

    var showsFirstRun: Bool {
        loadState == .loaded && !tourCompleted && !didDeferFirstRun
    }

    var presentation: MacOnboardingPresentation? {
        if isReplayPresented { return .replay }
        if showsFirstRun { return .firstRun }
        return nil
    }

    /// Reads the account's tour preference once per authenticated session.
    /// Cancellation releases the request so a future appearance may load,
    /// while a server or network failure leaves the shell usable without a
    /// first-run prompt.
    func loadIfNeeded(
        session: SessionStore.Session,
        sessionStore: SessionStore
    ) async {
        guard sessionStore.isCurrent(session.client) else { return }
        guard loadedSessionID != session.id else { return }
        resetForSession(session.id)
        loadState = .loading
        do {
            let response = try await session.client.preferences()
            guard loadedSessionID == session.id else { return }
            guard !Task.isCancelled, sessionStore.isCurrent(session.client) else {
                releaseCancelledLoad(for: session.id)
                return
            }
            tourCompleted = Self.tourCompleted(in: response)
            HomeResumePreference(client: session.client, preferences: response.preferences, initial: true).publish()
            loadState = .loaded
        } catch is CancellationError {
            releaseCancelledLoad(for: session.id)
        } catch let error as URLError where error.code == .cancelled {
            releaseCancelledLoad(for: session.id)
        } catch MarinerError.unauthorized {
            guard loadedSessionID == session.id else { return }
            loadAuthExpired = true
            loadState = .unavailable
        } catch {
            guard loadedSessionID == session.id else { return }
            if Task.isCancelled {
                releaseCancelledLoad(for: session.id)
                return
            }
            loadState = .unavailable
            MarinerLog.store.info("Onboarding preferences unavailable; skipping first-run tour")
        }
    }

    /// Opens the five-step tour from Help without touching the account
    /// preference. Replay closes locally through `finishReplay()`.
    func presentReplay() {
        guard presentation == nil, !isReplayPresented else { return }
        isReplayPresented = true
    }

    func finishReplay() {
        isReplayPresented = false
    }

    /// Completes the first-run tour through the shared store. Completion is
    /// applied locally only when the server confirms the write; a failure
    /// leaves the sheet open and retryable.
    func completeFirstRun(
        session: SessionStore.Session,
        sessionStore: SessionStore
    ) async {
        guard loadState == .loaded,
              !tourCompleted,
              !isReplayPresented,
              !store.isSaving
        else { return }
        guard sessionStore.isCurrent(session.client) else { return }
        await store.complete(client: session.client)
        guard loadedSessionID == session.id else { return }
        if store.tourCompleted {
            tourCompleted = true
        }
    }

    /// Lets an offline viewer close a failed first-run save and use the app
    /// without recording false completion. The next launch prompts again
    /// because the account preference remains unfinished.
    func deferFirstRun() {
        guard loadState == .loaded, !tourCompleted, !store.isSaving else { return }
        didDeferFirstRun = true
    }

    /// Handles a sheet dismissal initiated outside the tour buttons, such as
    /// Escape when focus is not inside the tour content. No completion is
    /// written.
    func dismissPresented() {
        if isReplayPresented {
            finishReplay()
        } else if showsFirstRun, !store.isSaving {
            didDeferFirstRun = true
        }
    }

    private func resetForSession(_ sessionID: UUID) {
        loadedSessionID = sessionID
        store = OnboardingStore()
        loadState = .idle
        tourCompleted = false
        loadAuthExpired = false
        isReplayPresented = false
        didDeferFirstRun = false
    }

    private func releaseCancelledLoad(for sessionID: UUID) {
        guard loadedSessionID == sessionID, loadState == .loading else { return }
        loadedSessionID = nil
        loadState = .idle
    }

    private static func tourCompleted(in response: PreferencesResponse) -> Bool {
        guard let preference = response.preferences.first(where: {
            $0.key == "onboarding.tour_completed"
        }) else { return false }
        return preference.boolValue ?? false
    }
}
