import Foundation
import MarinerKit

extension PlayerModel {
    func configureSystemIntegration() {
        systemIntegration.start(
            player: player,
            onPlay: { [weak self] in
                self?.togglePlayback()
            },
            onPause: { [weak self] in
                self?.player.pause()
            },
            onSeek: { [weak self] target in
                guard let self, let client = self.client else { return }
                Task { @MainActor [weak self] in
                    await self?.seek(to: target, client: client)
                }
            }
        )
        updateSystemNowPlaying()
    }

    func updateSystemNowPlaying() {
        systemIntegration.updateNowPlaying(
            title: item?.displayTitle,
            subtitle: item?.contextLabel,
            position: position,
            duration: duration,
            isPlaying: isPlaying
        )
    }
}
