import Foundation
import Observation

/// Explicit state of the account-scoped onboarding preference read.
///
/// Only `.loaded` proves whether the account has completed the tour. `.idle`,
/// `.loading` and `.unavailable` are unknown and never open first-run UI.
public enum OnboardingLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case unavailable
}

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

    /// Focused tour action for keyboard input. Escape always skips or closes
    /// locally like the Skip control instead of starting a completion write.
    public enum Action: Equatable, Sendable {
        case next
        case back
        case skipLocally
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

    /// Maps keyboard input to a tour action. Escape maps to the local skip
    /// path in both reading directions; forward on the last step finishes.
    public func action(for key: Key, isRightToLeft: Bool) -> Action {
        switch command(for: key, isRightToLeft: isRightToLeft) {
        case .next:
            return .next
        case .back:
            return .back
        case .finish:
            return key == .escape ? .skipLocally : .finish
        }
    }

    /// While a save is pending, only the explicit Skip equivalent is available.
    public func action(for key: Key, isRightToLeft: Bool, isSaving: Bool) -> Action? {
        guard !isSaving || key == .escape else { return nil }
        return action(for: key, isRightToLeft: isRightToLeft)
    }

    private var forwardCommand: Command {
        isLastStep ? .finish : .next
    }
}

/// Tracks the account-scoped welcome-tour preference. Local completion only
/// changes after the server confirms the write; failures stay retryable.
/// Unknown or unreachable reads never count as an explicit first-run state.
/// A viewer-owned store binds to its first client and ignores other clients;
/// replacing the viewer requires an explicit new `bind(to:)` call. Late results
/// are fenced by binding generation and per-request tokens.
@MainActor
@Observable
public final class OnboardingStore {
    public typealias LoadState = OnboardingLoadState

    private struct SaveAttempt: Sendable {
        let token: UUID
        let binding: UInt64
    }

    public private(set) var loadState: LoadState = .idle
    public private(set) var tourCompleted = false
    public private(set) var isSaving = false
    public private(set) var saveFailed = false
    public private(set) var authExpired = false
    /// A local dismissal applies only to this loaded session; it never records
    /// completion and resets with the bound viewer.
    public private(set) var didDeferFirstRun = false

    @ObservationIgnored private var boundNamespace: UUID?
    @ObservationIgnored private var bindingGeneration: UInt64 = 0
    @ObservationIgnored private var loadToken: UUID?
    @ObservationIgnored private var saveToken: UUID?
    @ObservationIgnored private var completionTask: Task<Void, Never>?
    @ObservationIgnored private var authRevision: UInt64 = 0
    @ObservationIgnored private var completionRevision: UInt64 = 0

    public init() {}

    public var isLoaded: Bool { loadState == .loaded }
    public var isLoading: Bool { loadState == .loading }

    /// First run is shown only after a successful read explicitly reports the
    /// account has not completed the tour, and only until this session defers it.
    public var shouldShowTour: Bool {
        loadState == .loaded && !tourCompleted && !didDeferFirstRun
    }

    /// Explicitly binds the store to one signed-in viewer. A viewer-owned store
    /// claims its first client once; calling this with a different client is the
    /// trusted replacement path, resetting viewer state and invalidating every
    /// late load or completion from the previous binding.
    public func bind(to client: MarinerClient) {
        let namespace = client.cacheNamespace
        guard boundNamespace != namespace else { return }
        completionTask?.cancel()
        completionTask = nil
        loadToken = nil
        saveToken = nil
        boundNamespace = namespace
        bindingGeneration &+= 1
        authRevision &+= 1
        completionRevision &+= 1
        loadState = .idle
        tourCompleted = false
        isSaving = false
        saveFailed = false
        authExpired = false
        didDeferFirstRun = false
    }

    /// Reads the preference when the current viewer has no settled result.
    /// A previous unavailable read is retryable on reconnect or foregrounding.
    /// If an earlier cancelled load is still settling while the store reports
    /// loading, the foreground retry starts a new owned read rather than being
    /// dropped when the old task finishes.
    public func loadIfNeeded(client: MarinerClient) async {
        guard !Task.isCancelled, ownsBinding(client) else { return }
        switch loadState {
        case .idle, .unavailable, .loading:
            await load(client: client)
        case .loaded:
            return
        }
    }

