import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import MarinerKit

private final class CancellableSeekPlayerItem: AVPlayerItem {
    nonisolated(unsafe) var cancelPendingSeeksCalls = 0

    override func cancelPendingSeeks() {
        cancelPendingSeeksCalls += 1
        super.cancelPendingSeeks()
    }
}

private final class ControlledSeekPlayer: AVPlayer {
    nonisolated(unsafe) var seekCalls: [Double] = []
    nonisolated(unsafe) var completions: [(Bool) -> Void] = []
    nonisolated(unsafe) var onSeek: (() -> Void)?

    override func seek(
        to time: CMTime,
        toleranceBefore: CMTime,
        toleranceAfter: CMTime,
        completionHandler: @escaping (Bool) -> Void
    ) {
        seekCalls.append(time.seconds)
        completions.append(completionHandler)
        onSeek?()
    }

    func completeSeek(at index: Int, finished: Bool) {
        completions[index](finished)
    }
}

private final class FixedRangesPlayerItem: AVPlayerItem {
    nonisolated(unsafe) private let seekable: [NSValue]
    nonisolated(unsafe) private let loaded: [NSValue]

    init(seekable: [NSValue], loaded: [NSValue]) {
        self.seekable = seekable
        self.loaded = loaded
        super.init(
            asset: AVURLAsset(url: URL(string: "https://mariner.test/fixture.m3u8")!),
            automaticallyLoadedAssetKeys: nil
        )
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override var seekableTimeRanges: [NSValue] { seekable }
    override var loadedTimeRanges: [NSValue] { loaded }
}

@Suite("AVFoundation playback boundary")
@MainActor
struct AVPlaybackPlayerTests {
    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")

