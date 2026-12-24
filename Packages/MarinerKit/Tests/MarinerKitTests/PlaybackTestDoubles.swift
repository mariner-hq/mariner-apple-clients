import AVFoundation
import Foundation
import Testing
@testable import MarinerKit

/// One deterministic suspension point. Even cancellation cannot finish the
/// operation until the test explicitly returns the late result.
@MainActor
final class PlaybackSuspension {
    private let entered = AsyncStream<Void>.makeStream()
    private var continuation: CheckedContinuation<Void, Never>?

    func suspend() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered.continuation.finish()
        }
    }

    func waitUntilSuspended() async {
        for await _ in entered.stream {}
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class FakePlaybackPlayer: PlaybackPlayer {
    var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    var currentTimeSeconds: Double = 0
    var itemDurationSeconds: Double = 0
    var hasItem = false
    var isExternalPlaybackAllowed = false
    var supportsPlaybackRate = true
    var supportsPlaybackQualityPreference = true
    var supportsAudioTrackSelection = true
    var assetDuration: Double?
    var seekSuspension: PlaybackSuspension?
    var seekSuspensionsByCall: [Int: PlaybackSuspension] = [:]
    var durationSuspension: PlaybackSuspension?
    var audioLoadSuspension: PlaybackSuspension?
    var seekablePlayerSeconds: ClosedRange<Double>?
    var loadedPlayerSeconds: ClosedRange<Double>?
    var seekLandingOffset: Double = 0
    var seekCompletionResults: [Bool] = []
    var installed: [(url: URL, headers: [String: String])] = []
    var playCalls = 0
    var pauseCalls = 0
    var clearCalls = 0
    var seekCalls: [Double] = []
    var seekNowCalls: [Double] = []
    var volumeCalls: [Float] = []
    var preferredRate: Double = 1
    var setRateCalls: [Double] = []
    var playedRates: [Double] = []
    var qualityPreferences: [PlaybackQualityCap?] = []
    var lastQualityPreference: PlaybackQualityCap? {
        qualityPreferences.last ?? nil
    }
    var audioLoadRequests = 0
    var audioOptionsResult: PlaybackAudioSelection?
    var audioSelectionOutcomes: [PlaybackAudioApplyOutcome] = []
    var audioSelectRequests: [String] = []
    var assetDurationRequests: [URL] = []

    func install(url: URL, headers: [String: String]) {
        hasItem = true
        installed.append((url, headers))
    }

    func clearItem() {
        hasItem = false
        clearCalls += 1
    }

    func play() {
        playCalls += 1
        playedRates.append(preferredRate)
    }

    func pause() {
        pauseCalls += 1
    }

    func seek(toSeconds seconds: Double) async {
        let callIndex = seekCalls.count
        seekCalls.append(seconds)
        currentTimeSeconds = seconds
        let suspension = seekSuspensionsByCall[callIndex] ?? seekSuspension
        await suspension?.suspend()
    }

    func seekNow(toSeconds seconds: Double) {
        seekNowCalls.append(seconds)
        currentTimeSeconds = seconds
    }

    private func rangeValue(_ range: ClosedRange<Double>) -> NSValue {
        NSValue(timeRange: CMTimeRange(
            start: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
            end: CMTime(seconds: range.upperBound, preferredTimescale: 600)
        ))
    }

    var nativeSeekabilityOverride: PlaybackSeekability?

    private func seekability(_ seconds: Double) -> PlaybackSeekability {
        guard seekablePlayerSeconds != nil || loadedPlayerSeconds != nil else { return .nominal }
        return AVPlaybackPlayer.nativeSeekability(
            seconds: seconds,
            seekableRanges: seekablePlayerSeconds.map { [rangeValue($0)] } ?? [],
            loadedRanges: loadedPlayerSeconds.map { [rangeValue($0)] } ?? []
        ).playbackSeekability
    }

    func isPlayerTimeSeekable(_ seconds: Double) -> Bool {
        seekability(seconds) == .nominal
    }

    func nativeSeekability(for seconds: Double) -> PlaybackSeekability {
        if let nativeSeekabilityOverride { return nativeSeekabilityOverride }
        return seekability(seconds)
    }

    func seekAndReportCompletion(toSeconds seconds: Double) async -> Bool {
        guard !seekCompletionResults.isEmpty else {
            await seek(toSeconds: seconds)
            if seekLandingOffset != 0 {
                currentTimeSeconds = seconds + seekLandingOffset
            }
            return true
        }
        let result = seekCompletionResults.removeFirst()
        let callIndex = seekCalls.count
        seekCalls.append(seconds)
        if result { currentTimeSeconds = seconds }
        let suspension = seekSuspensionsByCall[callIndex] ?? seekSuspension
        await suspension?.suspend()
        return result
    }

    func setVolume(_ volume: Float) {
        volumeCalls.append(volume)
    }

    func setPlaybackRate(_ rate: Double) {
        preferredRate = rate
        setRateCalls.append(rate)
    }

    func applyPlaybackQualityPreference(_ cap: PlaybackQualityCap?) {
        qualityPreferences.append(cap)
    }

    func loadAudioOptions() async -> PlaybackAudioSelection? {
        audioLoadRequests += 1
        await audioLoadSuspension?.suspend()
        return audioOptionsResult
    }

    func selectAudioOption(_ id: String) -> PlaybackAudioApplyOutcome {
        audioSelectRequests.append(id)
        if !audioSelectionOutcomes.isEmpty {
            return audioSelectionOutcomes.removeFirst()
        }
        guard let snapshot = audioOptionsResult,
              snapshot.options.contains(where: { $0.id == id })
        else { return .unavailable }
        let applied = PlaybackAudioSelection(
            options: snapshot.options,
            selectedOptionID: id
        )
        audioOptionsResult = applied
        return .applied(applied)
    }

    func assetDurationSeconds(for url: URL) async -> Double? {
        assetDurationRequests.append(url)
        await durationSuspension?.suspend()
        return assetDuration
    }
}

@MainActor
final class FakePlaybackService: PlaybackService {
    var streamURLResult: URL?
    var headers: [String: String] = [:]
    var startResults: [Result<HlsSession, Error>] = []
    var startSuspension: PlaybackSuspension?
    var startSuspensionsByCall: [Int: PlaybackSuspension] = [:]
    var playlistSuspension: PlaybackSuspension?
    var endSuspension: PlaybackSuspension?
    var saveSuspension: PlaybackSuspension?
    var startCalls: [(itemId: String, startSeconds: Double, clientSessionId: String, subtitleTrackId: String?)] = []
    var waitPaths: [String] = []
    var waitError: Error?
    var resolvedBaseURL: URL? = URL(string: "http://mariner.test")
    var resolvedOverrides: [String: URL] = [:]
    var endCalls: [(sessionId: String, clientSessionId: String)] = []
    var endError: Error?
    var savedStates: [(itemId: String, position: Double, duration: Double)] = []
    var saveError: Error?
    var streamRequests: [String] = []
    var mediaRequestURLs: [URL] = []

    func streamURL(itemId: String) -> URL? {
        streamRequests.append(itemId)
        return streamURLResult
    }

    func mediaRequest(for url: URL) -> PlaybackMediaRequest {
        mediaRequestURLs.append(url)
        return PlaybackMediaRequest(url: url, headers: headers)
    }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        try await startHlsSession(
            itemId: itemId,
            startSeconds: startSeconds,
            clientSessionId: clientSessionId,
            subtitleTrackId: nil
        )
    }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String,
        subtitleTrackId: String?
    ) async throws -> HlsSession {
        let callIndex = startCalls.count
        startCalls.append((itemId, startSeconds, clientSessionId, subtitleTrackId))
        guard !startResults.isEmpty else { throw MarinerError.invalidResponse }
        let result = startResults.removeFirst()
        if let suspension = startSuspensionsByCall[callIndex] {
            await suspension.suspend()
        } else {
            await startSuspension?.suspend()
        }
        return try result.get()
    }

    func waitForPlaylist(path: String) async throws {
        waitPaths.append(path)
        await playlistSuspension?.suspend()
        if let waitError { throw waitError }
    }

    func resolvedURL(forPath path: String) -> URL? {
        if let override = resolvedOverrides[path] { return override }
        guard let resolvedBaseURL else { return nil }
        return URL(string: path, relativeTo: resolvedBaseURL)?.absoluteURL
    }

    func mediaRequestHeaders() -> [String: String] {
        headers
    }

    func endHlsSession(sessionId: String, clientSessionId: String) async throws {
        endCalls.append((sessionId, clientSessionId))
        await endSuspension?.suspend()
        if let endError { throw endError }
    }

    func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws {
        savedStates.append((itemId, position, duration))
        await saveSuspension?.suspend()
        if let saveError { throw saveError }
    }
}

