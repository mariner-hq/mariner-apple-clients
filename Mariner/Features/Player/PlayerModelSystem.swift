import Foundation
import MarinerKit

extension PlayerModel {
    func configureSystemIntegration() {
        systemIntegration.start(
            player: avPlayer,
            onPlay: { [weak self] in
                self?.togglePlayback()
            },
            onPause: { [weak self] in
                self?.engine.pause()
            },
            onSeek: { [weak self] target in
                Task { @MainActor [weak self] in
                    await self?.seek(to: target)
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
