import Foundation
import Observation

/// Owns the signed-in session: restores it from Keychain, signs in against a
/// Mariner server, validates it on launch, and clears it on sign-out or expiry.
///
/// Shared across platforms so iOS, macOS, and tvOS apps use one auth flow.
@MainActor
@Observable
public final class SessionStore {
    public struct Session: Sendable, Identifiable {
        /// A new identity for every login or restore, stable through profile edits.
        public var id: UUID { client.cacheNamespace }
        public let serverURL: URL
        public let token: String
        public let deviceToken: String?
        public let user: User
        public let client: MarinerClient

        public init(
            serverURL: URL,
            token: String,
            deviceToken: String?,
            user: User,
            client: MarinerClient
        ) {
            self.serverURL = serverURL
            self.token = token
            self.deviceToken = deviceToken
            self.user = user
            self.client = client
        }
    }

    public enum SignOutReason: Sendable {
        case userInitiated
        case expired
    }

    public enum State: Sendable {
        case signedOut
        case signedIn(Session)
    }

    /// A signed-in persistence failure scoped to one live session. Sign-in
    /// failures leave the session in memory only; validation and profile save
    /// failures leave the persisted profile older than the live session.
    public struct PersistenceWarning: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            case unsavedSession
            case staleProfile
        }

        /// Identity of this warning instance, used to ignore retired actions.
        public let id: UUID
        /// The live session this warning belongs to.
        public let sessionID: UUID
        public let kind: Kind
    }

    public private(set) var state: State
    public private(set) var downloads: DownloadsStore?
    /// Exact-ID metadata enrichment cache scoped to the live session identity.
    public private(set) var itemEnrichment: LocalItemEnrichmentStore?
    /// Retained for source compatibility with the previous sign-in cleanup
    /// affordance. Explicit sign-out no longer schedules local copy removal, so
    /// this compatibility property stays false.
    public var offlineRemovalFailed: Bool { false }
    private let offline: SessionDownloads
    /// A one-line message for the login screen (expired session, sign-in
    /// notices). Cleared on the next successful sign-in.
    public private(set) var notice: String?
    /// Observable signed-in persistence warning scoped to the live session.
    public private(set) var persistenceWarning: PersistenceWarning?

    private let persistence: any SessionPersistence
    private let urlSession: URLSession
    private let userAgent: String
    private let enrichmentPolicy: LocalItemEnrichmentStore.Policy
    @ObservationIgnored private var pendingValidation: UUID?
    @ObservationIgnored private var loginAttempt: UUID?
    @ObservationIgnored private var unsavedSessionID: UUID?
    @ObservationIgnored private var noticeIsSessionNotSaved = false

    /// Synchronous teardown hook. Profile refreshes keep the same session and
    /// do not trigger account-scoped cleanup.
    @ObservationIgnored public var onSessionChange: (@MainActor (Session?, Session?) -> Void)?

    /// Starts scoped session cleanup (player, reader release, final progress)
    /// synchronously before an explicit sign-out clears local state. The
    /// returned task completes when that cleanup finishes; remote logout waits
    /// for it with a bounded timeout.
    @ObservationIgnored public var onSessionTeardown: (@MainActor (Session) -> Task<Void, Never>?)?

    /// Test seam for the bounded wait between local sign-out and best-effort
    /// remote logout. Production uses a short fixed ceiling.
    @ObservationIgnored var signOutCleanupTimeout: Duration = .seconds(2)

    /// Test seam for the monotonic deadline wait used by the sign-out cleanup
    /// boundary. Production sleeps with `ContinuousClock`; tests inject a
    /// controlled gate instead of depending on host scheduling.
    @ObservationIgnored var signOutCleanupSleep: @Sendable (Duration) async throws -> Void = {
        try await ContinuousClock().sleep(for: $0)
    }

    public convenience init(
        persistence: any SessionPersistence = KeychainSessionPersistence(),
        session: URLSession = .mariner(),
        userAgent: String = MarinerClient.defaultUserAgent
    ) {
        self.init(persistence: persistence, session: session, userAgent: userAgent, offline: SessionDownloads())
    }

    init(
        persistence: any SessionPersistence,
        session: URLSession,
        userAgent: String = MarinerClient.defaultUserAgent,
        offline: SessionDownloads,
        enrichmentPolicy: LocalItemEnrichmentStore.Policy = .standard
    ) {
        self.offline = offline
        self.persistence = persistence
        self.urlSession = session
        self.userAgent = userAgent
        self.enrichmentPolicy = enrichmentPolicy

        if let saved = persistence.load() {
            let client = MarinerClient(
                baseURL: saved.serverURL,
                token: saved.token,
                deviceToken: saved.deviceToken,
                session: session,
                userAgent: userAgent
            )
            self.state = .signedIn(
                Session(
                    serverURL: saved.serverURL,
                    token: saved.token,
                    deviceToken: saved.deviceToken,
                    user: saved.user,
                    client: client
                )
            )
            pendingValidation = client.cacheNamespace
            downloads = currentSession.map(offline.open)
            if let active = currentSession {
                let enrichment = LocalItemEnrichmentStore(
                    namespace: active.id,
                    policy: enrichmentPolicy
                )
                itemEnrichment = enrichment
                configureItemEnrichment(enrichment, session: active)
            }
        } else {
            self.state = .signedOut
        }
    }

    private func configureItemEnrichment(
        _ enrichment: LocalItemEnrichmentStore,
        session active: Session
    ) {
        let sessionID = active.id
        enrichment.onUnauthorized = { [weak self] namespace in
            guard let self, namespace == sessionID,
                  let current = self.currentSession,
                  current.id == namespace
            else { return }
            self.handleUnauthorized(for: current.client)
        }
    }

    public var currentSession: Session? {
        if case let .signedIn(session) = state { return session }
        return nil
    }

    public func isCurrent(_ client: MarinerClient) -> Bool {
        currentSession?.id == client.cacheNamespace
    }

    /// Signs in against `serverAddress`. The token and device token are stored
    /// through Keychain; the returned user is also cached for offline launch.
    @discardableResult
    public func signIn(serverAddress: String, username: String, password: String) async throws -> User {
        guard let serverURL = ServerAddress.normalize(serverAddress) else {
            throw MarinerError.invalidServerAddress
        }
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUsername.isEmpty, !password.isEmpty else {
            throw MarinerError.server(
                status: 400,
                code: "invalid_input",
                message: AppLanguage.strings.login.enterCredentials
            )
        }

        let attempt = UUID()
        loginAttempt = attempt
        defer { if loginAttempt == attempt { loginAttempt = nil } }
        let anonymous = MarinerClient(
            baseURL: serverURL,
            session: urlSession,
            userAgent: userAgent
        )
        let result = try await anonymous.login(username: trimmedUsername, password: password)
        try Task.checkCancellation()
        guard loginAttempt == attempt else { throw CancellationError() }
        let client = anonymous.authenticated(
            token: result.auth.token,
            deviceToken: result.deviceToken
        )
        let active = Session(
            serverURL: serverURL,
            token: result.auth.token,
            deviceToken: result.deviceToken,
            user: result.auth.user,
            client: client
        )

        setNotice(nil)
        var persistenceFailed = false
        do {
            try save(active)
        } catch {
            // A failed replacement must not leave the previous account
            // available for optimistic restore.
            persistence.clear()
            setNotice(AppLanguage.strings.errors.sessionNotSaved, sessionNotSaved: true)
            MarinerLog.session.error("Saving the signed-in session failed")
            persistenceFailed = true
        }
        replaceSession(with: active)
        if persistenceFailed {
            recordPersistenceFailure(.unsavedSession, for: active)
        } else {
            markPersisted(active)
        }
        return result.auth.user
    }

    /// Validates a restored session once per launch. A 401 signs the user out;
    /// network failures keep the cached session usable offline.
    public func validateRestoredSession() async {
        guard let active = currentSession, pendingValidation == active.id else { return }
        pendingValidation = nil

        do {
            let user = try await active.client.me()
            guard let current = currentSession, current.id == active.id else { return }
            guard user.id == active.user.id else {
                expireSession()
                return
            }
            guard current.user == active.user else { return }
            let refreshed = Session(
                serverURL: current.serverURL,
                token: current.token,
                deviceToken: current.deviceToken,
                user: user,
                client: current.client
            )
            let accessChanged = current.user.profile.id != user.profile.id
                || current.user.profile.kind != user.profile.kind
                || current.user.profile.maxContentRating != user.profile.maxContentRating
            state = .signedIn(refreshed)
            if accessChanged {
                invalidateDerivedMetadata(for: current.client)
            }
            do {
                try save(refreshed)
                markPersisted(refreshed)
            } catch {
                recordPersistenceFailure(.staleProfile, for: refreshed)
                MarinerLog.session.error("Saving the validated session failed")
            }
        } catch MarinerError.unauthorized {
            handleUnauthorized(for: active.client)
        } catch {
            MarinerLog.session.info("Session validation deferred: server unreachable or offline")
        }
    }

    /// Signs out and clears persisted credentials immediately. Any scoped
    /// player cleanup starts synchronously first so authenticated reader
    /// release and final progress can finish before the best-effort remote
    /// logout; that logout waits for cleanup only up to a bounded ceiling.
    public func signOut() {
        loginAttempt = nil
        let retiring = downloads
        var logoutClient: MarinerClient?
        var teardown: Task<Void, Never>?
        if case let .signedIn(active) = state {
            // Cancel monitoring, transfers, probes and resume writes before
            // playback teardown. Saved copies, metadata and resume stay on disk.
            retiring?.prepareOutgoingCheckpoint()
            downloads?.invalidate()
            logoutClient = active.client
            teardown = onSessionTeardown?(active)
            if teardown == nil {
                retiring?.finishOutgoingCheckpoint()
            }
        }
        persistence.clear()
        setNotice(nil)
        replaceSession(with: nil)
        guard let logoutClient else { return }
        let timeout = signOutCleanupTimeout
        let sleep = signOutCleanupSleep
        Task { [weak retiring] in
            if let teardown {
                await Self.waitForSignOutTeardown(
                    teardown,
                    timeout: timeout,
                    sleep: sleep,
                    onFinish: { [weak retiring] in
                        retiring?.finishOutgoingCheckpoint()
                    }
                )
            }
            try? await logoutClient.logout()
        }
    }

    private static func waitForSignOutTeardown(
        _ teardown: Task<Void, Never>,
        timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        onFinish: @escaping @MainActor () -> Void
    ) async {
        // Either path can finish the stream. A slow reader release may finish
        // later without keeping logout blocked or resuming a waiter twice.
        let (signal, continuation) = AsyncStream<Void>.makeStream()
        Task { @MainActor in
            await teardown.value
            onFinish()
            continuation.finish()
        }
        let deadline = Task { @MainActor in
            do {
                try await sleep(timeout)
                onFinish()
                continuation.finish()
            } catch {
                // Teardown completed before the deadline; the timer is retired.
            }
        }
        var iterator = signal.makeAsyncIterator()
        _ = await iterator.next()
        deadline.cancel()
    }

    public func signOut(for client: MarinerClient) {
        guard isCurrent(client) else { return }
        signOut()
    }

    /// No-op compatibility shim: explicit sign-out never schedules local
    /// copy removal, so there is no sign-out cleanup failure to retry.
    public func retryOfflineRemoval() {}

    /// Compatibility for synchronous callers acting on the current session.
    public func handleUnauthorized() {
        guard case .signedIn = state else { return }
        expireSession()
    }

    /// Asynchronous callers must supply the client that made the request.
    public func handleUnauthorized(for client: MarinerClient) {
        guard isCurrent(client) else { return }
        expireSession()
    }

    /// Replaces the cached viewer profile after a profile/theme/preference
    /// mutation returns a fresh `ProfileResponse`.
    public func updateProfile(_ profile: UserProfile) {
        guard let client = currentSession?.client else { return }
        updateProfile(profile, for: client)
    }

    @discardableResult
    public func updateProfile(_ profile: UserProfile, for client: MarinerClient) -> Bool {
        guard let active = currentSession, isCurrent(client),
              profile.id == active.user.profile.id else { return false }
        let user = User(
            id: active.user.id,
            username: active.user.username,
            displayName: active.user.displayName,
            isAdmin: active.user.isAdmin,
            profile: profile
        )
        let updated = Session(
            serverURL: active.serverURL,
            token: active.token,
            deviceToken: active.deviceToken,
            user: user,
            client: active.client
        )
        let accessChanged = active.user.profile.kind != profile.kind
            || active.user.profile.maxContentRating != profile.maxContentRating
        state = .signedIn(updated)
        if accessChanged {
            invalidateDerivedMetadata(for: active.client)
        }
        do {
            try save(updated)
            markPersisted(updated)
        } catch {
            recordPersistenceFailure(.staleProfile, for: updated)
            setNotice(AppLanguage.strings.errors.sessionNotSaved, sessionNotSaved: true)
            MarinerLog.session.error("Updating the persisted profile failed")
        }
        return true
    }

    private func invalidateDerivedMetadata(for client: MarinerClient) {
        itemEnrichment?.invalidateCache(for: client)
        let scope = client.cacheNamespace.uuidString
        NotificationCenter.default.post(
            name: .homeLocalItemMetadataDidInvalidate,
            object: scope
        )
        NotificationCenter.default.post(
            name: .homeFeedDidChange,
            object: scope
        )
    }

    public func clearNotice() {
        setNotice(nil)
    }

    /// Dismisses the live persistence warning. A warning from a retired
    /// session or earlier warning instance is ignored so stale actions cannot
    /// clear a newer warning.
    public func dismissPersistenceWarning(_ warning: PersistenceWarning) {
        guard isCurrentPersistenceWarning(warning) else { return }
        persistenceWarning = nil
    }

    /// Retries saving the current live session, using its current server
    /// address, tokens and user. A stale warning, sign-out or expiry is
    /// ignored; a failed retry keeps the warning in place for another attempt.
    @discardableResult
    public func retryPersistenceWarning(_ warning: PersistenceWarning) -> Bool {
        guard isCurrentPersistenceWarning(warning), let active = currentSession else {
            return false
        }
        do {
            try save(active)
        } catch {
            MarinerLog.session.error("Retrying session persistence failed")
            return false
        }
        markPersisted(active)
        return true
    }

    private func isCurrentPersistenceWarning(_ warning: PersistenceWarning) -> Bool {
        guard let active = currentSession,
              let current = persistenceWarning
        else { return false }
        return active.id == warning.sessionID
            && active.id == current.sessionID
            && current.id == warning.id
            && current.kind == warning.kind
    }

    private func save(_ session: Session) throws {
        try persistence.save(
            PersistedSession(
                serverURL: session.serverURL,
                token: session.token,
                deviceToken: session.deviceToken,
                user: session.user
            )
        )
    }

    private func setNotice(_ message: String?, sessionNotSaved: Bool = false) {
        notice = message
        noticeIsSessionNotSaved = message != nil && sessionNotSaved
    }

    private func clearSessionNotSavedNotice() {
        guard noticeIsSessionNotSaved else { return }
        setNotice(nil)
    }

    private func clearPersistenceWarning(for session: Session) {
        guard persistenceWarning?.sessionID == session.id else { return }
        persistenceWarning = nil
    }

    /// A successful save persists the full live session, so it clears the
    /// hidden unsaved status, the visible warning and any obsolete notice
    /// without touching unrelated login notices.
    private func markPersisted(_ session: Session) {
        guard currentSession?.id == session.id else { return }
        if unsavedSessionID == session.id {
            unsavedSessionID = nil
        }
        clearPersistenceWarning(for: session)
        clearSessionNotSavedNotice()
    }

    private func recordPersistenceFailure(
        _ kind: PersistenceWarning.Kind,
        for session: Session
    ) {
        guard currentSession?.id == session.id else { return }
        if kind == .unsavedSession {
            unsavedSessionID = session.id
        }
        // Dismissing a warning hides it without fixing persistence, so the
        // live session's unsaved status remains authoritative until a save
        // succeeds or the session is replaced.
        let effectiveKind: PersistenceWarning.Kind =
            kind == .staleProfile && unsavedSessionID == session.id
            ? .unsavedSession
            : kind
        if let existing = persistenceWarning, existing.sessionID == session.id {
            // Keep the warning identity stable across repeated failures.
            if existing.kind == effectiveKind || existing.kind == .unsavedSession {
                return
            }
        }
        persistenceWarning = PersistenceWarning(
            id: UUID(),
            sessionID: session.id,
            kind: effectiveKind
        )
    }

    private func expireSession() {
        persistence.clear()
        setNotice(AppLanguage.strings.errors.unauthorized)
        replaceSession(with: nil)
    }

    private func replaceSession(with next: Session?) {
        let previous = currentSession
        pendingValidation = nil
        guard previous?.id != next?.id else { return }
        persistenceWarning = nil
        unsavedSessionID = nil
        downloads?.invalidate()
        itemEnrichment?.invalidate()
        downloads = next.map(offline.open)
        let nextEnrichment = next.map {
            LocalItemEnrichmentStore(
                namespace: $0.id,
                policy: enrichmentPolicy
            )
        }
        itemEnrichment = nextEnrichment
        state = next.map(State.signedIn) ?? .signedOut
        if let next, let enrichment = nextEnrichment {
            configureItemEnrichment(enrichment, session: next)
        }
        onSessionChange?(previous, next)
    }
}
