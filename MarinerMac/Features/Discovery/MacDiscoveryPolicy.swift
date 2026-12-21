import Foundation
import MarinerKit

/// Pure policy for the macOS discovery surfaces (Genres, People and Activity).
/// Full navigation exposes the directory and discovery routes; simple and kid
/// profiles never see the destinations, cannot open genre or person routes and
/// do not get the People search scope or person links from Search.
enum MacDiscoveryPolicy {
    static func isDiscoveryAvailable(for navSet: MarinerNavSet) -> Bool {
        navSet == .full
    }

    static func searchScopes(for navSet: MarinerNavSet) -> [SearchScope] {
        guard isDiscoveryAvailable(for: navSet) else {
            return SearchScope.allCases.filter { $0 != .people }
        }
        return SearchScope.allCases
    }

    static func allows(_ target: MacMediaTarget, for navSet: MarinerNavSet) -> Bool {
        switch target {
        case .genre, .person:
            return isDiscoveryAvailable(for: navSet)
        case .item, .show, .season, .library:
            return true
        }
    }

    static func effectiveSearchScope(
        _ scope: SearchScope,
        allowedScopes: [SearchScope]
    ) -> SearchScope {
        if allowedScopes.isEmpty { return .all }
        if allowedScopes.contains(scope) { return scope }
        return allowedScopes.contains(.all) ? .all : (allowedScopes.first ?? .all)
    }

    /// Localized canonical genre name with the server name as fallback. The
    /// shared catalogue owns the 32 canonical keys; unknown provider labels
    /// keep the app's title-case fallback and empty names stay honest.
    static func genreName(_ genre: Genre, in strings: AppStrings) -> String {
        let localized = strings.genreName(genre).trimmingCharacters(in: .whitespacesAndNewlines)
        if !localized.isEmpty { return localized }
        let raw = genre.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? strings.common.untitled : raw
    }
}

/// Session fencing shared by the macOS discovery views. Every load, retry,
/// paging action and expiry handler checks the originating client is still the
/// active session before touching a store or expiring the current session.
@MainActor
enum MacDiscoverySession {
    static func isCurrent(
        _ session: SessionStore.Session,
        in sessionStore: SessionStore
    ) -> Bool {
        sessionStore.isCurrent(session.client)
    }

    static func ifCurrent(
        _ session: SessionStore.Session,
        in sessionStore: SessionStore,
        perform operation: @MainActor () async -> Void
    ) async {
        guard isCurrent(session, in: sessionStore) else { return }
        await operation()
    }

    static func handleExpiry(
        for session: SessionStore.Session,
        in sessionStore: SessionStore
    ) {
        guard isCurrent(session, in: sessionStore) else { return }
        sessionStore.handleUnauthorized(for: session.client)
    }
}