@MainActor
final class FakePartyEventSource: PartyEventSource {
    var fetchResults: [Result<PartyDetail, Error>] = []
    var streams: [() -> AsyncThrowingStream<PartyRoomEvent, Error>] = []
    var fetchIds: [String] = []
    var fetchSuspension: PlaybackSuspension?
    var streamIds: [String] = []

    func fetchParty(id: String) async throws -> PartyDetail {
        fetchIds.append(id)
        await fetchSuspension?.suspend()
        guard !fetchResults.isEmpty else { throw MarinerError.invalidResponse }
        return try fetchResults.removeFirst().get()
    }

    func eventStream(id: String) -> AsyncThrowingStream<PartyRoomEvent, Error> {
        streamIds.append(id)
        guard !streams.isEmpty else {
            return AsyncThrowingStream { continuation in
                continuation.finish()
            }
        }
        return streams.removeFirst()()
    }
}

func fakePlaybackPlan(_ mode: PlaybackMode) -> PlaybackPlan {
    PlaybackPlan(
        mode: mode,
        reason: mode == .direct ? .directSupported : .probeUnavailable
    )
}

func fakePartyStream(
    events: [PartyRoomEvent],
    error: Error? = nil
) -> AsyncThrowingStream<PartyRoomEvent, Error> {
    AsyncThrowingStream { continuation in
        for event in events {
            _ = continuation.yield(event)
        }
        continuation.finish(throwing: error)
    }
}

