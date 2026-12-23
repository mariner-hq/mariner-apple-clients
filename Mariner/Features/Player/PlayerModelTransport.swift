import MarinerKit

/// Transport, chapter, rate, quality and subtitle-session commands for one
/// solo playback session. Volume lives with `PlayerModel` so load resets stay
/// visible beside playback state.
extension PlayerModel {
    func setPlaying(_ play: Bool) {
        startup.pausedByViewer = !play
        if play {
            engine.play()
        } else {
            engine.pause()
        }
    }

    func togglePlayback() {
        guard phase == .ready else { return }
        setPlaying(!isPlaying)
    }

    func skip(by seconds: Double) async {
        await seek(to: position + seconds)
    }

    func skipMarker(_ marker: MediaMarker) async {
        guard let end = marker.endSeconds else { return }
        await seek(to: end)
    }

    /// Jumps to a chapter's start through the engine's content timeline, so
    /// HLS window restarts and rate preservation stay in one place. Chapter
    /// ends are never used or inferred for seeking. A selection captured for
    /// an earlier item or load generation (for example after autoplay advances)
    /// is ignored instead of seeking the replacement item.
    func selectChapter(_ chapter: MediaMarker, state: ChapterState) async {
        guard isCurrent(state.generation),
              state.itemID == itemId,
              chapters.contains(chapter)
        else { return }
        await seek(to: chapter.startSeconds)
    }

    @discardableResult
    func setPlaybackRate(_ rate: Double) -> Bool {
        engine.setPlaybackRate(rate)
    }

    @discardableResult
    func setQualityCap(_ cap: PlaybackQualityCap?) -> Bool {
        engine.setQualityCap(cap)
    }

    @discardableResult
    func setSubtitleSyncOffset(_ seconds: Double) -> Double {
        subtitleSession.setSyncOffset(seconds)
        return subtitleSession.syncOffset
    }

    @discardableResult
    func adjustSubtitleSyncOffset(by delta: Double) -> Double {
        subtitleSession.adjustSyncOffset(by: delta)
        return subtitleSession.syncOffset
    }

    func resetSubtitleSyncOffset() {
        subtitleSession.setSyncOffset(0)
    }

    func setSubtitleStyle(_ style: SubtitleStyle) {
        subtitleSession.setStyle(style)
    }

    func seek(to target: Double) async {
        await engine.seek(toContentSeconds: target)
    }
}
