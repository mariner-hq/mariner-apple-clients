import Foundation

/// Next Up suspension for the shell-owned player. While the full player is
/// minimized, Next Up waits instead of auto-advancing the session or swapping
/// the mini-player item behind the viewer's back. Expanding resumes the
/// remaining wait on the same offer.
extension PlayerModel {
    var isNextUpSuspended: Bool { nextUpSuspended }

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
}
