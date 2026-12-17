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

    public private(set) var state: State
    public private(set) var downloads: DownloadsStore?
    public var offlineRemovalFailed: Bool { failedRemoval != nil }
    private let offline: SessionDownloads
    private var failedRemoval: DownloadsStore?
    @ObservationIgnored private var removalID: UUID?
    @ObservationIgnored private(set) var removalTask: Task<Void, Never>?
    /// A one-line message for the login screen (expired session, sign-in
    /// notices). Cleared on the next successful sign-in.
    public private(set) var notice: String?

    private let persistence: any SessionPersistence
    private let urlSession: URLSession
    private let userAgent: String
    @ObservationIgnored private var pendingValidation: UUID?
    @ObservationIgnored private var loginAttempt: UUID?

    /// Synchronous teardown hook. Profile refreshes keep the same session and
    /// do not trigger account-scoped cleanup.
    @ObservationIgnored public var onSessionChange: (@MainActor (Session?, Session?) -> Void)?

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
        offline: SessionDownloads
    ) {
        self.offline = offline
        self.persistence = persistence
        self.urlSession = session
        self.userAgent = userAgent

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
        } else {
            self.state = .signedOut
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

        notice = nil
        do {
            try persistence.save(
                PersistedSession(
                    serverURL: serverURL,
                    token: result.auth.token,
                    deviceToken: result.deviceToken,
                    user: result.auth.user
                )
            )
        } catch {
            // A failed replacement must not leave the previous account
            // available for optimistic restore.
            persistence.clear()
            notice = AppLanguage.strings.errors.sessionNotSaved
            MarinerLog.session.error("Saving the signed-in session failed")
        }
        replaceSession(with: active)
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
            state = .signedIn(refreshed)
            do {
                try persistence.save(
                    PersistedSession(
                        serverURL: refreshed.serverURL,
                        token: refreshed.token,
                        deviceToken: refreshed.deviceToken,
                        user: user
                    )
                )
            } catch {
                MarinerLog.session.error("Saving the validated session failed")
            }
        } catch MarinerError.unauthorized {
            handleUnauthorized(for: active.client)
        } catch {
            MarinerLog.session.info("Session validation deferred: server unreachable or offline")
        }
    }

    /// Signs out and clears persisted credentials. The server logout call is
    /// best-effort so sign-out works offline and never blocks the UI.
    public func signOut() {
        loginAttempt = nil
        if case let .signedIn(active) = state {
            if let downloads { removeOfflineCopies(downloads) }
            let client = active.client
            Task { try? await client.logout() }
        }
        persistence.clear()
        notice = nil
        replaceSession(with: nil)
    }

    public func signOut(for client: MarinerClient) {
        guard isCurrent(client) else { return }
        signOut()
    }

    public func retryOfflineRemoval() {
        guard currentSession == nil, let failedRemoval else { return }
        removeOfflineCopies(failedRemoval)
    }

    private func removeOfflineCopies(_ downloads: DownloadsStore) {
        let id = UUID()
        removalID = id
        failedRemoval = nil
        let purge = offline.purge(downloads)
        removalTask = Task { [weak self] in
            let removed = await purge.value
            guard let self, removalID == id, currentSession == nil else { return }
            if !removed { failedRemoval = downloads }
        }
    }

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
        state = .signedIn(updated)
        do {
            try persistence.save(
                PersistedSession(
                    serverURL: updated.serverURL,
                    token: updated.token,
                    deviceToken: updated.deviceToken,
                    user: user
                )
            )
        } catch {
            notice = AppLanguage.strings.errors.sessionNotSaved
            MarinerLog.session.error("Updating the persisted profile failed")
        }
        return true
    }

    public func clearNotice() {
        notice = nil
    }

    private func expireSession() {
        persistence.clear()
        notice = AppLanguage.strings.errors.unauthorized
        replaceSession(with: nil)
    }

    private func replaceSession(with next: Session?) {
        let previous = currentSession
        pendingValidation = nil
        guard previous?.id != next?.id else { return }
        downloads?.invalidate()
        if next != nil {
            removalID = nil
            removalTask = nil
            failedRemoval = nil
        }
        downloads = next.map(offline.open)
        state = next.map(State.signedIn) ?? .signedOut
        onSessionChange?(previous, next)
    }
}
