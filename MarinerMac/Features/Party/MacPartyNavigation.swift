import MarinerKit
import Observation
import SwiftUI

/// Environment callback shape for opening a party lobby from Home or detail.
/// The signed-in shell owns the route and switches to the parties destination.
typealias MacPartyOpenAction = @MainActor @Sendable (String) -> Void

extension EnvironmentValues {
    /// Opens the lobby for one party id inside the signed-in shell.
    @Entry var macOpenParty: MacPartyOpenAction? = nil

    /// True only when the active navigation set exposes watch parties.
    @Entry var macPartyEnabled: Bool = false
}

/// Shell-owned party presentation state. Lobby and live playback are mutually
/// exclusive with each other and with the solo player presentation.
@MainActor
@Observable
final class MacPartyRoute {
    private(set) var lobbyPartyId: String?
    private(set) var livePartyId: String?
    /// Synchronous shell handoff invoked only when a real lobby-to-live
    /// transition happens, before the live overlay can mount. Opening or
    /// viewing a lobby never calls it.
    @ObservationIgnored var onWillPresentLive: (@MainActor () -> Void)?

    var isPresentingLive: Bool { livePartyId != nil }

    func openLobby(_ id: String) {
        guard let id = id.trimmedNonEmpty else { return }
        livePartyId = nil
        lobbyPartyId = id
    }

    func closeLobby() {
        lobbyPartyId = nil
    }

    /// Ignores a delayed leave completion from a lobby that is no longer open.
    func closeLobby(id: String) {
        guard lobbyPartyId == id else { return }
        lobbyPartyId = nil
    }

    func presentLive(_ id: String) {
        guard let id = id.trimmedNonEmpty, lobbyPartyId == id else { return }
        guard livePartyId != id else { return }
        onWillPresentLive?()
        livePartyId = id
    }

    func closeLive() {
        livePartyId = nil
    }

    func reset() {
        lobbyPartyId = nil
        livePartyId = nil
    }
}

/// Content presentation for the party lobby. Only a confirmed end shows the
/// ended state; failures without a snapshot stay retryable.
enum MacPartyLobbyPresentation: Equatable, Sendable {
    case loading
    case ended
    case failed(String)
    case lobby

    init(endedReason: String?, hasDetail: Bool, errorMessage: String?) {
        if endedReason != nil {
            self = .ended
        } else if hasDetail {
            self = .lobby
        } else if let errorMessage {
            self = .failed(errorMessage)
        } else {
            self = .loading
        }
    }

    var isStandaloneState: Bool {
        if case .lobby = self { return false }
        return true
    }
}

/// Pure presentation gate for the live player overlay. Live playback never
/// mounts over a retired session or without a live party id.
@MainActor
enum MacPartyPresentationPolicy {
    static func livePartyId(
        route: MacPartyRoute,
        isCurrentSession: Bool
    ) -> String? {
        guard isCurrentSession else { return nil }
        return route.livePartyId
    }

    static func blocksSoloPlayback(route: MacPartyRoute) -> Bool {
        route.livePartyId != nil
    }
}
