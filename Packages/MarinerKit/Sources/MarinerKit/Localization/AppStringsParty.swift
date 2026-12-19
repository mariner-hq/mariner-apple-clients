import Foundation

extension AppStrings {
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