    public func load(client: MarinerClient) async {
        guard !Task.isCancelled, ownsBinding(client) else { return }
        let namespace = client.cacheNamespace
        let binding = bindingGeneration
        let token = UUID()
        loadToken = token
        let startAuthRevision = authRevision
        let startCompletionRevision = completionRevision
        if loadState != .loaded {
            loadState = .loading
        }
        let outcome = await StoreOperation.cancellable { try await client.preferences() }
        guard boundNamespace == namespace,
              bindingGeneration == binding,
              loadToken == token
        else { return }
        loadToken = nil
        guard let outcome else {
            if loadState == .loading {
                loadState = .idle
            }
            return
        }
        switch outcome {
        case let .success(snapshot):
            HomeResumePreference(client: client, preferences: snapshot.preferences, initial: true).publish()
            if authRevision == startAuthRevision {
                authExpired = false
            }
            if completionRevision == startCompletionRevision {
                tourCompleted = Self.tourCompleted(in: snapshot)
            }
            loadState = .loaded
            saveFailed = false
        case .unauthorized:
            recordExpiry()
            loadState = .unavailable
        case .failure:
            // A failed read is unknown, not an explicit first-run state. Keep a
            // previously settled snapshot rather than downgrading it.
            if loadState != .loaded {
                loadState = .unavailable
            }
            MarinerLog.store.info("Onboarding preferences unavailable; keeping local state")
        }
    }

    /// Records a local dismissal for the loaded viewer without writing or
    /// claiming completion. The next launch or viewer still consults the server.
    public func deferFirstRun() {
        guard loadState == .loaded, !tourCompleted else { return }
        didDeferFirstRun = true
    }

    /// First-run Skip dismisses locally immediately. When no attempt has failed
    /// yet it also records completion in the background, never blocking the UI;
    /// a failed or pending write is never duplicated by Skip.
    public func skipFirstRun(client: MarinerClient) {
        guard !Task.isCancelled, ownsBinding(client) else { return }
        guard loadState == .loaded, !tourCompleted else { return }
        didDeferFirstRun = true
        guard !isSaving, !saveFailed else { return }
        beginCompletion(client: client)
    }

    public func complete(client: MarinerClient) async {
        guard let attempt = beginSaveState(client: client) else { return }
        await performCompletion(client: client, attempt: attempt)
    }

    /// Starts one background completion attempt so the tour controls stay
    /// responsive while the write is in flight.
    public func beginCompletion(client: MarinerClient) {
        guard let attempt = beginSaveState(client: client) else { return }
        completionTask?.cancel()
        completionTask = Task { [weak self] in
            guard let self else { return }
            await self.performCompletion(client: client, attempt: attempt)
        }
    }

    /// Stops an in-flight completion attempt without recording completion.
    public func cancelCompletion() {
        guard isSaving || completionTask != nil else { return }
        completionTask?.cancel()
        completionTask = nil
        saveToken = nil
        isSaving = false
    }

    private func beginSaveState(client: MarinerClient) -> SaveAttempt? {
        guard !Task.isCancelled, ownsBinding(client) else { return nil }
        guard !isSaving, !tourCompleted else { return nil }
        let attempt = SaveAttempt(token: UUID(), binding: bindingGeneration)
        saveToken = attempt.token
        isSaving = true
        saveFailed = false
        return attempt
    }

    private func performCompletion(client: MarinerClient, attempt: SaveAttempt) async {
        let namespace = client.cacheNamespace
        let startAuthRevision = authRevision
        let outcome = await StoreOperation.cancellable {
            try await client.setPreference(
                key: "onboarding.tour_completed",
                value: .bool(true)
            )
        }
        guard boundNamespace == namespace,
              bindingGeneration == attempt.binding,
              saveToken == attempt.token
        else { return }
        saveToken = nil
        isSaving = false
        completionTask = nil
        guard let outcome else {
            // Cancellation leaves completion untouched and retryable.
            return
        }
        switch outcome {
        case .success:
            if authRevision == startAuthRevision {
                authExpired = false
            }
            tourCompleted = true
            completionRevision &+= 1
            saveFailed = false
        case .unauthorized:
            recordExpiry()
            saveFailed = false
        case .failure:
            if !tourCompleted {
                saveFailed = true
            }
        }
    }

    /// Claims an unbound store for its first viewer; an already bound store
    /// never implicitly switches to another client.
    private func ownsBinding(_ client: MarinerClient) -> Bool {
        if boundNamespace == nil {
            bind(to: client)
        }
        return boundNamespace == client.cacheNamespace
    }

    private func recordExpiry() {
        authRevision &+= 1
        authExpired = true
    }

    private static func tourCompleted(in response: PreferencesResponse) -> Bool {
        guard let preference = response.preferences.first(where: {
            $0.key == "onboarding.tour_completed"
        }) else { return false }
        return preference.boolValue ?? false
    }
}
