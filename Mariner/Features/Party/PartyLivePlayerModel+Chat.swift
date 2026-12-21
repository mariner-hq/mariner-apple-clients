import Foundation
import MarinerKit

/// Paced room chat and reactions for the live party player.
extension PartyLivePlayerModel {
    @discardableResult
    func sendChat(_ text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        chatSendFailed = false
        pendingChatCount += 1
        defer { pendingChatCount -= 1 }
        do {
            try await chatOutbox.sendText(text)
            return true
        } catch is CancellationError {
            return false
        } catch PartyChatOutboxError.cancelled {
            return false
        } catch MarinerError.unauthorized {
            engine.markAuthExpired()
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            chatSendFailed = true
            return false
        }
    }

    func sendReaction(_ emoji: String) async {
        chatSendFailed = false
        pendingChatCount += 1
        defer { pendingChatCount -= 1 }
        do {
            try await chatOutbox.sendReaction(emoji)
        } catch is CancellationError {
        } catch PartyChatOutboxError.cancelled {
        } catch MarinerError.unauthorized {
            engine.markAuthExpired()
        } catch {
            guard !Task.isCancelled else { return }
            chatSendFailed = true
        }
    }

    func setChatOpen(_ open: Bool) {
        var next = chatActivity
        next.setOpen(open, messages: detail?.recentChat ?? [])
        chatActivity = next
    }

    func dismissToast(id: Int) {
        var next = chatActivity
        next.dismissToast(id: id)
        chatActivity = next
    }

    func receiveChat(_ message: PartyChatMessage) -> PartyChatActivityChange {
        var next = chatActivity
        let change = next.receive(message, now: currentTime())
        chatActivity = next
        return change
    }

    func handleChatActivity(_ change: PartyChatActivityChange) {
        guard change.isNew else { return }
        if change.toast != nil {
            scheduleChatPrune(after: PartyChatPolicy.toastDurationSeconds)
        }
        if change.reaction != nil {
            scheduleChatPrune(after: PartyChatPolicy.reactionVisibleSeconds)
        }
    }

    private func scheduleChatPrune(after delay: TimeInterval) {
        let id = UUID()
        let task = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            var next = self.chatActivity
            if next.prune(now: self.currentTime()) {
                self.chatActivity = next
            }
            self.chatTimerTasks.removeValue(forKey: id)
        }
        chatTimerTasks[id] = task
    }
}
