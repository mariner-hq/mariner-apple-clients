import Foundation
import MarinerKit

extension PlayerModel {
    func configureSystemIntegration() {
        systemIntegration?.start(
            player: avPlayer,
            engine: engine,
            onPlay: { [weak self] in self?.setPlaying(true) },
            onPause: { [weak self] in self?.setPlaying(false) },
            onToggle: { [weak self] in self?.togglePlayback() },
            onSeek: { [weak self] target in await self?.seek(to: target) }
        )
        updateSystemNowPlaying()
    }

    func updateSystemNowPlaying() {
        systemIntegration?.updateNowPlaying(
            title: item?.displayTitle,
            subtitle: item?.contextLabel,
            position: position,
            duration: duration,
            isPlaying: isPlaying,
            playbackRate: playbackRate
        )
    }
}
