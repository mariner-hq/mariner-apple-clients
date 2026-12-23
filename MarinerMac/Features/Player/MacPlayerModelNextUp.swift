import Foundation
import MarinerKit

/// Next-up offer lifecycle and end-of-playback routing for `MacPlayerModel`.
extension MacPlayerModel {
    var isNextUpSuspended: Bool { nextUpSuspended }

    /// While the full player is minimized, Next Up waits instead of starting a
    /// hidden countdown or swapping the mini-player item. Expanding resumes the
    /// remaining wait on the same offer.
    func setNextUpSuspended(_ suspended: Bool) {
        guard nextUpSuspended != suspended else { return }
        nextUpSuspended = suspended
        guard let offer = nextOffer else { return }
        if suspended {
            countdownTask?.cancel()
            countdownTask = nil
        } else if offer.remaining != nil, !offer.isSaving, !engine.isTornDown {
            startCountdown(for: offer)
        }
    }

    func clearOffer() {
        countdownTask?.cancel()
        countdownTask = nil
        nextOffer?.dismiss()
        nextOffer = nil
    }

    func dismissNextUp(_ offer: NextUpOffer) {
        guard nextOffer === offer else { return }
        clearOffer()
    }

    func playNext(_ offer: NextUpOffer) async {
        guard nextOffer === offer, !isOfflinePlayback, !engine.isTornDown,
              !nextUpSuspended, !authExpired, !Task.isCancelled, phase == .ready,
              let client else { return }
        await load(itemId: offer.item.id, client: client)
    }

    func setAutoplay(_ enabled: Bool, for offer: NextUpOffer) {
        guard nextOffer === offer, !offer.isSaving, let client else { return }
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            await offer.setAutoplay(enabled, client: client)
            guard let self, self.nextOffer === offer, !Task.isCancelled else { return }
            if offer.authExpired { self.engine.markAuthExpired() }
            self.settings.autoplayNext = offer.autoplay
            if !self.nextUpSuspended {
                self.startCountdown(for: offer)
            }
        }
    }

    private func startCountdown(for offer: NextUpOffer) {
        guard !nextUpSuspended, offer.remaining != nil else { return }
        countdownTask = Task { [weak self] in
            guard await offer.countDown(), let self, self.nextOffer === offer,
                  !self.nextUpSuspended, !Task.isCancelled else { return }
            // Preparing the next episode cancels outstanding timers, not this load.
            self.countdownTask = nil
            await self.playNext(offer)
        }
    }

    func playbackEnded() {
        guard !didFinish else { return }
        didFinish = true
        resolveFinish()
    }

    func resolveFinish() {
        guard didFinish, !awaitingNextUp else { return }
        if !isOfflinePlayback, let nextUp {
            let offer = NextUpOffer(item: nextUp, preferences: settings)
            nextOffer = offer
            if !nextUpSuspended {
                startCountdown(for: offer)
            }
        }
    }

    var finishShouldDismiss: Bool {
        guard didFinish, !awaitingNextUp, nextUp == nil, !authExpired else { return false }
        return settings.onFinish == "home" || settings.onFinish == "details"
    }

}
