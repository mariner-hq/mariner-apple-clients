import Foundation
import MarinerKit

extension PlayerModel {
    func configureSystemIntegration() {
        systemIntegration?.start(
            player: avPlayer,
            engine: engine,
            onPlay: { [weak self] in self?.engine.play() },
            onPause: { [weak self] in self?.engine.pause() },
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