    private func timeRange(_ start: Double, _ end: Double) -> NSValue {
        NSValue(timeRange: CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600)
        ))
    }

    private func player(
        seekable: [(Double, Double)],
        loaded: [(Double, Double)]
    ) -> AVPlaybackPlayer {
        let item = FixedRangesPlayerItem(
            seekable: seekable.map { timeRange($0.0, $0.1) },
            loaded: loaded.map { timeRange($0.0, $0.1) }
        )
        return AVPlaybackPlayer(
            player: AVPlayer(playerItem: item),
            includesFailureDetails: false
        )
    }

    @Test("Live HLS buffered ranges stay seekable only in the contiguous playback frontier")
    func liveHLSBufferedRangeSeekability() {
        let heldBack = player(seekable: [(0, 72)], loaded: [(0, 89.917)])
        let loadedEnd = CMTime(seconds: 89.917, preferredTimescale: 600).seconds
        let frontier = 72 + (loadedEnd - 72) / 3 - AVPlaybackPlayer.bufferedSeekSafetyMargin
        #expect(heldBack.isPlayerTimeSeekable(72))
        #expect(heldBack.nativeSeekability(for: 72) == .nominal)
        #expect(!heldBack.isPlayerTimeSeekable(75))
        #expect(heldBack.nativeSeekability(for: 75) == .speculative)
        #expect(heldBack.nativeSeekability(for: frontier) == .speculative)
        #expect(heldBack.nativeSeekability(for: frontier + 0.001) == .none)
        #expect(heldBack.nativeSeekability(for: 78) == .none)
        #expect(heldBack.nativeSeekability(for: 89.817) == .none)
        #expect(heldBack.nativeSeekability(for: 90.117) == .none)

        let starting = player(seekable: [(0, 0)], loaded: [(0, 17.92)])
        #expect(starting.isPlayerTimeSeekable(0))
        #expect(starting.nativeSeekability(for: 0) == .nominal)
        #expect(starting.nativeSeekability(for: 11.84) == .none)
        #expect(starting.nativeSeekability(for: 17.3) == .none)
        #expect(starting.nativeSeekability(for: 17.5) == .none)
        #expect(starting.nativeSeekability(for: -0.1) == .none)
        #expect(starting.nativeSeekability(for: .nan) == .none)

        let split = player(seekable: [(0, 30)], loaded: [(30, 47.92)])
        let splitLoadedEnd = CMTime(seconds: 47.92, preferredTimescale: 600).seconds
        let splitFrontier = 30
            + (splitLoadedEnd - 30) / 3
            - AVPlaybackPlayer.bufferedSeekSafetyMargin
        #expect(split.isPlayerTimeSeekable(10))
        #expect(split.nativeSeekability(for: splitFrontier) == .speculative)
        #expect(split.nativeSeekability(for: splitFrontier + 0.001) == .none)
        #expect(split.nativeSeekability(for: 40) == .none)

        let zeroWidth = player(seekable: [(30, 30)], loaded: [(30, 40)])
        #expect(zeroWidth.isPlayerTimeSeekable(30))
        #expect(zeroWidth.nativeSeekability(for: 31) == .none)

        let partialBuffer = player(seekable: [(0, 72)], loaded: [(0, 76)])
        let partialFrontier = 72 + (76 - 72) / 3 - AVPlaybackPlayer.bufferedSeekSafetyMargin
        #expect(partialBuffer.nativeSeekability(for: partialFrontier) == .speculative)
        #expect(partialBuffer.nativeSeekability(for: partialFrontier + 0.001) == .none)

        let irregular = player(seekable: [(0, 54)], loaded: [(0, 89.917)])
        let irregularEnd = CMTime(seconds: 89.917, preferredTimescale: 600).seconds
        let irregularFrontier = 54
            + (irregularEnd - 54) / 3
            - AVPlaybackPlayer.bufferedSeekSafetyMargin
        #expect(irregular.nativeSeekability(for: irregularFrontier) == .speculative)
        #expect(irregular.nativeSeekability(for: irregularFrontier + 0.001) == .none)

        let invalid = NSValue(timeRange: CMTimeRange(start: .invalid, duration: .zero))
        let malformed = AVPlaybackPlayer(
            player: AVPlayer(playerItem: FixedRangesPlayerItem(seekable: [invalid], loaded: [invalid])),
            includesFailureDetails: false
        )
        #expect(malformed.nativeSeekability(for: 1) == .none)
    }

    @Test("Loaded-only seekability rejects stale behind-window media, gaps and short ranges")
    func liveHLSSpeculativeRangeDefenses() {
        let behind = player(seekable: [(10, 30)], loaded: [(0, 30)])
        #expect(behind.isPlayerTimeSeekable(20))
        #expect(behind.nativeSeekability(for: 5) == .none)
        #expect(behind.nativeSeekability(for: 30.5) == .none)

        let gap = player(seekable: [(0, 30)], loaded: [(0, 30), (33, 36)])
        #expect(gap.isPlayerTimeSeekable(30))
        #expect(gap.nativeSeekability(for: 31.4) == .none)
        #expect(gap.nativeSeekability(for: 34) == .none)

        let contiguous = player(seekable: [(0, 30)], loaded: [(0, 30), (30, 36)])
        #expect(contiguous.nativeSeekability(for: 31.4) == .speculative)
        #expect(contiguous.nativeSeekability(for: 20) == .nominal)

        let shortRange = player(seekable: [(10, 30)], loaded: [(10, 30.2)])
        #expect(shortRange.isPlayerTimeSeekable(29.9))
        #expect(shortRange.isPlayerTimeSeekable(30))
        #expect(shortRange.nativeSeekability(for: 30.1) == .none)
    }

    private func controlledSeekPlayer() -> (
        AVPlaybackPlayer,
        ControlledSeekPlayer,
        CancellableSeekPlayerItem
    ) {
        let item = CancellableSeekPlayerItem(
            asset: AVURLAsset(url: URL(string: "https://mariner.test/fixture.m3u8")!)
        )
        let player = ControlledSeekPlayer()
        player.replaceCurrentItem(with: item)
        let avPlayer = AVPlaybackPlayer(player: player, includesFailureDetails: false)
        return (avPlayer, player, item)
    }

    @Test("Cancelling a native seek cancels owned pending seeks and ignores late callbacks")
    func nativeSeekCancellationCancelsOwnedPendingSeeks() async {
        let (player, controlled, item) = controlledSeekPlayer()
        let task = Task { await player.seekAndReportCompletion(toSeconds: 1) }
        for _ in 0..<50 where controlled.seekCalls.isEmpty {
            await Task.yield()
        }
        #expect(controlled.seekCalls == [1])
        task.cancel()
        let result = await task.value
        #expect(!result)
        #expect(item.cancelPendingSeeksCalls == 1)
        controlled.completeSeek(at: 0, finished: true)
        let next = Task { await player.seekAndReportCompletion(toSeconds: 2) }
        for _ in 0..<50 where controlled.seekCalls.count < 2 {
            await Task.yield()
        }
        #expect(controlled.seekCalls == [1, 2])
        controlled.completeSeek(at: 1, finished: true)
        #expect(await next.value)
        #expect(item.cancelPendingSeeksCalls == 1)
    }

    @Test("A cancelled task during seek start cancels the just-started owned seek")
    func nativeSeekStartCancellationGuard() async {
        let (player, controlled, item) = controlledSeekPlayer()
        var task: Task<Bool, Never>?
        controlled.onSeek = { task?.cancel() }
        let pending = Task { @MainActor in
            await player.seekAndReportCompletion(toSeconds: 1)
        }
        task = pending
        let result = await pending.value
        #expect(!result)
        #expect(item.cancelPendingSeeksCalls == 1)
        #expect(controlled.seekCalls == [1])
    }

    @Test("A pre-cancelled native seek never starts an AVPlayer seek")
    func nativeSeekPreCancelledDoesNotStart() async {
        let (player, controlled, item) = controlledSeekPlayer()
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await player.seekAndReportCompletion(toSeconds: 1)
        }
        #expect(await task.value == false)
        #expect(controlled.seekCalls.isEmpty)
        #expect(item.cancelPendingSeeksCalls == 0)
    }

    @Test("Newer native seek fences stale cancellation and late completion")
    func nativeSeekNewerOperationFencesStaleCancellation() async {
        let (player, controlled, item) = controlledSeekPlayer()
        let first = Task { await player.seekAndReportCompletion(toSeconds: 1) }
        for _ in 0..<50 where controlled.seekCalls.count < 1 {
            await Task.yield()
        }
        #expect(controlled.seekCalls == [1])
        let second = Task { await player.seekAndReportCompletion(toSeconds: 2) }
        for _ in 0..<50 where controlled.seekCalls.count < 2 {
            await Task.yield()
        }
        #expect(controlled.seekCalls == [1, 2])
        let cancelsAfterSecondStarted = item.cancelPendingSeeksCalls
        #expect(cancelsAfterSecondStarted == 1)
        first.cancel()
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(item.cancelPendingSeeksCalls == cancelsAfterSecondStarted)
        controlled.completeSeek(at: 0, finished: true)
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(item.cancelPendingSeeksCalls == cancelsAfterSecondStarted)
        #expect(await first.value == false)
        controlled.completeSeek(at: 1, finished: true)
        #expect(await second.value)
        #expect(item.cancelPendingSeeksCalls == cancelsAfterSecondStarted)
    }

    @Test("Item clear retires a pending seek and ignores a late landing callback")
    func nativeSeekClearItemRetiresPendingSeek() async {
        let (player, controlled, item) = controlledSeekPlayer()
        var result: Bool?
        let task = Task { @MainActor in
            let landed = await player.seekAndReportCompletion(toSeconds: 1)
            result = landed
            return landed
        }
        for _ in 0..<50 where controlled.seekCalls.count < 1 {
            await Task.yield()
        }
        player.clearItem()
        for _ in 0..<50 where result == nil {
            await Task.yield()
        }
        #expect(result == false)
        #expect(item.cancelPendingSeeksCalls == 1)
        controlled.completeSeek(at: 0, finished: true)
        #expect(await task.value == false)
        #expect(result == false)
        #expect(item.cancelPendingSeeksCalls == 1)
    }

    @Test("Native seek completion is single-shot across cancellation and late callbacks")
    func nativeSeekCompletionSingleShot() async {
        let early = NativeSeekCompletion()
        early.finish(true)
        let earlyResult: Bool = await withCheckedContinuation { continuation in
            early.install(continuation)
        }
        #expect(earlyResult)
        early.finish(false)

        let cancelled = NativeSeekCompletion()
        let task = Task { () -> Bool in
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    cancelled.install(continuation)
                }
            } onCancel: {
                cancelled.finish(false)
            }
        }
        await Task.yield()
        task.cancel()
        let result = await task.value
        #expect(!result)
        cancelled.finish(true)
    }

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

    private func writeTone(to toneURL: URL, frequency: Double) throws {
        let sampleRate = 44_100.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let file = try AVAudioFile(forWriting: toneURL, settings: format.settings)
        let frames = AVAudioFrameCount(sampleRate / 2)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channel = try #require(buffer.floatChannelData)
        for index in 0..<Int(frames) {
            channel[0][index] = Float(
                0.1 * sin(2 * Double.pi * frequency * Double(index) / sampleRate)
            )
        }
        try file.write(from: buffer)
    }

    private func makeMultiAudioMovie() async throws -> (directory: URL, url: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mariner-audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let englishURL = directory.appendingPathComponent("english.wav")
        let frenchURL = directory.appendingPathComponent("french.wav")
        try writeTone(to: englishURL, frequency: 440)
        try writeTone(to: frenchURL, frequency: 660)
        let movieURL = directory.appendingPathComponent("multi-audio.mp4")
        let writer = try AVAssetWriter(outputURL: movieURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ]
        let englishInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        englishInput.languageCode = "eng"
        englishInput.extendedLanguageTag = "en"
        englishInput.expectsMediaDataInRealTime = false
        let frenchInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        frenchInput.languageCode = "fra"
        frenchInput.extendedLanguageTag = "fr"
        frenchInput.expectsMediaDataInRealTime = false
        writer.add(englishInput)
        writer.add(frenchInput)
        let group = AVAssetWriterInputGroup(
            inputs: [englishInput, frenchInput],
            defaultInput: englishInput
        )
        guard writer.canAdd(group) else {
            throw NSError(domain: "AVPlaybackPlayerTests", code: 1)
        }
        writer.add(group)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "AVPlaybackPlayerTests", code: 2)
        }
        writer.startSession(atSourceTime: .zero)

        let (englishReader, englishOutput) = try await audioReader(for: englishURL)
        let (frenchReader, frenchOutput) = try await audioReader(for: frenchURL)
        defer {
            englishReader.cancelReading()
            frenchReader.cancelReading()
        }
        var englishDone = false
        var frenchDone = false
        var spins = 0
        while !englishDone || !frenchDone {
            var progressed = false
            if !englishDone, englishInput.isReadyForMoreMediaData {
                if let sample = englishOutput.copyNextSampleBuffer() {
                    guard englishInput.append(sample) else {
                        throw writer.error ?? NSError(domain: "AVPlaybackPlayerTests", code: 3)
                    }
                    progressed = true
                } else {
                    englishInput.markAsFinished()
                    englishDone = true
                    progressed = true
                }
            }
            if !frenchDone, frenchInput.isReadyForMoreMediaData {
                if let sample = frenchOutput.copyNextSampleBuffer() {
                    guard frenchInput.append(sample) else {
                        throw writer.error ?? NSError(domain: "AVPlaybackPlayerTests", code: 4)
                    }
                    progressed = true
                } else {
                    frenchInput.markAsFinished()
                    frenchDone = true
                    progressed = true
                }
            }
            if !progressed {
                spins += 1
                guard spins < 1_000 else {
                    throw NSError(domain: "AVPlaybackPlayerTests", code: 5)
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? NSError(domain: "AVPlaybackPlayerTests", code: 6)
        }
        return (directory, movieURL)
    }

    private func audioReader(
        for url: URL
    ) async throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw NSError(domain: "AVPlaybackPlayerTests", code: 7)
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? NSError(domain: "AVPlaybackPlayerTests", code: 8)
        }
        return (reader, output)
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

    @Test("Installed local media reports seekable ranges and seek completion")
    func seekableRangeAndCompletion() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let player = AVPlaybackPlayer()
        defer { player.clearItem() }
        #expect(!player.isPlayerTimeSeekable(1))
        #expect(await player.seekAndReportCompletion(toSeconds: -1) == false)
        #expect(await player.seekAndReportCompletion(toSeconds: .nan) == false)

        let (stream, output) = events()
        defer { output.finish() }
        player.eventHandler = { output.yield($0) }
        player.install(url: url, headers: [:])
        try #require(await stream.first { @Sendable event in
            if case .itemStatus(let status, _) = event { return status == .readyToPlay }
            return false
        } != nil)
        #expect(player.isPlayerTimeSeekable(1))
        #expect(player.isPlayerTimeSeekable(3.9))
        #expect(!player.isPlayerTimeSeekable(-0.1))
        #expect(!player.isPlayerTimeSeekable(.nan))
        #expect(await player.seekAndReportCompletion(toSeconds: 1))
        #expect(abs(player.currentTimeSeconds - 1) < 0.05)

        player.clearItem()
        #expect(!player.isPlayerTimeSeekable(1))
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
        #expect(player.avPlayer.timeControlStatus == .paused)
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
        #expect(player.avPlayer.timeControlStatus == .paused)
        player.setPlaybackRate(1.5)
        #expect(player.avPlayer.rate == 0)
        #expect(player.avPlayer.timeControlStatus == .paused)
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

    @Test("Rate changes preserve paused, lagging zero-rate and active playback intent")
    func rateApplicationIntent() {
        let pausedPlayer = StateAVPlayer(status: .paused, rate: 0.75)
        let paused = AVPlaybackPlayer(player: pausedPlayer, includesFailureDetails: false)
        paused.setPlaybackRate(1.5)
        #expect(paused.playbackRate == 1.5)
        #expect(pausedPlayer.defaultRate == 1.5)
        #expect(pausedPlayer.rate == 0)
        #expect(pausedPlayer.timeControlStatus == .paused)

        let waitingPlayer = StateAVPlayer(
            status: .waitingToPlayAtSpecifiedRate,
            rate: 0.75
        )
        let waiting = AVPlaybackPlayer(player: waitingPlayer, includesFailureDetails: false)
        waiting.setPlaybackRate(1.5)
        #expect(waiting.playbackRate == 1.5)
        #expect(waitingPlayer.defaultRate == 1.5)
        #expect(waitingPlayer.rate == 1.5)
        #expect(waitingPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate)

        let playingPlayer = StateAVPlayer(status: .playing, rate: 0.75)
        let playing = AVPlaybackPlayer(player: playingPlayer, includesFailureDetails: false)
        playing.setPlaybackRate(1.25)
        #expect(playing.playbackRate == 1.25)
        #expect(playingPlayer.defaultRate == 1.25)
        #expect(playingPlayer.rate == 1.25)
        #expect(playingPlayer.timeControlStatus == .playing)

        let laggingPlayer = StateAVPlayer(status: .playing, rate: 0)
        let lagging = AVPlaybackPlayer(player: laggingPlayer, includesFailureDetails: false)
        lagging.setPlaybackRate(1.5)
        #expect(lagging.playbackRate == 1.5)
        #expect(laggingPlayer.defaultRate == 1.5)
        #expect(laggingPlayer.rate == 0)
        #expect(laggingPlayer.timeControlStatus == .playing)

        let waitingZeroPlayer = StateAVPlayer(
            status: .waitingToPlayAtSpecifiedRate,
            rate: 0
        )
        let waitingZero = AVPlaybackPlayer(
            player: waitingZeroPlayer,
            includesFailureDetails: false
        )
        waitingZero.setPlaybackRate(1.25)
        #expect(waitingZero.playbackRate == 1.25)
        #expect(waitingZeroPlayer.defaultRate == 1.25)
        #expect(waitingZeroPlayer.rate == 0)
        #expect(waitingZeroPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate)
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

    @Test("Local media without alternate audible options exposes no selector")
    func localAudioWithoutChoices() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSilence()
        let player = AVPlaybackPlayer()
        defer { player.clearItem() }
        #expect(player.supportsAudioTrackSelection)
        #expect(await player.loadAudioOptions() == nil)
        #expect(player.selectAudioOption("missing") == .unavailable)

        player.install(url: url, headers: [:])
        if let snapshot = await player.loadAudioOptions() {
            #expect(!snapshot.hasMeaningfulChoices)
        }
        #expect(player.selectAudioOption("missing") == .unavailable)

        player.clearItem()
        #expect(await player.loadAudioOptions() == nil)
        #expect(player.selectAudioOption("missing") == .unavailable)
    }

    @Test("Real multi-audio local file applies selections and refreshes on external media selection")
    func realMultiAudioSelection() async throws {
        let fixture = try await makeMultiAudioMovie()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let player = AVPlaybackPlayer()
        defer { player.clearItem() }
        let (stream, output) = events()
        defer { output.finish() }
        player.eventHandler = { output.yield($0) }

        player.install(url: fixture.url, headers: [:])
        let ready = await stream.first { @Sendable event in
            if case .itemStatus(.readyToPlay, _) = event { return true }
            return false
        }
        #expect(ready != nil)

        let snapshot = try #require(await player.loadAudioOptions())
        #expect(snapshot.options.count == 2)
        #expect(snapshot.hasMeaningfulChoices)
        #expect(Set(snapshot.options.map(\.id)).count == 2)
        #expect(snapshot.options.allSatisfy { UUID(uuidString: $0.id) != nil })
        #expect(snapshot.options.map(\.languageCode) == ["en", "fr"])
        let english = try #require(snapshot.options.first { $0.languageCode == "en" })
        let french = try #require(snapshot.options.first { $0.languageCode == "fr" })
        #expect(english.isDefault)
        #expect(snapshot.selectedOptionID == english.id)

        let outcome = player.selectAudioOption(french.id)
        switch outcome {
        case .applied(let applied):
            #expect(applied.selectedOptionID == french.id)
        case .pending(let current):
            #expect(current.selectedOptionID == english.id)
            let settled = await stream.first { @Sendable event in
                if case .audioSelectionChanged(let updated) = event {
                    return updated.selectedOptionID == french.id
                }
                return false
            }
            #expect(settled != nil)
        case .notApplied, .unavailable:
            Issue.record("Expected real multi-audio selection to apply")
        }

        let item = try #require(player.avPlayer.currentItem)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let englishOption = try #require(group.options.first { $0.extendedLanguageTag == "en" })
        item.select(englishOption, in: group)
        let external = await stream.first { @Sendable event in
            if case .audioSelectionChanged(let updated) = event {
                return updated.selectedOptionID == english.id
                    && updated.options.map(\.id) == snapshot.options.map(\.id)
            }
            return false
        }
        #expect(external != nil)

        player.clearItem()
        #expect(await player.loadAudioOptions() == nil)
        #expect(player.selectAudioOption(french.id) == .unavailable)
    }

    @Test("Media selection observer follows item identity and cleans up on replacement and invalidation")
    func mediaSelectionObserverLifecycle() async throws {
        let firstItem = AVPlayerItem(asset: AVMutableComposition())
        let secondItem = AVPlayerItem(asset: AVMutableComposition())
        let bridge = PlayerObservationBridge()
        let firstEvents = Mutex(0)
        let secondEvents = Mutex(0)
        let firstSeen = AsyncStream<Void>.makeStream()
        bridge.observeItem(
            firstItem,
            onStatus: { _, _ in },
            onEnd: {},
            onFailure: { _ in },
            onMediaSelectionChange: {
                firstEvents.withLock { $0 += 1 }
                firstSeen.continuation.yield(())
            }
        )
        NotificationCenter.default.post(
            name: AVPlayerItem.mediaSelectionDidChangeNotification,
            object: firstItem
        )
        var iterator = firstSeen.stream.makeAsyncIterator()
        #expect(await iterator.next() != nil)
        #expect(firstEvents.withLock { $0 } == 1)

        bridge.observeItem(
            secondItem,
            onStatus: { _, _ in },
            onEnd: {},
            onFailure: { _ in },
            onMediaSelectionChange: {
                secondEvents.withLock { $0 += 1 }
            }
        )
        NotificationCenter.default.post(
            name: AVPlayerItem.mediaSelectionDidChangeNotification,
            object: firstItem
        )
        NotificationCenter.default.post(
            name: AVPlayerItem.mediaSelectionDidChangeNotification,
            object: secondItem
        )
        try await Task.sleep(for: .milliseconds(50))
        #expect(firstEvents.withLock { $0 } == 1)
        #expect(secondEvents.withLock { $0 } == 1)

        bridge.invalidate()
        NotificationCenter.default.post(
            name: AVPlayerItem.mediaSelectionDidChangeNotification,
            object: secondItem
        )
        try await Task.sleep(for: .milliseconds(50))
        #expect(secondEvents.withLock { $0 } == 1)
        firstSeen.continuation.finish()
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

private final class StateAVPlayer: AVPlayer {
    private let state: AVPlayer.TimeControlStatus
    private let storedRate: Mutex<Float>
    private let storedDefaultRate = Mutex<Float>(1)

    init(status: AVPlayer.TimeControlStatus, rate: Float) {
        self.state = status
        self.storedRate = Mutex(rate)
        super.init()
    }

    override var timeControlStatus: AVPlayer.TimeControlStatus { state }

    override var rate: Float {
        get { storedRate.withLock { $0 } }
        set { storedRate.withLock { $0 = newValue } }
    }

    override var defaultRate: Float {
        get { storedDefaultRate.withLock { $0 } }
        set { storedDefaultRate.withLock { $0 = newValue } }
    }
}