func fakePartySession(
    id: String = "party-session",
    startSeconds: Double = 60
) -> PartySessionInfo {
    PartySessionInfo(
        sessionId: id,
        sessionStartSeconds: startSeconds,
        tierNames: ["720p"],
        subtitleTrackId: nil
    )
}

func fakePartyTransport(
    playing: Bool = true,
    positionSeconds: Double = 180,
    session: PartySessionInfo? = fakePartySession()
) -> PartyTransport {
    PartyTransport(
        playing: playing,
        positionSeconds: positionSeconds,
        pausedBy: nil,
        session: session
    )
}

func fakePartySeat(
    _ userId: String = "u1",
    name: String = "Nour",
    ready: Bool = true,
    connected: Bool = true
) -> PartySeat {
    PartySeat(
        userId: userId,
        displayName: name,
        ready: ready,
        connected: connected,
        avatarKey: nil
    )
}

func fakePartyDetail(
    id: String = "p1",
    transport: PartyTransport? = nil,
    seats: [PartySeat] = []
) -> PartyDetail {
    PartyDetail(
        id: id,
        itemId: "m1",
        itemTitle: "Arrival",
        posterUrl: "/poster.jpg",
        state: "live",
        createdBy: PartyMember(userId: "u1", displayName: "Nour", avatarKey: nil),
        seats: seats,
        durationSeconds: 600,
        recentChat: [],
        transport: transport
    )
}
