import Foundation
import Observation

/// Loads and holds the server-ordered home feed for the signed-in viewer.
/// One request (`GET /api/v1/home`) feeds Home and the Libraries tab.
public extension Notification.Name {
    /// Posted after mutations that can change Home rows (favorites, resume position).
    static let homeFeedDidChange = Notification.Name("mariner.homeFeedDidChange")
    static let homeResumePreferenceDidChange = Notification.Name("mariner.homeResumePreferenceDidChange")
    /// Posted when account access changes invalidate derived Home metadata.
    static let homeLocalItemMetadataDidInvalidate = Notification.Name("mariner.homeLocalItemMetadataDidInvalidate")
}

/// A presentation hint from existing registry reads and confirmed edits.
/// Missing or newer preference values cannot promise a resume.
public struct HomeResumePreference: Sendable {
    static let key = "playback.resume_behaviour"
    let namespace: UUID
    let allowsResume: Bool
    let initial: Bool

    public init(client: MarinerClient, preferences: [PreferenceValue], initial: Bool) {
        namespace = client.cacheNamespace
        let value = preferences.last { $0.key == Self.key }?.stringValue
        allowsResume = value == "ask" || value == "resume"
        self.initial = initial
    }

    @MainActor
    public func publish() {
        NotificationCenter.default.post(name: .homeResumePreferenceDidChange, object: self)
    }
}

@MainActor
@Observable
public final class HomeStore {
    public enum State: Sendable {
        case idle
        case loading
        case loaded(HomeResponse)
        case failed(String)
    }

    public private(set) var state: State = .idle
    public private(set) var feedRevision: UInt64 = 0
    private var localItemMetadataRevision: UInt64 = 0
    @ObservationIgnored private var localItemIndex: [String: LocalItemMetadata] = [:]
    @ObservationIgnored private var localItemGeneration: UInt64 = 0
    @ObservationIgnored private var loadedNamespace: UUID?
    @ObservationIgnored private var metadataObserver: NSObjectProtocol?
    private var resumePreference: HomeResumePreference?

    /// O(1) exact-ID metadata from the current loaded video feed revision.
    /// Reads an observable revision so invalidation invalidates observation
    /// even though the index itself is kept outside observation tracking.
    public func localItemMetadata(for itemID: String) -> LocalItemMetadata? {
        _ = localItemMetadataRevision
        guard case .loaded = state, !itemID.isEmpty else { return nil }
        return localItemIndex[itemID].flatMap { $0.id == itemID ? $0 : nil }
    }

    /// Clears the derived feed metadata index so stale fallback summaries are
    /// unavailable until a fresh feed revision loads. The loaded feed rows stay
    /// intact for retry/error presentation.
    public func invalidateLocalItemMetadata() {
        localItemGeneration &+= 1
        localItemMetadataRevision &+= 1
        localItemIndex.removeAll()
    }

    private func invalidateLocalItemMetadata(for scope: String?) {
        if let scope {
            guard let loadedNamespace,
                  scope == loadedNamespace.uuidString
            else { return }
        }
        invalidateLocalItemMetadata()
    }

    public func applyResumePreference(_ preference: HomeResumePreference, client: MarinerClient) {
        guard preference.namespace == client.cacheNamespace else { return }
        // A slow first-run request must not overwrite a later Settings edit.
        if preference.initial, resumePreference?.namespace == preference.namespace,
           resumePreference?.initial == false { return }
        resumePreference = preference
    }

    public func serverAllowsResume(for client: MarinerClient) -> Bool {
        resumePreference?.namespace == client.cacheNamespace && resumePreference?.allowsResume == true
    }
    private var metadataRevision: UInt64 = 0
    /// Failure from a refresh that kept the cached feed visible. Cleared when
    /// a new request starts, succeeds, or is cancelled; initial-load failures
    /// stay in `state` instead.
    public private(set) var refreshError: String?
    /// Set when a request returns 401 so the shell can return to sign-in.
    public var authExpired: Bool { loadState.authExpired }
    private var loadState = StoreLoadState()

    public init() {
        metadataObserver = NotificationCenter.default.addObserver(
            forName: .homeLocalItemMetadataDidInvalidate,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let scope = notification.object as? String
            MainActor.assumeIsolated {
                self?.invalidateLocalItemMetadata(for: scope)
            }
        }
    }

    isolated deinit {
        if let metadataObserver {
            NotificationCenter.default.removeObserver(metadataObserver)
        }
    }

    public func load(client: MarinerClient, metadataRevision revision: UInt64) async {
        guard !Task.isCancelled else { return }
        let changed = revision != metadataRevision
        metadataRevision = revision
        await load(client: client, force: changed)
    }

    public func load(client: MarinerClient, force: Bool = false) async {
        if !force, case .loaded = state { return }
        if !force, loadState.isLoading { return }
        guard let id = loadState.startRequest() else { return }
        let indexGeneration = localItemGeneration
        let namespace = client.cacheNamespace
        loadedNamespace = namespace
        var keepsLoadedFeed = false
        switch state {
        case .idle, .failed: state = .loading
        case .loading: break
        case .loaded: keepsLoadedFeed = true
        }
        refreshError = nil
        let outcome = await StoreOperation.cancellable { try await client.home() }
        guard loadState.finishRequest(id) else { return }
        if let feed = outcome?.applyPrimary(to: &loadState) {
            if localItemGeneration == indexGeneration {
                localItemIndex = feed.localItemMetadataIndex()
            } else {
                localItemIndex.removeAll()
            }
            localItemMetadataRevision &+= 1
            state = .loaded(feed)
            feedRevision &+= 1
            refreshError = nil
        } else if keepsLoadedFeed, case .loaded = state {
            if let outcome {
                switch outcome {
                case .success:
                    break
                case .unauthorized:
                    refreshError = StoreOutcome<HomeResponse>.unauthorizedMessage
                case let .failure(message):
                    refreshError = message
                }
            }
        } else if case .loading = state {
            state = loadState.errorMessage.map(State.failed) ?? .idle
        }
    }

    public func refresh(client: MarinerClient) async {
        await load(client: client, force: true)
    }

    /// Refreshes only a feed that has already loaded. Realtime hints must not
    /// create the first Home request or replace the initial loading state.
    public func refreshIfLoaded(client: MarinerClient) async {
        guard case .loaded = state, !authExpired, !Task.isCancelled else { return }
        await refresh(client: client)
    }
}
