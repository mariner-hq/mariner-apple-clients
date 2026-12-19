import AVFoundation
import Foundation
import Testing
@testable import MarinerKit

@Suite("AVFoundation playback boundary")
@MainActor
struct AVPlaybackPlayerTests {
    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")

    // Generate a seekable four-second PCM file. Closing the writer finalizes
    // the header before AVFoundation opens the asset.
    private func writeSilence() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64_000))
        buffer.frameLength = buffer.frameCapacity
        let channel = try #require(buffer.floatChannelData)
        channel[0].update(repeating: 0, count: Int(buffer.frameLength))
        try file.write(from: buffer)
    }

    // Await actual callbacks, with a bound only for missing-event failures.
    private func events() -> (AsyncStream<PlaybackPlayerEvent>, AsyncStream<PlaybackPlayerEvent>.Continuation) {
        let (stream, continuation) = AsyncStream<PlaybackPlayerEvent>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            continuation.finish()
        }
        continuation.onTermination = { _ in timeout.cancel() }
        return (stream, continuation)
    }

    @Test("Local asset loads, seeks, reports elapsed time and detaches")
    func localPlayback() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let player = AVPlaybackPlayer()
        defer { player.clearItem() }
        #expect(!player.hasItem)
        #expect(await player.assetDurationSeconds(for: url) == 4)
        player.isExternalPlaybackAllowed = false
        player.setVolume(0.25)
        #expect(!player.isExternalPlaybackAllowed)
        #expect(player.avPlayer.volume == 0.25)
        let (stream, output) = events()
        defer { output.finish() }
        player.eventHandler = { output.yield($0) }
        player.install(url: url, headers: [:])
        #expect(player.hasItem)
        let status = await stream.first { @Sendable event in
            if case .itemStatus(let status, _) = event { return status != .unknown }
            return false
        }
        try #require(status == .itemStatus(.readyToPlay, message: nil))
        #expect(player.itemDurationSeconds == 4)
        await player.seek(toSeconds: 1)
        #expect(abs(player.currentTimeSeconds - 1) < 0.01)
        player.seekNow(toSeconds: 2)
        let tick = await stream.first { @Sendable in
            if case .timeMoved(let seconds) = $0 { return abs(seconds - 2) < 0.01 }
            return false
        }
        try #require(tick != nil)
        player.play()
        let playing = await stream.first { @Sendable in $0 == .timeControl(.playing) }
        player.pause()
        #expect(playing != nil)
        #expect(await stream.first { @Sendable in $0 == .timeControl(.paused) } != nil)
        player.clearItem()
        #expect(!player.hasItem)
        #expect(player.itemDurationSeconds == 0)
        #expect(player.avPlayer.rate == 0)
    }

    @Test("Playback rate applies to AVPlayer and survives pause, seek and resume")
    func playbackRate() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let player = AVPlaybackPlayer()
        defer { player.clearItem() }
        let (stream, output) = events()
        defer { output.finish() }
        player.eventHandler = { output.yield($0) }

        player.setPlaybackRate(1.5)
        #expect(player.playbackRate == 1.5)
        #expect(player.avPlayer.defaultRate == 1.5)
        #expect(player.avPlayer.rate == 0)
        player.setPlaybackRate(0)
        #expect(player.playbackRate == 1.5)

        player.install(url: url, headers: [:])
        let ready = await stream.first { @Sendable event in
            if case .itemStatus(let status, _) = event { return status == .readyToPlay }
            return false
        }
        try #require(ready != nil)

        player.play()
        let playing = await stream.first { @Sendable in $0 == .timeControl(.playing) }
        #expect(playing != nil)
        #expect(abs(player.avPlayer.rate - 1.5) < 0.01)

        player.pause()
        #expect(await stream.first { @Sendable in $0 == .timeControl(.paused) } != nil)
        #expect(player.avPlayer.rate == 0)
        #expect(player.avPlayer.defaultRate == 1.5)

        await player.seek(toSeconds: 1)
        #expect(abs(player.currentTimeSeconds - 1) < 0.05)
        #expect(player.avPlayer.rate == 0)
        #expect(player.avPlayer.defaultRate == 1.5)

        player.play()
        #expect(await stream.first { @Sendable in $0 == .timeControl(.playing) } != nil)
        #expect(abs(player.avPlayer.rate - 1.5) < 0.01)
        #expect(player.playbackRate == 1.5)
    }

    @Test("External pause survives rate changes and seeks while live changes apply")
    func externalPausePlaybackRate() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let player = AVPlaybackPlayer()
        defer { player.clearItem() }
        let (stream, output) = events()
        defer { output.finish() }
        player.eventHandler = { output.yield($0) }

        player.install(url: url, headers: [:])
        try #require(await stream.first { @Sendable event in
            if case .itemStatus(let status, _) = event { return status == .readyToPlay }
            return false
        } != nil)
        #expect(player.avPlayer.rate == 0)

        player.play()
        #expect(await stream.first { @Sendable in $0 == .timeControl(.playing) } != nil)
        #expect(abs(player.avPlayer.rate - 1) < 0.01)

        player.avPlayer.pause()
        #expect(await stream.first { @Sendable in $0 == .timeControl(.paused) } != nil)
        player.setPlaybackRate(1.25)
        #expect(player.avPlayer.defaultRate == 1.25)
        #expect(player.avPlayer.rate == 0)
        await player.seek(toSeconds: 1)
        #expect(player.avPlayer.rate == 0)
        #expect(player.avPlayer.timeControlStatus == .paused)
        #expect(abs(player.currentTimeSeconds - 1) < 0.05)

        player.play()
        #expect(await stream.first { @Sendable in $0 == .timeControl(.playing) } != nil)
        #expect(abs(player.avPlayer.rate - 1.25) < 0.01)

        player.setPlaybackRate(0.75)
        #expect(player.avPlayer.defaultRate == 0.75)
        #expect(abs(player.avPlayer.rate - 0.75) < 0.01)

        player.pause()
        #expect(await stream.first { @Sendable in $0 == .timeControl(.paused) } != nil)
        player.setPlaybackRate(1.5)
        #expect(player.avPlayer.rate == 0)
        player.install(url: url, headers: [:])
        try #require(await stream.first { @Sendable event in
            if case .itemStatus(let status, _) = event { return status == .readyToPlay }
            return false
        } != nil)
        #expect(player.avPlayer.rate == 0)
        #expect(player.avPlayer.defaultRate == 1.5)
        player.play()
        #expect(await stream.first { @Sendable in $0 == .timeControl(.playing) } != nil)
        #expect(abs(player.avPlayer.rate - 1.5) < 0.01)
    }

    @Test("Native quality preferences apply to the current item and never leak to a new item")
    func qualityPreferences() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let player = AVPlaybackPlayer()
        defer { player.clearItem() }
        let cap = try #require(
            PlaybackQualityCap.verifiedCaps(forActiveTiers: ["720p"]).first
        )
        #expect(player.supportsPlaybackQualityPreference)
        player.applyPlaybackQualityPreference(cap)

        player.install(url: url, headers: [:])
        let first = try #require(player.avPlayer.currentItem)
        #expect(first.preferredMaximumResolution == .zero)
        #expect(first.preferredPeakBitRate == 0)

        player.applyPlaybackQualityPreference(cap)
        #expect(first.preferredMaximumResolution == CGSize(width: 1280, height: 720))
        #expect(first.preferredPeakBitRate == 3_300_000)

        player.applyPlaybackQualityPreference(nil)
        #expect(first.preferredMaximumResolution == .zero)
        #expect(first.preferredPeakBitRate == 0)

        player.applyPlaybackQualityPreference(cap)
        player.install(url: url, headers: [:])
        let second = try #require(player.avPlayer.currentItem)
        #expect(second.preferredMaximumResolution == .zero)
        #expect(second.preferredPeakBitRate == 0)
    }

    @Test("Unreadable local media has no duration and emits a failed status")
    func corruptMedia() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("invalid audio".utf8).write(to: url)
        let player = AVPlaybackPlayer(includesFailureDetails: false)
        defer { player.clearItem() }
        #expect(await player.assetDurationSeconds(for: url) == nil)
        let (stream, output) = events()
        defer { output.finish() }
        player.eventHandler = { output.yield($0) }
        player.install(url: url, headers: ["X-Test": "local"])
        let failure = await stream.first { @Sendable in
            if case .itemStatus(.failed, _) = $0 { return true }
            return false
        }
        #expect(failure == .itemStatus(.failed, message: nil))
        #expect(player.avPlayer.currentItem?.error != nil)
    }

    @Test("Viewer-facing playback failures never expose private media URLs")
    func privatePlaybackFailure() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let player = AVPlaybackPlayer(includesFailureDetails: false)
        defer { player.clearItem() }
        let (stream, output) = events()
        defer { output.finish() }
        player.eventHandler = { output.yield($0) }
        player.install(url: url, headers: [:])
        let current = try #require(player.avPlayer.currentItem)
        let error = NSError(domain: "PlaybackTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Failed to fetch https://media.test/private/movie"
        ])
        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime, object: current,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error]
        )
        let failure = await stream.first { @Sendable in
            if case .playbackFailed = $0 { return true }
            return false
        }
        #expect(failure == .playbackFailed(message: nil))
    }

    @Test("Replacement drops queued status, end and failure events and scopes notifications to the current item")
    func replaceItem() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let player = AVPlaybackPlayer()
        defer { player.clearItem() }
        var stale: [PlaybackPlayerEvent] = []
        player.eventHandler = { stale.append($0) }
        player.install(url: url, headers: [:])
        let old = try #require(player.avPlayer.currentItem)
        let center = NotificationCenter.default
        center.post(name: .AVPlayerItemDidPlayToEndTime, object: old)
        center.post(name: .AVPlayerItemFailedToPlayToEndTime, object: old)
        let (stream, output) = events()
        defer { output.finish() }
        player.eventHandler = { output.yield($0) }
        player.install(url: url, headers: [:])
        let current = try #require(player.avPlayer.currentItem)
        center.post(name: .AVPlayerItemDidPlayToEndTime, object: old)
        let error = NSError(domain: "PlaybackTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Read failed"])
        center.post(name: .AVPlayerItemFailedToPlayToEndTime, object: current,
                    userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
        let terminal = await stream.first { @Sendable in
            if case .playbackFailed = $0 { return true }
            return $0 == .reachedEnd
        }
        #expect(terminal == .playbackFailed(message: "Read failed"))
        center.post(name: .AVPlayerItemDidPlayToEndTime, object: current)
        #expect(await stream.first { @Sendable in $0 == .reachedEnd } != nil)
        #expect(stale.isEmpty)
    }

    @Test("Switching players releases the first observer and dropping the bridge releases notification handlers")
    func observerLifetime() {
        let first = AVPlayer()
        let second = AVPlayer()
        let item = AVPlayerItem(asset: AVMutableComposition())
        var bridge: PlayerObservationBridge? = PlayerObservationBridge()
        weak var retained: NSObject?
        do {
            let marker = NSObject()
            retained = marker
            bridge?.observeItem(item, onStatus: { _, _ in }, onEnd: { _ = marker }, onFailure: { _ in })
        }
        bridge?.observePlayer(first, onTimeControl: { _ in }, onTime: { _ in })
        bridge?.observePlayer(second, onTimeControl: { _ in }, onTime: { _ in })
        #expect(retained != nil)
        bridge = nil
        #expect(retained == nil)
        withExtendedLifetime((first, second, item)) {}
    }
}
