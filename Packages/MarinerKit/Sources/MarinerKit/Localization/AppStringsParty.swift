import Foundation

extension AppStrings {
    public struct Party: Sendable {
        public let title: String
        public let start: String
        public let join: String
        public let leave: String
        public let lobby: String
        public let live: String
        public let online: String
        public let away: String
        public let ready: String
        public let waiting: String
        public let markReady: String
        public let startWatching: String
        public let everyoneReady: String
        public let waitingForOthers: String
        public let waitingForReady: String
        public let seatsReadyFormat: String
        public let watchingFormat: String
        public let you: String
        public let joinLiveTitle: String
        public let joinLiveBody: String
        public let joinLive: String
        public let partyEnded: String
        public let endedNote: String
        public let backToTitle: String
        public let backToWatching: String
        public let couldNotLoad: String
        public let emptyTitle: String
        public let emptyMessage: String
        public let actionFailed: String
        public let startedByFormat: String
        public let chatTitle: String
        public let chatPlaceholder: String
        public let send: String
        public let pausedByFormat: String
        public let youPaused: String
        public let pausedTitle: String
        public let resumeTogether: String
        public let joinWatchingFormat: String
        public let synced: String
        public let cancel: String
        public let leaveConfirmTitle: String
        public let leaveConfirmBody: String
        public let leaving: String
        public let leaveParty: String
        public let notAMember: String
        public let streamFailed: String
        public let chatOpen: String
        public let chatOpenUnreadFormat: String
        public let chatReactedLineFormat: String
        public let chatReactWithFormat: String
        public let chatPreviewFormat: String
        public let chatSendFailed: String
        public let chatEmptyRoom: String
        public let sharedSubtitlesNote: String
        public let sharedSubtitlesUpdating: String
        public let sharedSubtitlesFailed: String
        public let sharedSubtitlesNone: String
        public let sharedSubtitlesClear: String
        public let speedNote: String
        public let qualityNote: String
    }

    public func partySeatsReady(_ ready: Int, _ present: Int) -> String {
        String(format: party.seatsReadyFormat, ready, present)
    }

    public func partyWatching(_ count: Int) -> String {
        String(format: party.watchingFormat, count)
    }

    public func partyStartedBy(_ name: String) -> String {
        String(format: party.startedByFormat, name)
    }

    public func partyJoinWatching(_ count: Int) -> String {
        String(format: party.joinWatchingFormat, count)
    }

    public func partyChatOpenUnread(_ count: Int) -> String {
        String(format: party.chatOpenUnreadFormat, count)
    }

    public func partyChatReactedLine(_ name: String, _ emoji: String) -> String {
        String(format: party.chatReactedLineFormat, name, emoji)
    }

    public func partyChatReactWith(_ emoji: String) -> String {
        String(format: party.chatReactWithFormat, emoji)
    }

    public func partyChatPreview(_ name: String, _ body: String) -> String {
        String(format: party.chatPreviewFormat, name, body)
    }
}
